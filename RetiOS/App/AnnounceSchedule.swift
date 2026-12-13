//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation

/// The periodic re-announce interval shared by the LXMF and LXST addresses, modelled on
/// NomadNet's peer announce (`NomadNetworkApp.py:93,507`): announce at start, then again once
/// the interval has passed since the last announce.
enum AnnounceSchedule {
  /// UserDefaults key, also read by `@AppStorage` in `IdentityView`.
  static let intervalKey = "announceInterval"
  /// Five minutes keeps the network quiet; six months still refreshes peers' path tables.
  static let range: ClosedRange<TimeInterval> = (5 * 60)...(180 * 86_400)
  /// NomadNet's default.
  static let defaultInterval: TimeInterval = 6 * 3_600
  /// How often the controllers check whether an announce is due.
  static let tick: Duration = .seconds(60)

  /// The intervals the Identity screen offers, shortest first.
  static let presets: [(label: String, seconds: TimeInterval)] = [
    ("5 minutes", 5 * 60), ("15 minutes", 15 * 60), ("30 minutes", 30 * 60),
    ("1 hour", 3_600), ("3 hours", 3 * 3_600), ("6 hours", 6 * 3_600),
    ("12 hours", 12 * 3_600), ("1 day", 86_400), ("3 days", 3 * 86_400),
    ("1 week", 7 * 86_400), ("2 weeks", 14 * 86_400), ("1 month", 30 * 86_400),
    ("3 months", 90 * 86_400), ("6 months", 180 * 86_400),
  ]

  static func clamp(_ seconds: TimeInterval) -> TimeInterval {
    min(max(seconds, range.lowerBound), range.upperBound)
  }

  /// The stored interval, clamped.
  static var interval: TimeInterval {
    let stored = UserDefaults.standard.double(forKey: intervalKey)
    return clamp(stored > 0 ? stored : defaultInterval)
  }

  static func isDue(last: Date?, interval: TimeInterval, now: Date = Date()) -> Bool {
    guard let last else { return true }
    return now.timeIntervalSince(last) >= interval
  }
}
