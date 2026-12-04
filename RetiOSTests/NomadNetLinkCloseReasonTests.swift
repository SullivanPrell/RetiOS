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

final class NomadNetLinkCloseReasonTests: XCTestCase {
  /// A link closed by a stamp it couldn't grind in time read "Link closed before the page
  /// loaded", which hid why a first load failed and a retry worked.
  func testAClosedLinkSaysWhyItClosed() {
    XCTAssertTrue(
      ReticulumNomadNetBrowser.closedReason(.stampFailure).contains("link stamp"))
    XCTAssertEqual(
      ReticulumNomadNetBrowser.closedReason(.timeout), "Link establishment timed out")
    XCTAssertEqual(
      ReticulumNomadNetBrowser.closedReason(nil), "Link closed before the page loaded")
  }
}
