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
import SwiftUI

#if os(macOS)
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#else
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#endif

/// Consecutive Micron rows as one text view, so a selection can run across them.
///
/// SwiftUI's `textSelection` can't: on iOS it copies a whole `Text`, and on macOS it stops at
/// the end of one.
struct MicronTextBlock: View {
  let nodes: [MicronNode]
  /// Each node's index into the page, which the scroll view jumps to.
  var rows: [Int] = []
  /// The page's `#!fg=` color.
  var foreground: MicronColor?
  var onLinkTapped: ((MicronLink) -> Void)?

  @State private var text = MicronText()
  /// Reading it redraws the fonts when the text size changes.
  @Environment(\.dynamicTypeSize) private var typeSize
  /// The width the page gives the block.
  @State private var width: CGFloat = 0

  var body: some View {
    let isArt = nodes.first.map(Self.isArt) ?? false
    let nodes =
      isArt && width > 0
      ? MicronBox.fit(nodes, columns: Int(width / MicronText.cellWidth)) ?? nodes : nodes
    ZStack(alignment: .topLeading) {
      ForEach(rows, id: \.self) { row in
        Color.clear
          .frame(height: 1)
          .alignmentGuide(.top) {
            -text.top(ofRow: row - rows[0], width: isArt ? .infinity : $0.width)
          }
      }
      let view = MicronTextView(
        text: text, nodes: nodes, foreground: foreground, typeSize: typeSize,
        minWidth: isArt ? width : nil, onLinkTapped: onLinkTapped)
      if isArt {
        ScrollView(.horizontal) { view }
          .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            width = $0
          }
      } else {
        view
      }
    }
    .scrollTargetLayout()
  }

  /// Whether a row is drawn with box or block characters, which wrapping breaks apart.
  ///
  /// Pages lay such rows out for a terminal about 80 cells wide. ``MicronBox`` redraws the ones it
  /// can for a narrower screen, and the rest keep their width and pan sideways together.
  static func isArt(_ node: MicronNode) -> Bool {
    switch node {
    case .table: return true
    case .line(let spans, _, _):
      return spans.contains {
        guard case .text(let string, _) = $0 else { return false }
        return string.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) }
      }
    default: return false
    }
  }

  /// Whether the block can draw `node`.
  ///
  /// Fields, images and partials need views of their own.
  static func draws(_ node: MicronNode) -> Bool {
    switch node {
    case .emptyLine, .horizontalRule, .anchor: return true
    case .partial, .image: return false
    case .line(let spans, _, _), .heading(_, let spans, _, _):
      return !spans.contains { if case .field = $0 { true } else { false } }
    case .table(let rows, let alignment, let maxWidth):
      return MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth)
        .allSatisfy(draws)
    }
  }

  /// `rows` split into runs the block can draw, and the other rows one by one.
  ///
  /// A run is all art or all text.
  static func runs(
    _ rows: [Int], where draws: (Int) -> Bool, isArt: (Int) -> Bool = { _ in false }
  ) -> [[Int]] {
    var out: [[Int]] = []
    for row in rows {
      if draws(row), let last = out.last, last.last == row - 1, draws(row - 1),
        isArt(row) == isArt(row - 1)
      {
        out[out.count - 1].append(row)
      } else {
        out.append([row])
      }
    }
    return out
  }
}

// MARK: - Boxes

/// Redraws boxes and quotes for a screen narrower than the page expects.
enum MicronBox {
  private typealias Cell = (character: Character, span: Int)

  private static let horizontals = Set("─━═╌╍┄┅┈┉")
  private static let verticals = Set("│┃║╎╏┆┇┊┋")
  /// The span index of a line break the wrapping adds.
  private static let lineBreak = -1

  /// The rows, each at most `columns` cells wide, or `nil` when narrowing would break the drawing.
  ///
  /// A row that wraps stays one node with line breaks in it, so row indexes still match the page.
  static func fit(_ nodes: [MicronNode], columns: Int) -> [MicronNode]? {
    let rows = nodes.compactMap { fit($0, columns: columns) }
    return rows.count == nodes.count ? rows : nil
  }

