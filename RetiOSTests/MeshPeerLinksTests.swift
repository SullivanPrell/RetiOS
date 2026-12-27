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

final class MeshPeerLinksTests: XCTestCase {

  func testPeerStaysUpUntilItsLastLinkCloses() {
    var links = MeshPeerLinks()
    XCTAssertTrue(links.add(.central("x"), to: "peer"))
    XCTAssertFalse(links.add(.peripheral("x"), to: "peer"), "a second link isn't a new peer")
    XCTAssertEqual(links.link(to: "peer"), .central("x"))
    XCTAssertEqual(links.peer(on: .peripheral("x")), "peer")

    XCTAssertNil(links.remove(.central("x")))
    XCTAssertEqual(links.link(to: "peer"), .peripheral("x"))
    XCTAssertEqual(links.remove(.peripheral("x")), "peer")
    XCTAssertNil(links.link(to: "peer"))
    XCTAssertEqual(links.peers, [])
  }

  func testRepeatedAndUnknownLinksChangeNothing() {
    var links = MeshPeerLinks()
    XCTAssertTrue(links.add(.central("x"), to: "peer"))
    XCTAssertFalse(links.add(.central("x"), to: "peer"))
    XCTAssertFalse(links.add(.central("x"), to: "other"))
    XCTAssertNil(links.remove(.central("y")))
    XCTAssertEqual(links.remove(.central("x")), "peer")
  }
}
