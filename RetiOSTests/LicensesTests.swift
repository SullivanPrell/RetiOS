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

/// The bundled components' licenses require their text to accompany the app.
final class LicensesTests: XCTestCase {
  private let titles = Set(LicensesView.files.map(LicensesView.title))

  func testEveryPinnedPackageShipsItsLicense() throws {
    let resolved = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Package.resolved")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: resolved))
    let pins = try XCTUnwrap((json as? [String: Any])?["pins"] as? [[String: Any]])
    let identities = Set(pins.compactMap { $0["identity"] as? String })
    XCTAssertTrue(identities.contains("reticulumswift"))
    // SwiftTerm uses these only in its command-line tool and off Apple platforms.
    let notLinked: Set = ["h", "swift-argument-parser", "swift-png"]
    XCTAssertEqual(
      identities.subtracting(notLinked).subtracting(titles.map { $0.lowercased() }), [])
  }

  func testComponentsOutsideThePackageListShipTheirLicenses() {
    let expected: Set = [
      "ble-reticulum", "Boost", "Codec2", "i2pd", "Nerd Fonts", "OpenSSL", "Opus",
      "Ubuntu Sans Mono", "Yggdrasil", "Yggdrasil Go modules",
    ]
    XCTAssertEqual(expected.subtracting(titles), [])
  }

  func testTheAppsOwnNoticeAndLicenseComeFirst() {
    XCTAssertEqual(LicensesView.files.prefix(2).map(LicensesView.title), ["NOTICE", "LICENSE"])
  }

  func testEveryFileHasText() {
    for file in LicensesView.files {
      XCTAssertFalse(LicensesView.paragraphs(of: file).isEmpty, file.lastPathComponent)
    }
  }
}