  private static func fit(_ node: MicronNode, columns: Int) -> MicronNode? {
    switch node {
    case .table(let rows, let alignment, let maxWidth):
      func draw(_ maxWidth: Int?) -> [[Cell]] {
        MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth).map {
          if case .line(let spans, _, _) = $0 { cells(spans) } else { [] }
        }
      }
      func cut(_ rows: [[Cell]]) -> Int { rows.joined().count { $0.character == "…" } }
      let narrow = min(maxWidth ?? 100, columns)
      let drawn = draw(narrow)
      // A narrow table cuts long cells short, so one that loses text pans instead.
      guard drawn.allSatisfy({ width($0[...]) <= columns }), cut(drawn) == cut(draw(maxWidth))
      else { return nil }
      return .table(rows: rows, alignment: alignment, maxWidth: narrow)
    case .line(let spans, let depth, let alignment):
      // A section indents both sides by two cells a level.
      let columns = columns - 4 * max(0, depth - 1)
      let row = cells(spans)
      guard width(row[...]) > columns else { return node }
      return fit(row, columns: columns).map {
        .line(rebuild($0, from: spans), depth: depth, alignment: alignment)
      }
    default: return node
    }
  }

  private static func fit(_ row: [Cell], columns: Int) -> [Cell]? {
    let lead = row.prefix { $0.character == " " }
    let body = trimEnd(row.dropFirst(lead.count))
    guard let first = body.first, let last = body.last, body.count > 1 else { return Array(body) }
    let inner = body.dropFirst().dropLast()
    // Columns and block art only line up with the rows around them.
    guard !inner.contains(where: { isArt($0.character) && !horizontals.contains($0.character) })
    else { return nil }

    // A border gives up part of its longest line.
    let excess = width(lead) + width(body) - columns
    guard excess > 0 else { return Array(row[..<body.endIndex]) }
    if let line = longestLine(inner), line.count > excess {
      return row[..<line.startIndex] + Array(row[(line.startIndex + excess)..<body.endIndex])
    }

    // Text wraps inside its borders.
    let opens = isArt(first.character)
    let closes = verticals.contains(last.character)
    let content = trimEnd(closes ? inner : body.dropFirst())
    let indent = content.prefix { $0.character == " " }
    let left = opens ? [first] : []
    let room = columns - width(lead) - left.count - width(indent) - (closes ? 2 : 0)
    guard room >= 8 else { return nil }
    let text = opens ? content.dropFirst(indent.count) : trimEnd(closes ? body.dropLast() : body)
    var out: [Cell] = []
    for (index, line) in wrap(text, width: room).enumerated() {
      if index > 0 { out.append(("\n", lineBreak)) }
      out += lead
      if opens { out.append(index == 0 ? first : (continuation(first.character), first.span)) }
      if opens { out += indent }
      out += line
      if closes {
        let padding: Cell = (" ", last.span)
        out += Array(repeating: padding, count: room - width(line) + 1)
        out.append(last)
      }
    }
    return out
  }

  /// What continues a left border on the next line.
  private static func continuation(_ border: Character) -> Character {
    if verticals.contains(border) { return border }
    return "└┗╚╰".contains(border) ? " " : "│"
  }

  private static func wrap(_ text: ArraySlice<Cell>, width room: Int) -> [ArraySlice<Cell>] {
    var lines: [ArraySlice<Cell>] = []
    var rest = text
    while width(rest) > room {
      var end = rest.startIndex
      var used = 0
      while used + cellWidth(rest[end].character) <= room {
        used += cellWidth(rest[end].character)
        end += 1
      }
      let space = rest[...end].lastIndex { $0.character == " " }
      end = gap(rest[..<end]) ?? space ?? end
      lines.append(trimEnd(rest[..<end]))
      rest = rest[end...].drop { $0.character == " " }
    }
    return lines + [rest]
  }

  /// The last run of three or more spaces, which sets fields such as "Author" and "Started" apart.
  private static func gap(_ text: ArraySlice<Cell>) -> Int? {
    text.indices.last { index in
      text[index...].prefix(3).filter { $0.character == " " }.count == 3
    }
  }

  private static func longestLine(_ row: ArraySlice<Cell>) -> ArraySlice<Cell>? {
    row.split { !horizontals.contains($0.character) }.max { $0.count < $1.count }
  }

  // MARK: Cells

  private static func isArt(_ character: Character) -> Bool {
    character.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) }
  }

  // shortcut: emoji and East Asian text count two cells by range, use NomadNetSwift's wcwidth table
  // if it becomes public.
  private static func cellWidth(_ character: Character) -> Int {
    guard let scalar = character.unicodeScalars.first else { return 0 }
    let isWide =
      scalar.properties.isEmojiPresentation || (0x1100...0x115F).contains(scalar.value)
      || (0x2E80...0xD7A3).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
      || (0xFE30...0xFF60).contains(scalar.value)
    return isWide ? 2 : 1
  }

  private static func width(_ cells: ArraySlice<Cell>) -> Int {
    cells.reduce(0) { $0 + cellWidth($1.character) }
  }

  private static func trimEnd(_ cells: ArraySlice<Cell>) -> ArraySlice<Cell> {
    cells.lastIndex { $0.character != " " }.map { cells[...$0] } ?? []
  }

  private static func cells(_ spans: [MicronSpan]) -> [Cell] {
    spans.enumerated().flatMap { index, span -> [Cell] in
      switch span {
      case .text(let string, _): string.map { ($0, index) }
      case .link(let link): (link.label.isEmpty ? link.url : link.label).map { ($0, index) }
      case .field: []
      }
    }
  }

  /// Puts each stretch of cells back in the span it came from.
  private static func rebuild(_ cells: [Cell], from spans: [MicronSpan]) -> [MicronSpan] {
    var out: [MicronSpan] = []
    var rest = cells[...]
    while let span = rest.first?.span {
      let run = rest.prefix { $0.span == span }
      rest = rest.dropFirst(run.count)
      let string = String(run.map(\.character))
      if span == lineBreak {
        out.append(.text(string, style: .default))
      } else if case .link(var link) = spans[span] {
        link.label = string
        out.append(.link(link))
      } else if case .text(_, let style) = spans[span] {
        out.append(.text(string, style: style))
      }
    }
    return out
  }
}

