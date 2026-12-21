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

  /// The page in widget order, each loaded partial's nodes in place of the partial, as
  /// `Browser.handle_link` walks them (Browser.py:403-445).
  static func nodes(_ page: [MicronNode], partials: [Int: [MicronNode]]) -> [MicronNode] {
    page.indices.flatMap { partials[$0] ?? [page[$0]] }
  }

  /// Puts the fields in `nodes` back to their markup defaults, as NomadNet draws a partial's
  /// widgets afresh each time it loads.
  mutating func resetFields(in nodes: [MicronNode]) {
    let fresh = MicronForm(defaultsFrom: nodes)
    let names = Set(Self.fields(in: nodes).map(\.name))
    for name in names { values[name] = fresh.values[name] }
    checked = checked.filter { !names.contains($0.name) }.union(fresh.checked)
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

  /// The fields in `nodes`, a table's from the rows it draws (MicronParser.py:291-311).
  static func fields(in nodes: [MicronNode]) -> [MicronField] {
    nodes.flatMap { node -> [MicronField] in
      let spans: [MicronSpan]
      switch node {
      case .line(let s, _, _): spans = s
      case .heading(_, let s, _, _): spans = s
      case .table(let rows, let alignment, let maxWidth):
        return fields(in: MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth))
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
  /// Jump to an anchor on this page; an empty name jumps to the next heading (Browser.py:503-531).
  case anchor(String)
  /// Open a conversation with this LXMF destination, as lowercase hex (Browser.py:549-589).
  case lxmf(String)
  /// Open an RRC hub, and a room on it (Browser.py:592-632).
  case rrc(RRCLink)
  /// Reload the partials with these `pid` values (Browser.py:495-496).
  case refreshPartials([String])
  /// A link this app can't follow, with the message to show.
  case unsupported(String)

  /// An `rrc@` or `rrc://` target: `hex[:dest]/room`.
  struct RRCLink: Equatable {
    let hub: Data
    let destName: String?
    let room: String?
  }

  /// `nil` when there is nothing to do: an empty target, or a relative target with no page loaded.
  static func resolve(_ link: MicronLink, current: NomadNetURL?) -> MicronLinkAction? {
    var target = link.url
    guard !target.isEmpty else { return nil }
    if target.hasPrefix("#") { return .anchor(String(target.dropFirst())) }
    if target.hasPrefix("rrc://") { return rrcLink(String(target.dropFirst(6))) }

    let components = target.split(separator: "@", omittingEmptySubsequences: false)
    if components.count == 2 {
      switch components[0] {
      case "nnn", "nomadnetwork.node": target = String(components[1])
      case "lxmf", "lxmf.delivery": return lxmfLink(String(components[1]))
      case "rrc", "rrc.hub.session": return rrcLink(String(components[1]))
      default: return .unsupported("No known handler for destination type \(components[0])")
      }
    } else if target.hasPrefix("p:") {
      let ids = target.split(separator: ":", omittingEmptySubsequences: false).dropFirst()
      return .refreshPartials(ids.map(String.init))
    } else {
      target = String(components[0])
    }

    // NomadNetURL.parse keeps only `name=value` items, as Browser.retrieve_url does.
    let variables = link.fields.filter { $0.contains("=") }
    let suffix = variables.isEmpty ? "" : "`" + variables.joined(separator: "|")
    return resolveNode(target, current: current).map { .page($0 + suffix) }
  }

  private static func lxmfLink(_ target: String) -> MicronLinkAction {
    guard target.count == NomadNetURL.hashHexLength else {
      return .unsupported("Could not open LXMF link: Invalid length for LXMF link")
    }
    guard target.allSatisfy(isHex) else {
      return .unsupported(
        "Could not open LXMF link: Could not decode destination hash from LXMF link")
    }
    return .lxmf(target.lowercased())
  }

  private static func isHex(_ c: Character) -> Bool { c.isASCII && c.isHexDigit }

  private static func rrcLink(_ target: String) -> MicronLinkAction {
    var rest = Substring(target.trimmingCharacters(in: .whitespacesAndNewlines))
    if rest.hasPrefix("/") { rest = rest.dropFirst() }
    let (hubPart, room) = partition(rest, "/")
    let (hex, dest) = partition(hubPart, ":")
    let hexPart = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard hexPart.count % 2 == 0, hexPart.allSatisfy(isHex) else {
      return .unsupported("Could not open RRC link: invalid hub hash")
    }
    guard let hub = NomadNetURL.parse(hexPart)?.destinationHash else {
      return .unsupported(
        "Could not open RRC link: hub hash must be \(NomadNetURL.hashHexLength / 2) bytes")
    }
    let destName = dest.trimmingCharacters(in: .whitespacesAndNewlines)
    var roomName = room.trimmingCharacters(in: .whitespacesAndNewlines)
    while roomName.hasPrefix("#") { roomName.removeFirst() }
    roomName = roomName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return .rrc(
      RRCLink(
        hub: hub, destName: destName.isEmpty ? nil : destName,
        room: roomName.isEmpty ? nil : roomName))
  }

  /// Python's `str.partition`: the text before the first `separator`, and the text after it.
  private static func partition(_ s: Substring, _ separator: Character) -> (Substring, Substring) {
    guard let i = s.firstIndex(of: separator) else { return (s, "") }
    return (s[..<i], s[s.index(after: i)...])
  }

  /// The row a jump to `#name` scrolls to, as `Browser._jump_to_anchor` picks it (Browser.py:503-531).
  ///
  /// A named anchor is looked up; `nil` means unknown. An empty name is the first heading
  /// after `top`, the row at the top of the screen; `nil` means there is none.
  static func anchorRow(_ name: String, in page: NomadNet.MicronPage, top: Int) -> Int? {
    if !name.isEmpty { return page.anchors[name] }
    return page.nodes.indices.first {
      guard $0 > top, case .heading = page.nodes[$0] else { return false }
      return true
    }
  }

  /// The URL a partial loads from, with its `name=value` items as variables (Browser.py:1204-1229,
  /// :1339-1350). `nil` when the URL is malformed.
  static func partialURL(_ partial: MicronPartial, current: NomadNetURL?) -> NomadNetURL? {
    var target = partial.url
    if target.hasPrefix(":") {
      guard let current else { return nil }
      target = current.destinationHash.hexString + target
    }
    let variables = partial.fields.filter { $0.contains("=") }
    return NomadNetURL.parse(
      target + (variables.isEmpty ? "" : "`" + variables.joined(separator: "|")))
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

extension MicronPartial {
  /// The `pid=` field that names this partial for `p:` links (MicronParser.py:203-206).
  var pid: String? {
    fields.last { $0.hasPrefix("pid=") }.map {
      String($0.split(separator: "=", omittingEmptySubsequences: false)[1])
    }
  }
}

/// A `/file/` response, saved as `Browser.file_received` saves it (Browser.py:2211-2257).
enum NomadNetFile {
  /// The file in a response: a resource's `name` metadata, or the legacy `[name, data]` list.
  ///
  /// `nil` means the node sent plain bytes, which NomadNet renders as a page.
  static func file(in data: Data, metadata: MsgPack.Value?) -> (name: String, data: Data)? {
    if case .map(let pairs)? = metadata,
      let name = pairs.first(where: { $0.0 == .string("name") || $0.0 == .bytes(Data("name".utf8)) }
      )
    {
      return (safeName(name.1), data)
    }
    if case .array(let list)? = try? MsgPack.decode(data), list.count == 2,
      case .bytes(let body) = list[1]
    {
      return (safeName(list[0]), body)
    }
    return nil
  }

  /// `ConversationMessage.safe_attachment_name`: a remote name reduced to one path component
  /// (Conversation.py:868-889).
  static func safeName(_ value: MsgPack.Value) -> String {
    var name: String
    switch value {
    case .string(let s): name = s
    case .bytes(let b): name = String(decoding: b, as: UTF8.self)
    default: name = ""
    }
    name.unicodeScalars.removeAll { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
    name = String(
      name.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? "")
    if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
    name = String(name.drop { $0 == "." })
    if name.isEmpty { return "attachment" }
    let scalars = Array(name.unicodeScalars)
    guard scalars.count > 200 else { return name }
    // os.path.splitext: the extension starts at the last dot that isn't leading.
    let dot = scalars.lastIndex(of: ".").flatMap { $0 > 0 ? $0 : nil } ?? scalars.count
    let ext = scalars[dot...].prefix(16)
    var out = String.UnicodeScalarView(scalars[..<dot].prefix(200 - ext.count))
    out.append(contentsOf: ext)
    return String(out)
  }

  /// Writes `data` into `directory` as `name`, or `name.1`, `name.2`, … when it's taken.
  static func save(_ data: Data, name: String, in directory: URL) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var url = directory.appending(path: name)
    var counter = 0
    while FileManager.default.fileExists(atPath: url.path) {
      counter += 1
      url = directory.appending(path: "\(name).\(counter)")
    }
    try data.write(to: url, options: .withoutOverwriting)
    return url
  }
}

extension MicronForm {
  /// The rows of a multi-row text field (`WxR`, MicronParser.py:984-995), or `nil` for one row.
  static func lines(_ field: MicronField) -> Int? {
    field.fieldType == .text && field.rows > 1 ? field.rows : nil
  }
}

/// A page's collapsible headings, as `Browser.init_folds` and `Browser.fold_changed` show them
/// (Browser.py:1127-1178).
enum MicronFold {
  /// The headings the markup starts collapsed with `` `-> ``.
  static func initiallyCollapsed(_ page: NomadNet.MicronPage) -> Set<Int> {
    Set(page.collapsibles.filter(\.value).keys)
  }

  /// The nodes hidden while the `collapsed` headings are folded (`Browser.hidden_indices`).
  static func hidden(_ page: NomadNet.MicronPage, collapsed: Set<Int>) -> Set<Int> {
    Set(collapsed.filter { page.collapsibles[$0] != nil }.flatMap { page.foldSection(of: $0) })
  }

  /// `collapsed` without the headings whose sections hold `row`, so a jump to it shows it
  /// (`Browser.reveal_index`, Browser.py:1193-1202).
  static func revealing(_ row: Int, in page: NomadNet.MicronPage, collapsed: Set<Int>) -> Set<Int> {
    collapsed.filter { page.collapsibles[$0] == nil || !page.foldSection(of: $0).contains(row) }
  }

  /// A collapsible heading with its fold glyph before the text (MicronParser.py:425-432).
  ///
  /// The glyphs are the page's: NomadNetSwift keeps one `#!fold` pair per page, where Python
  /// keeps the pair in effect at each heading.
  static func heading(_ node: MicronNode, collapsed: Bool, in page: NomadNet.MicronPage)
    -> MicronNode
  {
    guard case .heading(let level, let spans, let depth, let slug) = node else { return node }
    let glyph = collapsed ? page.foldClosedGlyph : page.foldOpenGlyph
    return .heading(
      level: level, spans: [.text(glyph + " ", style: .default)] + spans, depth: depth, slug: slug)
  }
}

/// A page image's source and request, as `Browser` loads one (Browser.py:953-996).
enum MicronMedia {
  /// Where an image URL points, as `Browser.parse_url` reads it (Browser.py:1204-1229).
  ///
  /// Takes `hash`, `hash:path` and `:path` on the page's node. An empty path is
  /// `/page/index.mu`, and anything else is `nil`.
  static func target(_ url: String, current: NomadNetURL?) -> (hash: Data, path: String)? {
    let parts = url.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count <= 2 else { return nil }
    let path = parts.count == 2 && !parts[1].isEmpty ? String(parts[1]) : "/page/index.mu"
    if parts[0].isEmpty {
      guard parts.count == 2, let current else { return nil }
      return (current.destinationHash, path)
    }
    guard parts[0].count == NomadNetURL.hashHexLength,
      parts[0].allSatisfy({ $0.isASCII && $0.isHexDigit }),
      let hash = Data(hex: String(parts[0]))
    else { return nil }
    return (hash, path)
  }

  /// The `/media` request data: `{"path": path, "key": None}` (Browser.py:993-996).
  static func request(path: String) -> MsgPack.Value {
    .map([(.string("path"), .string(path)), (.string("key"), .nil)])
  }

  /// A `w=` or `h=` value in cells, applied only when it's all digits (MicronParser.py:261-265).
  static func cells(_ value: String?) -> Int? {
    guard let value, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else {
      return nil
    }
    return Int(value)
  }
}
