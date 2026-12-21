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
import SwiftData
import XCTest

@testable import RetiOS

final class LXMFMessageIngestTests: XCTestCase {
  func testSameMessageEnqueuedTwiceIsStoredOnce() async throws {
    let container = try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self,
      ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let source = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let local = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let message = LXMessage(destination: local, source: source, content: "hello")
    try message.pack()

    let ingest = LXMFMessageIngest(
      container: container,
      myHash: local.hash.map { String(format: "%02x", $0) }.joined(),
      notificationManager: nil)
    ingest.enqueue(message)
    ingest.enqueue(message)

    let context = ModelContext(container)
    let all = FetchDescriptor<MessageEntity>()
    var polls = 0
    // 30 s: a CI simulator can starve the utility queue the 0.4 s flush runs on.
    while try context.fetchCount(all) == 0, polls < 300 {
      try await Task.sleep(for: .milliseconds(100))
      polls += 1
    }
    XCTAssertEqual(try context.fetchCount(all), 1)
    // The flush holds `ingest` weakly, and Swift may free a local after its last use.
    withExtendedLifetime(ingest) {}
  }

  /// A save that fails is retried on its own, not only when the next message arrives.
  func testAFailedSaveIsRetriedWithoutAnotherMessage() async throws {
    struct Transient: Error {}
    let container = try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self,
      ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let source = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let local = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let message = LXMessage(destination: local, source: source, content: "hello")
    try message.pack()

    let failures = Counter(2)
    let ingest = LXMFMessageIngest(
      container: container, myHash: local.hash.hexString, notificationManager: nil,
      save: { context in
        if failures.take() { throw Transient() }
        try context.save()
      })
    ingest.enqueue(message)

    let context = ModelContext(container)
    let all = FetchDescriptor<MessageEntity>()
    var polls = 0
    // 120 s: three flushes on a CI simulator that took 14 s for one (run 2026-12-21).
    while try context.fetchCount(all) == 0, polls < 1200 {
      try await Task.sleep(for: .milliseconds(100))
      polls += 1
    }
    // Two saves means the retry after the second failure never ran; three or more that it ran.
    XCTAssertEqual(try context.fetchCount(all), 1, "saves attempted: \(failures.calls)")
    XCTAssertFalse(failures.take(), "both failures were retried")
    withExtendedLifetime(ingest) {}
  }
}

/// Counts down across threads.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var left: Int
  private var taken = 0
  init(_ count: Int) { left = count }
  /// How many times `take()` was called.
  var calls: Int { lock.withLock { taken } }
  /// Whether a count was left, taking one.
  func take() -> Bool {
    lock.withLock {
      taken += 1
      guard left > 0 else { return false }
      left -= 1
      return true
    }
  }
}