// MARK: - Text

/// Micron rows laid out with TextKit.
@MainActor
final class MicronText {
  /// Where the view draws the text, as wide as the view.
  let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
  let storage = NSTextStorage()
  private let layout = MicronLayoutManager()
  /// A second layout of the text, for sizes: SwiftUI asks about widths it doesn't go on to use.
  private let measuredContainer = NSTextContainer(size: .zero)
  private let measuredLayout = NSLayoutManager()
  /// What the text last showed.
  private var shown: (nodes: [MicronNode], foreground: MicronColor?, typeSize: DynamicTypeSize)?
  /// Where each row starts in the text.
  private var starts: [Int] = []
  private var links: [MicronLink] = []

  init() {
    container.widthTracksTextView = true
    for (layout, container) in [(layout, container), (measuredLayout, measuredContainer)] {
      container.lineFragmentPadding = 0
      layout.addTextContainer(container)
      storage.addLayoutManager(layout)
    }
  }

  /// Draws `nodes`, and returns whether that changed the text.
  ///
  /// An unchanged text keeps its selection.
  func show(_ nodes: [MicronNode], foreground: MicronColor?, typeSize: DynamicTypeSize = .large)
    -> Bool
  {
    if let shown, shown == (nodes, foreground, typeSize) { return false }
    shown = (nodes, foreground, typeSize)
    starts = []
    links = []
    let out = NSMutableAttributedString()
    for node in nodes {
      starts.append(out.length)
      append(node, to: out, foreground: foreground)
    }
    storage.setAttributedString(out)
    measuredWidth = nil
    return true
  }

  /// The link a `.link` attribute stands for.
  func link(_ url: URL) -> MicronLink? {
    Int(url.absoluteString.dropFirst("micron:".count)).flatMap {
      links.indices.contains($0) ? links[$0] : nil
    }
  }

  func height(width: CGFloat) -> CGFloat {
    fit(width)
    measuredLayout.ensureLayout(for: measuredContainer)
    // Every row ends in a newline, so the fragment after the last one isn't a row.
    return storage.length == 0 ? 0 : ceil(measuredLayout.extraLineFragmentRect.minY)
  }

  /// The width of the longest row without wrapping.
  ///
  /// Kept until the text changes: measuring reads the whole text, and every row's position asks.
  var naturalWidth: CGFloat {
    let width = measuredWidth ?? ceil(storage.size().width)
    measuredWidth = width
    return width
  }
  private var measuredWidth: CGFloat?

  /// How far down the row at `index` starts.
  func top(ofRow index: Int, width: CGFloat) -> CGFloat {
    guard starts.indices.contains(index), starts[index] < storage.length else {
      return height(width: width)
    }
    fit(width)
    let glyph = measuredLayout.glyphIndexForCharacter(at: starts[index])
    return measuredLayout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
  }

