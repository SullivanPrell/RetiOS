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

extension Transport {
  /// One interface's block of `rnstatus -A` output, found by `Interface.name`.
  ///
  /// Rendered from the payload Python's `rnstatus` reads (`Reticulum.get_interface_stats()`), so
  /// it lists only the fields this interface reports. The payload carries no IFAC passphrase.
  func rnstatusBlock(named name: String) -> String? {
    Self.rnstatusBlock(from: InterfaceStatsPayload.build(self), named: name)
  }

  /// The same block from a stats payload, such as one the background node sends over RPC.
  static func rnstatusBlock(from stats: MsgPack.Value, named name: String) -> String? {
    var options = RNStatusRenderer.Options()
    options.announceStats = true
    return RNStatusStats(stats)?.interfaces
      .first { $0.string("short_name") == name }
      .map {
        RNStatusRenderer(options: options).renderInterface($0).trimmingCharacters(in: .newlines)
      }
  }
}

/// An `rnstatus -A` interface block as labelled rows in sections, for the detail page.
///
/// It reads the rendered block rather than the stats payload, so the page shows exactly the
/// fields `rnstatus` would, with the renderer's own conditions.
enum InterfaceStatusRows {
  struct Row: Hashable {
    let label: String
    var value: String
  }

  struct Section: Hashable {
    let title: String
    var rows: [Row]
  }

  /// The column-width abbreviations `rnstatus` prints, spelled out.
  private static let labels = [
    "Rem.Tr.ID": "Remote transport ID", "Rem.Vers.": "Remote version",
    "Rem.Csts.": "Remote costs", "Noise Fl.": "Noise floor", "Violatns.": "Violations",
    "Flt. Hits": "Filter hits", "Path Rqs.": "Path requests", "TX Drops": "Send drops",
    "Mem usage": "Memory use", "CPU temp": "CPU temperature", "I2P B32": "I2P address",
  ]

  private static let order = ["Status", "Traffic", "Announces", "Remote Peer", "Device"]

  private static let sectionOf = [
    "Traffic": "Traffic", "Filtered": "Traffic", "TX Drops": "Traffic",
    "Announces": "Announces", "Path Rqs.": "Announces", "Queued": "Announces",
    "Held": "Announces", "Violatns.": "Announces", "Flt. Hits": "Announces",
    "Rem.Tr.ID": "Remote Peer", "Rem.Vers.": "Remote Peer", "Rem.Csts.": "Remote Peer",
    "Noise Fl.": "Device", "CPU load": "Device", "CPU temp": "Device",
    "Mem usage": "Device", "Battery": "Device",
  ]

  /// Rows from the block's `Label : value` lines.
  ///
  /// A line without a label continues the row above it, and the block's first line, the
  /// interface's name, is the page title instead.
  static func sections(from block: String) -> [Section] {
    var rows: [(section: String, row: Row)] = []
    for line in block.split(separator: "\n") {
      let text = line.trimmingCharacters(in: .whitespaces)
      if let colon = text.range(of: " : ") {
        let raw = text[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
        let value = text[colon.upperBound...].trimmingCharacters(in: .whitespaces)
        rows.append((sectionOf[raw] ?? "Status", Row(label: labels[raw] ?? raw, value: value)))
      } else if !text.isEmpty, !rows.isEmpty {
        rows[rows.count - 1].row.value += "\n" + text
      }
    }
    return order.compactMap { title in
      let matching = rows.filter { $0.section == title }.map(\.row)
      return matching.isEmpty ? nil : Section(title: title, rows: matching)
    }
  }
}
