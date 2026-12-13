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

final class AnnounceScheduleTests: XCTestCase {
  /// Stored intervals outside five minutes … six months are pulled back in, so a hand-edited
  /// default can neither spam the network nor stop announcing.
  func testIntervalIsClampedToFiveMinutesThroughSixMonths() {
    XCTAssertEqual(AnnounceSchedule.clamp(0), 5 * 60)
    XCTAssertEqual(AnnounceSchedule.clamp(299), 5 * 60)
    XCTAssertEqual(AnnounceSchedule.clamp(3_600), 3_600)
    XCTAssertEqual(AnnounceSchedule.clamp(1e12), 180 * 86_400)
    XCTAssertEqual(AnnounceSchedule.presets.first?.seconds, AnnounceSchedule.range.lowerBound)
    XCTAssertEqual(AnnounceSchedule.presets.last?.seconds, AnnounceSchedule.range.upperBound)
  }

  /// Due once the interval has passed since the last announce (NomadNetworkApp.py:507), and
  /// always due when nothing has been announced yet.
  func testDueAfterIntervalOrWhenNeverAnnounced() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    XCTAssertTrue(AnnounceSchedule.isDue(last: nil, interval: 300, now: t0))
    XCTAssertFalse(AnnounceSchedule.isDue(last: t0, interval: 300, now: t0.addingTimeInterval(299)))
    XCTAssertTrue(AnnounceSchedule.isDue(last: t0, interval: 300, now: t0.addingTimeInterval(300)))
  }
}