  private func fit(_ width: CGFloat) {
    // TextKit can't center a row in an infinite width.
    let size = CGSize(
      width: width.isFinite ? width : naturalWidth, height: .greatestFiniteMagnitude)
    if measuredContainer.size != size { measuredContainer.size = size }
  }

  // MARK: Rows

  private func append(
    _ node: MicronNode, to out: NSMutableAttributedString, foreground: MicronColor?
  ) {
    let paragraph = NSMutableParagraphStyle()
    // Rows any closer overlap their block characters.
    paragraph.paragraphSpacing = 1
    let row = NSMutableAttributedString()
    switch node {
    case .anchor, .partial, .image:
      return
    case .table(let rows, let alignment, let maxWidth):
      for line in MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth) {
        append(line, to: out, foreground: foreground)
      }
      return
    case .emptyLine:
      paragraph.maximumLineHeight = 8
    case .horizontalRule:
      paragraph.minimumLineHeight = 9
      paragraph.maximumLineHeight = 9
    case .line(let spans, let depth, let alignment):
      paragraph.alignment =
        switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
      paragraph.firstLineHeadIndent = MicronView.indent(depth)
      paragraph.headIndent = MicronView.indent(depth)
      paragraph.tailIndent = -MicronView.indent(depth)
      // Wrapped lines keep a paragraph's own indent.
      if alignment == .left, case .text(let start, _)? = spans.first {
        let spaces = start.prefix { $0 == " " }.count
        if spaces <= 8 { paragraph.headIndent += CGFloat(spaces) * Self.cellWidth }
      }
      for span in spans { row.append(run(span, .body, heading: false, foreground: foreground)) }
    case .heading(let level, let spans, let depth, _):
      paragraph.firstLineHeadIndent = MicronView.indent(depth)
      paragraph.headIndent = MicronView.indent(depth)
      let style: Font.TextStyle =
        switch level {
        case 1: .title
        case 2: .title2
        case 3: .title3
        default: .headline
        }
      for span in spans { row.append(run(span, style, heading: true, foreground: foreground)) }
    }
    let end = row.length > 0 ? row.attributes(at: row.length - 1, effectiveRange: nil) : [:]
    row.append(
      NSAttributedString(
        string: "\n",
        attributes: [.font: end[.font] ?? Self.font(.body, bold: false, italic: false)]))
    row.addAttribute(
      .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: row.length))
    if case .horizontalRule = node {
      // A value of its own, so two rules in a row stay two.
      row.addAttribute(.micronRule, value: out.length, range: NSRange(location: 0, length: 1))
    }
    out.append(row)
  }

  private func run(
    _ span: MicronSpan, _ textStyle: Font.TextStyle, heading: Bool, foreground: MicronColor?
  ) -> NSAttributedString {
    let content: String
    var style: MicronStyle
    var attributes: [NSAttributedString.Key: Any] = [:]
    var color = (foreground.map(MicronView.color)).map(PlatformColor.init) ?? Self.label
    switch span {
    case .text(let string, let textStyle): (content, style) = (string, textStyle)
    case .link(let link):
      content = link.label.isEmpty ? link.url : link.label
      style = link.style
      style.underline = true
      color = PlatformColor(Color.rnsAccent)
      attributes[.link] = URL(string: "micron:\(links.count)")
      links.append(link)
    case .field: return NSAttributedString()
    }
    if style.fgColor != .default { color = PlatformColor(MicronView.color(style.fgColor)) }
    attributes[.foregroundColor] = color
    attributes[.font] = Self.font(textStyle, bold: heading || style.bold, italic: style.italic)
    if style.bgColor != .default {
      attributes[.backgroundColor] = PlatformColor(MicronView.color(style.bgColor))
    }
    let line = NSUnderlineStyle.single.rawValue
    if style.underline { attributes[.underlineStyle] = line }
    if style.strikethrough { attributes[.strikethroughStyle] = line }
    return NSAttributedString(string: content, attributes: attributes)
  }

  /// How wide one character of body text is.
  static var cellWidth: CGFloat {
    ("─" as NSString).size(withAttributes: [.font: font(.body, bold: false, italic: false)]).width
  }

  private static func font(_ style: Font.TextStyle, bold: Bool, italic: Bool) -> PlatformFont {
    let face = (bold ? "Bold" : "") + (italic ? "Italic" : "")
    var size = MicronView.fontSize(style)
    #if os(iOS)
    let metrics: UIFont.TextStyle =
      switch style {
      case .title: .title1
      case .title2: .title2
      case .title3: .title3
      case .headline: .headline
      default: .body
      }
    size = UIFontMetrics(forTextStyle: metrics).scaledValue(for: size)
    #endif
    return PlatformFont(name: MicronView.fontName + (face.isEmpty ? "" : "-" + face), size: size)
      ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
  }

  private static var label: PlatformColor {
    #if os(macOS)
    .labelColor
    #else
    .label
    #endif
  }
}

