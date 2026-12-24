//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import LXMF
import ReticulumSwift
import XCTest

@testable import RetiOS

/// The extension's router and the files the app reads (RI-09 phase 2).
final class BackgroundMessagingTests: XCTestCase {
  private var container: URL!
  private var paths: BackgroundMessaging.Paths!

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory
      .appendingPathComponent("bgmsg-\(UUID().uuidString)", isDirectory: true)
    paths = BackgroundMessaging.paths(in: container)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: container)
  }

  private func writeIdentity() throws -> Identity {
    let identity = Identity()
    try FileManager.default.createDirectory(
      at: paths.identity.deletingLastPathComponent(), withIntermediateDirectories: true)
    try identity.write(toFile: paths.identity)
    return identity
  }

  /// Builds a message to a delivery destination, packed as it arrives.
  private func message(from sender: Identity, to recipient: Identity, _ content: String) throws
    -> LXMessage
  {
    let source = try Destination(
      identity: sender, direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let destination = try Destination(
      identity: recipient, direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let message = LXMessage(destination: destination, source: source, content: content, title: "")
    try message.pack()
    return try LXMessage.unpack(XCTUnwrap(message.packed))
  }

  func testTheRouterWaitsForTheIdentityCopy() throws {
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertFalse(node.reload())
    XCTAssertNil(node.deliveryHash)

    let identity = try writeIdentity()
    XCTAssertTrue(node.reload())
    XCTAssertEqual(
      node.deliveryHash,
      Destination.hash(identity: identity, appName: "lxmf", aspects: ["delivery"]))
  }

  /// The node outlives the app, so an identity imported in the app arrives while the router runs.
  func testAReplacedIdentityTakesOverTheRunningRouter() throws {
    let old = try writeIdentity()
    let peer = Identity()
    let transport = Transport()
    let node = BackgroundRouter(transport: transport, paths: paths, recall: { _ in peer })
    XCTAssertTrue(node.reload())
    let router = node.router
    XCTAssertTrue(node.reload())
    XCTAssertTrue(node.router === router, "an unchanged identity restarted the router")

    let new = try writeIdentity()
    XCTAssertTrue(node.reload())
    let newHash = Destination.hash(identity: new, appName: "lxmf", aspects: ["delivery"])
    XCTAssertEqual(node.deliveryHash, newHash)
    let oldHash = Destination.hash(identity: old, appName: "lxmf", aspects: ["delivery"])
    XCTAssertNil(transport.registeredDestinations[oldHash], "the old address still answers")
    XCTAssertNotNil(transport.registeredDestinations[newHash])
  }

  func testTheRouterKeepsItsStateInTheContainer() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    XCTAssertEqual(node.router?.storagePath, paths.lxmf.path)
  }

  func testAReceivedMessageReachesTheAppThroughTheInbox() throws {
    let me = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    var banners: [(String, String, String)] = []
    node.notify = { banners.append(($0, $1, $2)) }
    XCTAssertTrue(node.reload())

    let sender = Identity()
    let incoming = try message(from: sender, to: me, "hello while closed")
    node.router?.onMessageReceived?(incoming)
    node.flushNotifications()

    var imported: [LXMessage] = []
    BackgroundMessaging.importInbox(paths) { imported.append(contentsOf: $0) }
    XCTAssertEqual(imported.map(\.hash), [incoming.hash])
    XCTAssertEqual(imported.first?.contentAsString, "hello while closed")
    XCTAssertEqual(imported.first?.state, .delivered)
    XCTAssertTrue(BackgroundMessaging.pending(in: paths.inbox).isEmpty, "imported files stay")

    let senderHex = incoming.sourceHash.map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(banners.count, 1)
    XCTAssertEqual(banners.first?.1, "hello while closed")
    XCTAssertEqual(banners.first?.2, senderHex)
  }

  func testABurstPostsOneSummaryBanner() throws {
    let me = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    var banners: [(String, String, String)] = []
    node.notify = { banners.append(($0, $1, $2)) }
    XCTAssertTrue(node.reload())
    let sender = Identity()
    for n in 0..<5 { node.router?.onMessageReceived?(try message(from: sender, to: me, "m\(n)")) }
    node.flushNotifications()
    XCTAssertEqual(banners.count, 1)
    XCTAssertEqual(banners.first?.1, "5 new messages")
  }

  func testSendingToAnUnknownPeerAsksForItsPath() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths, recall: { _ in nil })
    XCTAssertTrue(node.reload())
    let reply = node.handle(
      .send(destination: Data(repeating: 7, count: 16), title: "", content: "hi"))
    XCTAssertEqual(reply, .unknownPeer)
  }

  func testASendAnswersItsHashAndReportsEachState() throws {
    _ = try writeIdentity()
    let peer = Identity()
    let peerHash = Destination.hash(identity: peer, appName: "lxmf", aspects: ["delivery"])
    let node = BackgroundRouter(
      transport: Transport(), paths: paths, recall: { $0 == peerHash ? peer : nil })
    XCTAssertTrue(node.reload())

    let reply = node.handle(.send(destination: peerHash, title: "t", content: "out"))
    let hash = try XCTUnwrap(reply.messageHash)
    XCTAssertNil(reply.error)
    XCTAssertEqual(BackgroundMessaging.takeStates(paths)[hash], .outbound)
    XCTAssertTrue(BackgroundMessaging.takeStates(paths).isEmpty, "taken states stay")
  }

  /// A resend with a fresh path cancels the stuck original and forgets the path the node holds,
  /// since the app's own drop never reaches the node's path table.
  func testDroppingAPathCancelsTheStuckMessageAndForgetsThePath() throws {
    _ = try writeIdentity()
    let peer = Identity()
    let peerHash = Destination.hash(identity: peer, appName: "lxmf", aspects: ["delivery"])
    let transport = Transport()
    let node = BackgroundRouter(
      transport: transport, paths: paths, recall: { $0 == peerHash ? peer : nil })
    XCTAssertTrue(node.reload())
    let hash = try XCTUnwrap(
      node.handle(.send(destination: peerHash, title: "", content: "stuck")).messageHash)
    XCTAssertNotNil(node.router?.getOutboundProgress(lxmHash: hash))
    transport.restore(
      path: Transport.PathEntry(
        destinationHash: peerHash, nextHopInterfaceName: "gone", hops: 2, lastHeard: Date(),
        identityHash: peer.hash),
      forDestination: peerHash)

    XCTAssertEqual(node.handle(.dropPath(destination: peerHash, cancelling: hash)), .init())
    XCTAssertFalse(transport.hasPath(to: peerHash))
    XCTAssertNil(node.router?.getOutboundProgress(lxmHash: hash), "the original still sends")
  }

  func testRequestsBeforeTheIdentityAnswerNotRunning() {
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertEqual(node.handle(.announce), .notRunning)
  }

  func testTheConfigNamesTheAnnounceAndSetsThePropagationNode() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    let pn = Data(repeating: 9, count: 16)
    try BackgroundMessaging.write(
      .init(displayName: "Pocket", propagationNode: pn.hexString), to: paths)
    XCTAssertTrue(node.reload())

    let hash = try XCTUnwrap(node.deliveryHash)
    XCTAssertEqual(
      displayNameFromAppData(node.router?.getAnnounceAppData(destinationHash: hash)), "Pocket")
    XCTAssertEqual(node.router?.outboundPropagationNode, pn)
  }

  func testRequestsSurviveTheProviderMessageEncoding() throws {
    let requests: [BackgroundMessaging.Request] = [
      .send(destination: Data([1, 2]), title: "a", content: "b"), .reload, .announce, .sync,
      .cancelSync, .syncState, .holdChats(true), .dropPath(destination: Data([3]), cancelling: nil),
      .dropPath(destination: Data([3]), cancelling: Data([4])),
    ]
    for request in requests {
      let data = try JSONEncoder().encode(request)
      XCTAssertEqual(
        try JSONDecoder().decode(BackgroundMessaging.Request.self, from: data), request)
    }
  }

  func testTheSyncStateSurvivesTheReply() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    let reply = node.handle(.syncState)
    XCTAssertEqual(reply.syncState.flatMap(PropagationTransferState.init(name:)), .idle)
    XCTAssertEqual(
      PropagationTransferState(name: "\(PropagationTransferState.receiving)"), .receiving)
    XCTAssertNil(PropagationTransferState(name: "nonsense"))
  }

  func testTheLXMFFolderMovesIntoTheContainerOnce() throws {
    let old = container.appendingPathComponent("documents/lxmf", isDirectory: true)
    let new = container.appendingPathComponent("group/lxmf", isDirectory: true)
    try FileManager.default.createDirectory(
      at: old.appendingPathComponent("ratchets"), withIntermediateDirectories: true)
    XCTAssertEqual(StackController.migrateStorage(from: old, to: new), new)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: new.appendingPathComponent("ratchets").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
  }

  // MARK: - Missed calls

  /// Starts a node whose app's telephony destination is called with `linkID`, and returns how
  /// many missed-call notices it posted once the answer window closed.
  private func missedCalls(
    to aspect: String = "telephony", linkIDs: [Data], answered: Bool = false
  ) throws -> Int {
    let me = try writeIdentity()
    let transport = Transport()
    let node = BackgroundRouter(transport: transport, paths: paths, answered: { _ in answered })
    node.answerWindow = 0.1
    let posted = expectation(description: "window closed")
    posted.isInverted = true
    var count = 0
    node.missedCall = { count += 1 }
    XCTAssertTrue(node.reload())
    let destination = Destination.hash(identity: me, appName: "lxst", aspects: [aspect])
    for linkID in linkIDs { transport.onLinkRequest?(destination, linkID) }
    wait(for: [posted], timeout: 0.5)
    return count
  }

  func testAnUnansweredCallPostsAMissedCallNotice() throws {
    XCTAssertEqual(try missedCalls(linkIDs: [Data(repeating: 1, count: 16)]), 1)
  }

  func testACallersRetriesAreOneMissedCall() throws {
    let ids = (1...3).map { Data(repeating: UInt8($0), count: 16) }
    XCTAssertEqual(try missedCalls(linkIDs: ids), 1)
  }

  func testAnAnsweredCallPostsNothing() throws {
    XCTAssertEqual(try missedCalls(linkIDs: [Data(repeating: 1, count: 16)], answered: true), 0)
  }

  func testALinkToAnotherDestinationIsNoCall() throws {
    XCTAssertEqual(try missedCalls(to: "other", linkIDs: [Data(repeating: 1, count: 16)]), 0)
  }

  // MARK: - Schedule

  func testItAnnouncesOnceAGatewayIsUpAndAgainWhenOneReconnects() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    let start = Date()

    XCTAssertEqual(node.due(online: [], now: start), [], "nothing to announce on")
    XCTAssertEqual(node.due(online: ["Gateway"], now: start), [.announce])
    XCTAssertEqual(node.due(online: ["Gateway"], now: start + 60), [])
    XCTAssertEqual(node.due(online: [], now: start + 120), [])
    XCTAssertEqual(node.due(online: ["Gateway"], now: start + 180), [.announce], "reconnected")
    XCTAssertEqual(
      node.due(online: ["Gateway"], now: start + 180 + 6 * 3_600), [.announce], "interval")
  }

  func testItSyncsOnTheHourOnlyWithAPropagationNode() throws {
    _ = try writeIdentity()
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    let start = Date()
    XCTAssertFalse(node.due(online: ["Gateway"], now: start).contains(.sync))

    try BackgroundMessaging.write(
      .init(propagationNode: Data(repeating: 9, count: 16).hexString), to: paths)
    XCTAssertTrue(node.reload())
    XCTAssertTrue(node.due(online: ["Gateway"], now: start + 1).contains(.sync))
    XCTAssertFalse(node.due(online: ["Gateway"], now: start + 60).contains(.sync))
    XCTAssertTrue(node.due(online: ["Gateway"], now: start + 3_602).contains(.sync))
  }

  func testAnnouncingCanBeTurnedOff() throws {
    _ = try writeIdentity()
    try BackgroundMessaging.write(.init(announce: false), to: paths)
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    XCTAssertEqual(node.due(online: ["Gateway"], now: Date()), [])
  }

  // MARK: - Sleep

  func testSleepHangsUpTheGatewayAndWakeRedialsIt() throws {
    let port = UInt16.random(in: 20_000...60_000)
    let hub = PosixTCPServer(name: "Hub", port: port)
    try hub.start()
    defer { hub.stop() }
    let transport = Transport()
    let socket = "/tmp/rt-\(UUID().uuidString.prefix(8)).sock"
    let appSocket = PosixTCPServer(name: "Shared Instance", socketPath: socket)
    transport.register(interface: appSocket)
    try appSocket.start()
    let gateway = TCPClientInterface(name: "Gateway", host: "127.0.0.1", port: port)
    transport.register(interface: gateway)
    try gateway.start()
    defer {
      gateway.stop()
      appSocket.stop()
    }
    let node = BackgroundRouter(transport: transport, paths: paths)
    XCTAssertEqual(node.onlineGateways, ["Gateway"])

    node.sleep()
    XCTAssertEqual(node.onlineGateways, [])
    XCTAssertTrue(transport.interfaces.contains { $0 === gateway }, "its paths need it registered")
    // A loaded CI runner once took over a second to accept; a closed socket never connects.
    XCTAssertEqual(
      SharedInstance.probe(socketPath: socket, timeout: 10), "connected", "the app's socket stays")

    XCTAssertTrue(node.wake())
    XCTAssertEqual(node.onlineGateways, ["Gateway"])
  }

  /// The app wakes the node each time it opens, awake or not: redialing then would drop a live
  /// connection.
  func testWakeRedialsOnlyAfterASleep() {
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertFalse(node.wake(), "never slept")
    node.sleep()
    XCTAssertTrue(node.wake())
    XCTAssertFalse(node.wake(), "already awake")
  }

  func testAWakeAnnouncesAndSyncsUnlessItSyncedMinutesAgo() throws {
    _ = try writeIdentity()
    try BackgroundMessaging.write(
      .init(propagationNode: Data(repeating: 9, count: 16).hexString), to: paths)
    let node = BackgroundRouter(transport: Transport(), paths: paths)
    XCTAssertTrue(node.reload())
    let start = Date()
    XCTAssertEqual(node.due(online: ["Gateway"], now: start), [.announce, .sync])

    node.sleep()
    node.wake()
    XCTAssertEqual(node.due(online: ["Gateway"], now: start + 60), [.announce], "synced just now")
    XCTAssertEqual(node.due(online: ["Gateway"], now: start + 301), [.sync])
    XCTAssertEqual(node.due(online: ["Gateway"], now: start + 700), [], "back to the hour")
  }
}
