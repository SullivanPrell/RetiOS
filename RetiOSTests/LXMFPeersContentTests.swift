//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import SwiftData
import XCTest

@testable import RetiOS

final class LXMFPeersContentTests: XCTestCase {
  /// Messages ▸ Peers lists the newest peers, and its search reaches the older ones.
  @MainActor
  func testListShowsTheNewestPeersAndSearchFindsOlderOnes() throws {
    let container = try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self,
      ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let oldest = PeerEntity(destinationHash: "ab12" + String(repeating: "0", count: 28))
    oldest.lastSeen = .distantPast
    oldest.displayName = "Alice"
    oldest.nickname = "Mom"
    context.insert(oldest)
    for i in 0..<LXMFPeersContent.limit {
      context.insert(PeerEntity(destinationHash: String(format: "%032x", i), displayName: "peer"))
    }

    func hashes(_ search: String) throws -> [String] {
      try context.fetch(LXMFPeersContent.descriptor(search: search)).map(\.destinationHash)
    }

    let newest = try hashes("")
    XCTAssertEqual(newest.count, LXMFPeersContent.limit)
    XCTAssertFalse(newest.contains(oldest.destinationHash))
    XCTAssertEqual(try hashes(" MOM "), [oldest.destinationHash])
    XCTAssertEqual(try hashes("AB12"), [oldest.destinationHash])
    XCTAssertEqual(try hashes("alice"), [], "A nickname hides the announced name, as in `name`.")
    XCTAssertEqual(try hashes("PEER").count, LXMFPeersContent.limit)
  }

  /// NomadNet ▸ Peers follows the same rule.
  @MainActor
  func testNodeListShowsTheNewestNodesAndSearchFindsOlderOnes() throws {
    let container = try ModelContainer(
      for: NomadNodeEntity.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let oldest = NomadNodeEntity(
      destinationHash: "ab12" + String(repeating: "0", count: 28), displayName: "Alice's Node")
    oldest.lastSeen = .distantPast
    context.insert(oldest)
    for i in 0..<NomadNetPeersContent.limit {
      context.insert(NomadNodeEntity(destinationHash: String(format: "%032x", i)))
    }

    func hashes(_ search: String) throws -> [String] {
      try context.fetch(NomadNetPeersContent.descriptor(search: search)).map(\.destinationHash)
    }

    let newest = try hashes("")
    XCTAssertEqual(newest.count, NomadNetPeersContent.limit)
    XCTAssertFalse(newest.contains(oldest.destinationHash))
    XCTAssertEqual(try hashes(" alice "), [oldest.destinationHash])
    XCTAssertEqual(try hashes("AB12"), [oldest.destinationHash])
  }

  /// New Message suggests the ten newest peers that aren't contacts, without reading the rest.
  @MainActor
  func testNewMessageReadsOnlyTheNewestPeers() throws {
    let container = try ModelContainer(
      for: PeerEntity.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    for i in 0..<30 {
      let peer = PeerEntity(destinationHash: String(format: "%032x", i), isContact: i == 0)
      peer.lastSeen = Date(timeIntervalSinceNow: -Double(i))
      context.insert(peer)
    }
    XCTAssertEqual(
      try context.fetch(ComposeView.recentPeers).map(\.destinationHash),
      (1...10).map { String(format: "%032x", $0) })
  }
}
