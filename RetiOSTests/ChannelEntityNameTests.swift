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

/// A hub joined without a name was stored as `RRCHub.name`, which defaults to
/// `prettyhexrep(hubHash)`, so the room list showed `<32 hex chars>` and the WELCOME
/// name was never adopted (it only replaced an empty name).
final class ChannelEntityNameTests: XCTestCase {
  private let hex = "28c7c1a68c735693aa8e6b8193ed44b2"

  func testPrettyHexNameCountsAsUnnamed() throws {
    let hash = try XCTUnwrap(Data(hexString: hex))
    let channel = ChannelEntity(channelHash: hex, name: RNSUtilities.prettyhexrep(hash))
    XCTAssertTrue(channel.isUnnamed)
    XCTAssertEqual(channel.displayName, "<28c7c1a6>")
  }

  func testRealNameIsKept() {
    let channel = ChannelEntity(channelHash: hex, name: "Reticulum Chat")
    XCTAssertFalse(channel.isUnnamed)
    XCTAssertEqual(channel.displayName, "Reticulum Chat")
  }
}
