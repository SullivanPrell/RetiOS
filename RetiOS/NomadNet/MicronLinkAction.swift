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
import NomadNet
import ReticulumSwift

/// The state of a page's form fields, and what a link submits from it.
struct MicronForm: Equatable {
  /// One checkbox.
  ///
  /// Checkboxes that share a name are separate controls (Browser.py:434-443).
  struct Checkbox: Hashable {
    let name: String
    let value: String
  }

  /// Text, masked and radio values, keyed by field name.
  var values: [String: String] = [:]
  var checked: Set<Checkbox> = []

  init() {}

  /// The defaults the markup sets.
  ///
  /// The last prechecked radio of a name is selected: NomadNet leaves every prechecked
  /// `urwid.RadioButton` on, and its walk keeps the last one's value (Browser.py:429-433).
  init(defaultsFrom nodes: [MicronNode]) {
    for field in Self.fields(in: nodes) {
      switch field.fieldType {
      case .text, .masked: values[field.name] = values[field.name] ?? field.value
      case .radio: if field.prechecked { values[field.name] = field.value }
      case .checkbox:
        if field.prechecked { checked.insert(Checkbox(name: field.name, value: field.value)) }
      }
    }
  }

  /// The `field_` values a link with data items `names` sends, gathered as
  /// `Browser.handle_link` walks the page (Browser.py:403-445).
  ///
  /// `*` sends every field, an empty text field is still sent, a checkbox sends its value only
  /// when checked, and checked boxes that share a name are joined with commas in page order.
  func submission(for names: [String], in nodes: [MicronNode]) -> [String: String] {
    let all = names.contains("*")
    var out: [String: String] = [:]
    for field in Self.fields(in: nodes) where all || names.contains(field.name) {
      switch field.fieldType {
      case .text, .masked: out[field.name] = values[field.name] ?? field.value
      case .radio: if values[field.name] == field.value { out[field.name] = field.value }
      case .checkbox:
        guard checked.contains(Checkbox(name: field.name, value: field.value)) else { continue }
        if let existing = out[field.name], !existing.isEmpty {
          out[field.name] = existing + "," + field.value
        } else {
          out[field.name] = field.value
        }
      }
    }
    return out
  }

  // shortcut: reads `.line` and `.heading` rows only, so a field inside a table is not
  // submitted; walk the table's parsed rows when one turns up.
  static func fields(in nodes: [MicronNode]) -> [MicronField] {
    nodes.flatMap { node -> [MicronField] in
      let spans: [MicronSpan]
      switch node {
      case .line(let s, _, _): spans = s
      case .heading(_, let s, _, _): spans = s
      default: spans = []
      }
      return spans.compactMap {
        if case .field(let f) = $0 { return f }
        return nil
      }
    }
  }
}

/// What tapping a Micron link does, decided as `Browser.handle_link` decides it (Browser.py:450-501).
enum MicronLinkAction: Equatable {
  /// Load this NomadNet URL, with any `name=value` items on its backtick tail.
  case page(String)
  /// A link this app can't follow yet, with the message to show.
  case unsupported(String)

  /// `nil` when there is nothing to do: an empty target, or a relative target with no page loaded.
  static func resolve(_ link: MicronLink, current: NomadNetURL?) -> MicronLinkAction? {
    var target = link.url
    guard !target.isEmpty else { return nil }
    if target.hasPrefix("#") { return .unsupported("Can't jump to anchors here yet") }
    if target.hasPrefix("rrc://") { return .unsupported("Can't open RRC links here yet") }

    let components = target.split(separator: "@", omittingEmptySubsequences: false)
    if components.count == 2 {
      switch components[0] {
      case "nnn", "nomadnetwork.node": target = String(components[1])
      case "lxmf", "lxmf.delivery": return .unsupported("Can't open LXMF links here yet")
      case "rrc", "rrc.hub.session": return .unsupported("Can't open RRC links here yet")
      default: return .unsupported("No known handler for destination type \(components[0])")
      }
    } else if target.hasPrefix("p:") {
      return .unsupported("Can't refresh partials here yet")
    } else {
      target = String(components[0])
    }

    // NomadNetURL.parse keeps only `name=value` items, as Browser.retrieve_url does.
    let variables = link.fields.filter { $0.contains("=") }
    let suffix = variables.isEmpty ? "" : "`" + variables.joined(separator: "|")
    return resolveNode(target, current: current).map { .page($0 + suffix) }
  }

  /// A node target as a full URL.
  ///
  /// Python takes only `hash:path` and `:path`; RetiOS also resolves `/path` and a bare
  /// relative path against the page loaded.
  private static func resolveNode(_ target: String, current: NomadNetURL?) -> String? {
    if target.hasPrefix("/") {
      return current.map { $0.destinationHash.hexString + ":" + target }
    }
    if target.hasPrefix(":") {
      return current.map { $0.destinationHash.hexString + ":" + target.dropFirst() }
    }
    let hexLen = NomadNetURL.hashHexLength
    let looksAbsolute =
      target.count >= hexLen
      && target.prefix(hexLen).allSatisfy(\.isHexDigit)
      && (target.count == hexLen || target.dropFirst(hexLen).hasPrefix(":"))
    guard !looksAbsolute, let current else { return target }
    // A relative path resolves against the current page's directory.
    let base = (current.path as NSString).deletingLastPathComponent
    let path = base.hasSuffix("/") ? base + target : base + "/" + target
    return current.destinationHash.hexString + ":" + path
  }
}

/// A table's rows laid out as NomadNet draws them: `MarkdownToMicron.format_table_raw`, then
/// each line parsed as Micron (MicronParser.py:291-311).
enum MicronTable {
  static func nodes(rows: [[String]], alignment: MicronAlignment?, maxWidth: Int?) -> [MicronNode] {
    let align: String
    switch alignment {
    case .left: align = "l"
    case .center: align = "c"
    case .right: align = "r"
    case nil: align = ""
    }
    let lines = MarkdownToMicron(maxWidth: maxWidth ?? 100)
      .formatTableRaw(rows.compactMap(\.first), align: align)
    return MicronParser.parsePage(lines.joined(separator: "\n")).nodes
  }
}
