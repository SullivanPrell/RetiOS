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
  /// Such rows keep their width and pan sideways together, as pages lay them out for a terminal
  /// about 100 cells wide.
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
  var naturalWidth: CGFloat { ceil(storage.size().width) }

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
