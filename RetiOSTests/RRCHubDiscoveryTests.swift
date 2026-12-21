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
import SwiftData
import XCTest

@testable import RetiOS

final class RRCHubDiscoveryTests: XCTestCase {
  /// Hubs heard on `rrc.hub` announces list newest first, once per hash, and a name, once
  /// announced, survives later announces without app data (gorrcd sends none).
  private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "rrc-hubs-\(UUID().uuidString)")!
  }

  @MainActor
  func testDiscoveredHubsDedupeByHashKeepNameAndSortNewestFirst() {
    let nomadNet = NomadNetController(defaults: freshDefaults())
    let a = Data(repeating: 0xAA, count: 16)
    let b = Data(repeating: 0xBB, count: 16)
    let t0 = Date(timeIntervalSince1970: 1_000)

    nomadNet.noteDiscoveredHub(hash: a, name: "Hub A", at: t0)
    nomadNet.noteDiscoveredHub(hash: b, name: nil, at: t0.addingTimeInterval(10))
    nomadNet.noteDiscoveredHub(hash: a, name: nil, at: t0.addingTimeInterval(20))

    XCTAssertEqual(nomadNet.discoveredHubs.map(\.hash), [a, b])
    XCTAssertEqual(nomadNet.discoveredHubs.first?.name, "Hub A")
    XCTAssertEqual(nomadNet.discoveredHubs.first?.lastHeard, t0.addingTimeInterval(20))
  }

  /// The list outlives the app: hub announces are rare enough that it would start empty.
  @MainActor
  func testDiscoveredHubsSurviveARelaunch() {
    let defaults = freshDefaults()
    let a = Data(repeating: 0xAA, count: 16)
    let heard = Date(timeIntervalSince1970: 1_000)
    NomadNetController(defaults: defaults).noteDiscoveredHub(hash: a, name: "Hub A", at: heard)

    let relaunched = NomadNetController(defaults: defaults)
    XCTAssertEqual(
      relaunched.discoveredHubs, [DiscoveredHub(hash: a, name: "Hub A", lastHeard: heard)])
  }

  @MainActor
  func testOnlyTheNewestHubsAreKept() {
    let defaults = freshDefaults()
    let nomadNet = NomadNetController(defaults: defaults)
    for n in 0..<(NomadNetController.maxDiscoveredHubs + 5) {
      nomadNet.noteDiscoveredHub(hash: Data([UInt8(n)]), name: nil, at: Date())
    }
    XCTAssertEqual(nomadNet.discoveredHubs.count, NomadNetController.maxDiscoveredHubs)
    XCTAssertEqual(
      nomadNet.discoveredHubs.first?.hash, Data([UInt8(NomadNetController.maxDiscoveredHubs + 4)]))
    XCTAssertEqual(
      NomadNetController(defaults: defaults).discoveredHubs.count,
      NomadNetController.maxDiscoveredHubs)
  }

  /// Leaving a room discards its hub events (joins and parts) and nothing else: chat lines,
  /// other rooms and other hubs keep theirs.
  @MainActor
  func testDiscardRoomEventsKeepsChatAndOtherRooms() throws {
    let container = try ModelContainer(
      for: ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let ctx = container.mainContext
    func add(_ id: String, hub: String = "aa", room: String, sender: String) {
      ctx.insert(
        ChannelMessageEntity(
          channelHash: hub, messageID: id, senderHash: sender, room: room, content: id))
    }
    add("event", room: "lobby", sender: "")
    add("chat", room: "lobby", sender: "bb")
    add("other-room-event", room: "dev", sender: "")
    add("other-hub-event", hub: "cc", room: "lobby", sender: "")
    try ctx.save()

    NomadNetController.discardRoomEvents(in: ctx, channelHash: "aa", room: "lobby")

    let left = try ctx.fetch(FetchDescriptor<ChannelMessageEntity>()).map(\.messageID).sorted()
    XCTAssertEqual(left, ["chat", "other-hub-event", "other-room-event"])
  }

  /// Two hub events stamped in the same millisecond are different events; only chat lines,
  /// which carry a sender, dedupe on hub, room, time and sender alone.
  func testSystemEventsInTheSameMillisecondGetDistinctIDs() {
    let joinA = RRCMessage(
      kind: "system", room: "lobby", src: nil, nick: nil, text: "a joined", ts: 5)
    let joinB = RRCMessage(
      kind: "system", room: "lobby", src: nil, nick: nil, text: "b joined", ts: 5)
    XCTAssertNotEqual(
      NomadNetController.messageID(hubHex: "aa", msg: joinA, senderHex: ""),
      NomadNetController.messageID(hubHex: "aa", msg: joinB, senderHex: ""))
    let chat = RRCMessage(kind: "msg", room: "lobby", src: Data([1]), nick: nil, text: "hi", ts: 5)
    XCTAssertEqual(
      NomadNetController.messageID(hubHex: "aa", msg: chat, senderHex: "01"), "aa:lobby:5:01")
  }
}

/// An `rrc@` link opens the room it names, or the hub when it names none (Browser.py:592-632).
final class RRCLinkPageTests: XCTestCase {
  func testALinkWithARoomOpensTheRoom() {
    let hub = Data(repeating: 0xAB, count: 16)
    XCTAssertEqual(
      ChannelPage(MicronLinkAction.RRCLink(hub: hub, destName: nil, room: "lobby")),
      ChannelPage(channelHash: hub.hexString, destName: RRC.defaultDestName, room: "lobby"))
    XCTAssertEqual(
      ChannelPage(MicronLinkAction.RRCLink(hub: hub, destName: "rrc.alt", room: nil)),
      ChannelPage(channelHash: hub.hexString, destName: "rrc.alt", room: nil))
  }
}
