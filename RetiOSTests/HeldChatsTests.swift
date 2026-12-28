//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import NomadNet
import ReticulumSwift
import SwiftData
import XCTest

@testable import RetiOS

/// RRC rooms the user keeps connected: the choice, the background node that holds them while the
/// app is away, and the messages it hands back.
final class HeldChatsTests: XCTestCase {
  private let hubHash = Data(repeating: 0xAB, count: 16)
  private var container: URL!
  private var paths: BackgroundMessaging.Paths!

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory
      .appendingPathComponent("held-\(UUID().uuidString)", isDirectory: true)
    paths = BackgroundMessaging.paths(in: container)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: container)
  }

  private var lobby: HeldHub {
    HeldHub(hash: hubHash, destName: RRC.defaultDestName, rooms: ["lobby"])
  }

  // MARK: - The choice

  @MainActor
  func testAChosenRoomIsHeldAcrossLaunchesUntilItIsLeft() throws {
    let defaults = UserDefaults(suiteName: "held-\(UUID().uuidString)")!
    let manager = RRCManager(identity: Identity())
    let hub = manager.addHub(hash: hubHash)
    let nomadNet = NomadNetController(defaults: defaults)
    XCTAssertFalse(nomadNet.isHeld("lobby", on: hub))

    nomadNet.setHeld(true, room: "lobby", on: hub)
    nomadNet.setHeld(true, room: "dev", on: hub)
    let relaunched = NomadNetController(defaults: defaults)
    XCTAssertTrue(relaunched.isHeld("lobby", on: hub))
    XCTAssertEqual(HeldHub.load(from: defaults).first?.rooms, ["dev", "lobby"])

    relaunched.leaveRoom("lobby", on: hub)
    XCTAssertFalse(relaunched.isHeld("lobby", on: hub))
    relaunched.setHeld(false, room: "dev", on: hub)
    XCTAssertEqual(HeldHub.load(from: defaults), [], "a hub with no rooms is held")
  }

  // MARK: - The background node

  /// A node whose identity copy exists, holding `hubs`.
  private func node(holding hubs: [HeldHub], transport: Transport? = nil) throws
    -> (BackgroundRouter, ChatHolder)
  {
    try FileManager.default.createDirectory(
      at: paths.identity.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Identity().write(toFile: paths.identity)
    try BackgroundMessaging.write(.init(heldChats: hubs), to: paths)
    let reticulum = Reticulum(configuration: .init(storagePath: container))
    let holder = ChatHolder(reticulum: reticulum, directory: paths.chats)
    holder.releaseDelay = 0.1
    let node = BackgroundRouter(
      transport: transport ?? reticulum.transport, paths: paths, chats: holder)
    XCTAssertTrue(node.reload())
    return (node, holder)
  }

  func testTheNodeHoldsTheChosenRoomsWhileTheAppIsAway() async throws {
    let (node, holder) = try node(holding: [lobby])
    // iOS can start the node with the app closed, so it holds until the app says otherwise.
    let hub = try XCTUnwrap(holder.manager?.hubs.first)
    XCTAssertEqual(hub.hubHash, hubHash)
    XCTAssertEqual(hub.rooms, ["lobby"])
    XCTAssertEqual(hub.status, .connecting)
    XCTAssertTrue(hub.autoReconnect)

    XCTAssertEqual(node.handle(.holdChats(false)), .init())
    XCTAssertNotNil(holder.manager, "it lets go before the app has reconnected")
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertNil(holder.manager)

    XCTAssertEqual(node.handle(.holdChats(true)), .init())
    XCTAssertEqual(holder.manager?.hubs.count, 1)
  }

  func testComingBackAwayBeforeTheReleaseKeepsTheConnection() async throws {
    let (node, holder) = try node(holding: [lobby])
    let manager = try XCTUnwrap(holder.manager)
    _ = node.handle(.holdChats(false))
    _ = node.handle(.holdChats(true))
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertTrue(holder.manager === manager)
  }

  func testTheNodeConnectsToNoHubWhenNoRoomIsChosen() throws {
    let (_, holder) = try node(holding: [])
    XCTAssertNil(holder.manager)
  }

  func testChangingTheChosenRoomsReplacesTheConnections() throws {
    let (node, holder) = try node(holding: [lobby])
    let manager = holder.manager
    XCTAssertTrue(node.reload())
    XCTAssertTrue(holder.manager === manager, "an unchanged choice reconnected")

    var both = lobby
    both.rooms = ["dev", "lobby"]
    try BackgroundMessaging.write(.init(heldChats: [both]), to: paths)
    XCTAssertTrue(node.reload())
    XCTAssertEqual(holder.manager?.hubs.first?.rooms, ["dev", "lobby"])
  }

  /// A sleeping node hangs up its gateways, which would drop the room and lose its messages.
  func testTheNodeStaysConnectedThroughSleepOnlyWhileItHoldsARoom() throws {
    let (holding, _) = try node(holding: [lobby])
    holding.sleep()
    XCTAssertEqual(holding.sleeps, 0)
    let (idle, _) = try node(holding: [])
    idle.sleep()
    XCTAssertEqual(idle.sleeps, 1)
  }

  /// A config without held rooms still loads.
  func testAConfigWithoutHeldRoomsStillLoads() throws {
    try BackgroundMessaging.drop(
      Data(#"{"announce":true,"announceInterval":600,"displayName":"Pocket"}"#.utf8),
      at: paths.config)
    XCTAssertEqual(BackgroundMessaging.readConfig(paths).displayName, "Pocket")
  }

  // MARK: - Messages

  @MainActor
  private func store() throws -> ModelContext {
    let container = try ModelContainer(
      for: ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    container.mainContext.insert(
      ChannelEntity(channelHash: hubHash.hexString, name: "Hub", destName: RRC.defaultDestName))
    try container.mainContext.save()
    return ModelContext(container)
  }

  private func say(
    _ text: String, from sender: Data?, kind: String = "msg", at ts: Int64, in holder: ChatHolder
  ) throws {
    let manager = try XCTUnwrap(holder.manager)
    let hub = try XCTUnwrap(manager.hubs.first)
    manager.onMessageCallback?(
      hub, RRCMessage(kind: kind, room: "lobby", src: sender, nick: "al", text: text, ts: ts))
  }

  @MainActor
  func testMessagesTheNodeHeardReachTheAppOnceAndCountAsUnread() throws {
    let (_, holder) = try node(holding: [lobby])
    let (alice, me) = (Data(repeating: 1, count: 16), Data(repeating: 2, count: 16))
    try say("hello", from: alice, at: 1_000_000, in: holder)
    try say("mine", from: me, at: 1_001_000, in: holder)
    try say("al joined", from: nil, kind: "system", at: 1_002_000, in: holder)
    try say("waves", from: me, kind: "action", at: 1_003_000, in: holder)

    let ctx = try store()
    NomadNetController.importHeld(from: paths.chats, into: ctx, own: me)
    let messages = try ctx.fetch(
      FetchDescriptor<ChannelMessageEntity>(sortBy: [SortDescriptor(\.timestamp)]))
    XCTAssertEqual(messages.map(\.content), ["hello", "mine", "* al waves"])
    XCTAssertEqual(messages.first?.room, "lobby")
    XCTAssertEqual(messages.first?.senderNick, "al")
    XCTAssertEqual(messages.first?.timestamp, Date(timeIntervalSince1970: 1_000))
    let channel = try XCTUnwrap(ctx.fetch(FetchDescriptor<ChannelEntity>()).first)
    XCTAssertEqual(channel.unreadCount, 1, "the user's own message counts as unread")
    XCTAssertTrue(BackgroundMessaging.pending(in: paths.chats).isEmpty, "imported files stay")
  }

  /// Both connections are up during a handover, and each stamps a message as it arrives.
  @MainActor
  func testAMessageBothConnectionsHeardIsStoredOnce() throws {
    let (_, holder) = try node(holding: [lobby])
    let alice = Data(repeating: 1, count: 16)
    let ctx = try store()
    ctx.insert(
      ChannelMessageEntity(
        channelHash: hubHash.hexString, messageID: "live", senderHash: alice.hexString,
        room: "lobby", content: "ok", timestamp: Date(timeIntervalSince1970: 1_000)))
    try ctx.save()
    try say("ok", from: alice, at: 1_002_000, in: holder)
    try say("ok", from: alice, at: 1_060_000, in: holder)

    NomadNetController.importHeld(from: paths.chats, into: ctx, own: Data())
    let times = try ctx.fetch(
      FetchDescriptor<ChannelMessageEntity>(sortBy: [SortDescriptor(\.timestamp)])
    ).map(\.timestamp.timeIntervalSince1970)
    XCTAssertEqual(times, [1_000, 1_060], "the copy stayed, or a later repeat was dropped")
  }

  @MainActor
  func testAQuickRepeatIsNotTakenForACopy() throws {
    let (_, holder) = try node(holding: [lobby])
    let ctx = try store()
    try say("ok", from: Data([1]), at: 1_000_000, in: holder)
    try say("ok", from: Data([1]), at: 1_001_000, in: holder)
    NomadNetController.importHeld(from: paths.chats, into: ctx, own: Data())
    XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ChannelMessageEntity>()), 2)
  }

  @MainActor
  func testMessagesFromAHubTheUserLeftAreDropped() throws {
    let (_, holder) = try node(holding: [lobby])
    try say("hello", from: Data([1]), at: 1_000_000, in: holder)
    let ctx = try store()
    try ctx.delete(model: ChannelEntity.self)
    NomadNetController.importHeld(from: paths.chats, into: ctx, own: Data())
    XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ChannelMessageEntity>()), 0)
    XCTAssertTrue(BackgroundMessaging.pending(in: paths.chats).isEmpty)
  }
}
