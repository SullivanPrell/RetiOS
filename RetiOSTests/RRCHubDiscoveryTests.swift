//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

@testable import RetiOS

final class RRCHubDiscoveryTests: XCTestCase {
  /// Hubs heard on `rrc.hub` announces list newest first, once per hash, and a name, once
  /// announced, survives later announces without app data (gorrcd sends none).
  @MainActor
  func testDiscoveredHubsDedupeByHashKeepNameAndSortNewestFirst() {
    let nomadNet = NomadNetController()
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
}
