//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import ReticulumSwift
import XCTest

@testable import RetiOS

/// The Tools ▸ Lookup pane runs rnpath's default mode: request only when no path is known,
/// then poll until one appears or the deadline passes.
@MainActor
final class PathLookupTests: XCTestCase {

  private final class FakeResolver: RNPathPathResolver {
    var known: Bool
    var requests = 0
    /// Polls after the request before the path appears; nil never.
    var appearsAfter: Int?
    private var polls = 0

    init(known: Bool, appearsAfter: Int? = nil) {
      self.known = known
      self.appearsAfter = appearsAfter
    }

    func hasPath(to destinationHash: Data) -> Bool {
      if !known, requests > 0, let n = appearsAfter {
        polls += 1
        if polls > n { known = true }
      }
      return known
    }
    func requestPath(for destinationHash: Data) { requests += 1 }
    func hopsTo(_ destinationHash: Data) -> UInt8? { known ? 3 : nil }
  }

  private let destination = Data(repeating: 0xAB, count: 16)

  private func run(_ resolver: FakeResolver, timeout: TimeInterval = 1) async -> [PathLookup.Event]
  {
    var events: [PathLookup.Event] = []
    await PathLookup.run(
      destination, resolver: resolver, timeout: timeout, poll: .milliseconds(1)
    ) { events.append($0) }
    return events
  }

  func testKnownPathIsReportedWithoutARequest() async {
    let resolver = FakeResolver(known: true)
    let events = await run(resolver)
    XCTAssertEqual(events, [.alreadyKnown, .found(hops: 3)])
    XCTAssertEqual(resolver.requests, 0)
  }

  func testUnknownPathIsRequestedOnceThenFound() async {
    let resolver = FakeResolver(known: false, appearsAfter: 3)
    let events = await run(resolver)
    XCTAssertEqual(events, [.requested, .found(hops: 3)])
    XCTAssertEqual(resolver.requests, 1)
  }

  func testNoAnswerTimesOut() async {
    let resolver = FakeResolver(known: false)
    let events = await run(resolver, timeout: 0.05)
    XCTAssertEqual(events, [.requested, .timedOut])
    XCTAssertEqual(resolver.requests, 1)
  }
}
