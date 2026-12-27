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
import XCTest

@testable import RetiOS

final class HubPlainStatusTests: XCTestCase {
  /// A room read "Identified, sending HELLO" while it waited for its hub.
  func testProtocolWordingIsReplacedAndTheRestIsKept() {
    XCTAssertEqual(
      RRCHub.plainStatus("Identified, sending HELLO"), "Waiting for the hub to answer…")
    XCTAssertEqual(RRCHub.plainStatus("WELCOME timeout"), "The hub didn't answer")
    XCTAssertEqual(RRCHub.plainStatus("Reconnect in 4s"), "Reconnect in 4s")
  }
}
