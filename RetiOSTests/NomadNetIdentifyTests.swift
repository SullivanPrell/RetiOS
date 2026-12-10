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

final class NomadNetIdentifyTests: XCTestCase {
  /// After a relaunch the button read "anonymous" until a page loaded, so a node the user had
  /// identified to looked forgotten while its page loaded, or when the load failed.
  @MainActor
  func testOpeningANodeShowsItsSavedIdentifySettingBeforeThePageLoads() throws {
    let saved = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    let other = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    let key = NomadNetController.identifyKey(for: saved)
    UserDefaults.standard.set(true, forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }
    let relaunched = NomadNetController()

    relaunched.navigate(to: saved.hexString)
    XCTAssertEqual(relaunched.currentURL?.destinationHash, saved)
    XCTAssertTrue(relaunched.identifyToNode)

    relaunched.navigate(to: other.hexString)
    XCTAssertFalse(relaunched.identifyToNode, "One node's setting must not show for another.")
  }
}