extension NSAttributedString.Key {
  /// Marks a horizontal rule's row.
  fileprivate static let micronRule = NSAttributedString.Key("micronRule")
}

/// Draws a line across each horizontal rule's row.
private final class MicronLayoutManager: NSLayoutManager {
  override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
    super.drawBackground(forGlyphRange: glyphs, at: origin)
    let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    textStorage?.enumerateAttribute(.micronRule, in: characters) { value, range, _ in
      guard value != nil else { return }
      let row = lineFragmentRect(
        forGlyphAt: glyphIndexForCharacter(at: range.location), effectiveRange: nil)
      let line = CGRect(
        x: origin.x + row.minX, y: origin.y + row.midY, width: row.width, height: 1)
      #if os(macOS)
      NSColor.separatorColor.setFill()
      line.fill()
      #else
      UIColor.separator.setFill()
      UIRectFill(line)
      #endif
    }
  }
}

// MARK: - Platform view

/// A read-only, selectable text view that shows a ``MicronText``.
@MainActor
private struct MicronTextView {
  let text: MicronText
  let nodes: [MicronNode]
  let foreground: MicronColor?
  let typeSize: DynamicTypeSize
  /// Set for text that isn't wrapped: as wide as its longest row, or this if wider.
  let minWidth: CGFloat?
  let onLinkTapped: ((MicronLink) -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(text: text) }

  private func size(_ proposal: ProposedViewSize) -> CGSize? {
    if let minWidth {
      let width = max(minWidth, text.naturalWidth)
      return CGSize(width: width, height: text.height(width: width))
    }
    guard let width = proposal.width, width > 0, width.isFinite else { return nil }
    return CGSize(width: width, height: text.height(width: width))
  }

  @MainActor
  final class Coordinator: NSObject {
    let text: MicronText
    var onLinkTapped: ((MicronLink) -> Void)?

    init(text: MicronText) { self.text = text }

    func open(_ url: URL) {
      if let link = text.link(url) { onLinkTapped?(link) }
    }
  }
}

#if os(macOS)
extension MicronTextView: NSViewRepresentable {
  func makeNSView(context: Context) -> NSTextView {
    let view = NSTextView(frame: .zero, textContainer: text.container)
    view.isEditable = false
    view.drawsBackground = false
    view.isVerticallyResizable = false
    view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
    view.displaysLinkToolTips = false
    view.delegate = context.coordinator
    return view
  }

  func updateNSView(_ view: NSTextView, context: Context) {
    context.coordinator.onLinkTapped = onLinkTapped
    if text.show(nodes, foreground: foreground, typeSize: typeSize) {
      view.invalidateIntrinsicContentSize()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
    size(proposal)
  }
}

extension MicronTextView.Coordinator: NSTextViewDelegate {
  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    if let url = link as? URL { open(url) }
    return true
  }
}
#else
extension MicronTextView: UIViewRepresentable {
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView(frame: .zero, textContainer: text.container)
    view.isEditable = false
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.linkTextAttributes = [:]
    view.delegate = context.coordinator
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.onLinkTapped = onLinkTapped
    if text.show(nodes, foreground: foreground, typeSize: typeSize) {
      view.invalidateIntrinsicContentSize()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    size(proposal)
  }
}

extension MicronTextView.Coordinator: UITextViewDelegate {
  func textView(
    _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
  ) -> UIAction? {
    guard case .link(let url) = textItem.content else { return defaultAction }
    return UIAction { [weak self] _ in self?.open(url) }
  }

  /// No menu: the link's URL is only an index, so there's nothing to preview or share.
  func textView(
    _ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu
  ) -> UITextItem.MenuConfiguration? {
    nil
  }
}
#endif
