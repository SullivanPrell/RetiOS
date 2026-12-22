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

/// Renders a parsed Micron page into SwiftUI views.
///
/// Form fields are rendered as interactive controls. When a link is tapped,
/// `onLinkTapped` is called with the link and the fields it submits; a `p:` link
/// is handled here. A collapsible heading toggles its section when tapped
/// (Browser.py:1155-1178). Rows are scroll targets identified by their index into
/// `page.nodes`. Text is monospaced, as NomadNet draws in terminal cells, in the bundled
/// Ubuntu Sans Mono Nerd Font so pages that use Nerd Font icons show them.
struct MicronView: View {
  /// The PostScript name of the regular face. `UIAppFonts` and `ATSApplicationFontsPath`
  /// register it with its bold and italic faces, which bold and italic spans pick up.
  static let fontName = "UbuntuSansMonoNFM"

  /// The page font at the text style's default size, scaled with Dynamic Type like that style.
  static func font(_ style: Font.TextStyle) -> Font {
    .custom(fontName, size: fontSize(style), relativeTo: style)
  }

  /// Each platform's default point size for the text style, as the system font uses it.
  static func fontSize(_ style: Font.TextStyle) -> CGFloat {
    #if os(macOS)
    let sizes: [Font.TextStyle: CGFloat] = [.title: 22, .title2: 17, .title3: 15]
    return sizes[style] ?? 13
    #else
    let sizes: [Font.TextStyle: CGFloat] = [.title: 28, .title2: 22, .title3: 20]
    return sizes[style] ?? 17
    #endif
  }

  let page: NomadNet.MicronPage
  /// Fetches a page image's bytes. `nil` keeps every image as its alt-text placeholder.
  var loadImage: ((MicronImage) async -> Data?)?
  /// Called when a link is tapped.
  ///
  /// The second argument holds the `field_` values the link submits, keyed by
  /// field name, as `MicronForm.submission(for:in:)` gathers them.
  var onLinkTapped: ((MicronLink, [String: String]) -> Void)?
  /// Fetches a partial with the fields it submits. `nil` leaves partials on their placeholder.
  var loadPartial: ((MicronPartial, [String: String]) async -> [MicronNode])?

  @State private var form = MicronForm()
  /// Each loaded partial's rows, by the partial's index into `nodes`.
  @State private var partialNodes: [Int: [MicronNode]] = [:]
  /// `pid`s a `p:` link asked to reload.
  @State private var partialRefresh: Set<String> = []
  /// The collapsed headings.
  ///
  /// The view resets them from the markup when the page changes.
  @Binding var collapsed: Set<Int>
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  var body: some View {
    let hidden = MicronFold.hidden(page, collapsed: collapsed)
    let runs = MicronTextBlock.runs(
      nodes.indices.filter { !hidden.contains($0) }, where: drawsAsText,
      isArt: { MicronTextBlock.isArt(nodes[$0]) })
    // Not lazy: a jump needs every row's scroll target, and a block holds many.
    // Each child sets its own scroll targets: one set around them all would hide a block's rows.
    VStack(alignment: .leading, spacing: 1) {
      ForEach(runs, id: \.self) { run in
        if drawsAsText(run[0]) {
          MicronTextBlock(
            nodes: run.map { nodes[$0] }, rows: run, foreground: page.foregroundColor,
            onLinkTapped: follow)
        } else {
          VStack(alignment: .leading, spacing: 0) {
            row(run[0])
              .frame(maxWidth: .infinity, alignment: .leading)
              .id(run[0])
          }
          .scrollTargetLayout()
        }
      }
    }
    .font(Self.font(.body))
    .onAppear { reset(page) }
    .onChange(of: page) { _, newPage in reset(newPage) }
    // shortcut: a reload that parses to the same nodes keeps the old partials; key the task on a
    // load counter if NomadNet's reload-refetches-partials behaviour matters.
    .task(id: nodes) { await updatePartials() }
  }

  private var nodes: [MicronNode] { page.nodes }
  /// The page with its loaded partials in place, whose fields a link submits.
  private var formNodes: [MicronNode] { MicronForm.nodes(nodes, partials: partialNodes) }

  /// Whether a row joins a selectable block.
  ///
  /// VoiceOver reads a block as one element, so it keeps a view per row.
  private func drawsAsText(_ index: Int) -> Bool {
    !voiceOver && page.collapsibles[index] == nil && MicronTextBlock.draws(nodes[index])
  }

  private func follow(_ link: MicronLink) {
    if case .refreshPartials(let ids)? = MicronLinkAction.resolve(link, current: nil) {
      partialRefresh.formUnion(ids)
    } else {
      onLinkTapped?(link, form.submission(for: link.fields, in: formNodes))
    }
  }

  /// Field defaults come from every node, so a field in a collapsed section still submits.
  private func reset(_ page: NomadNet.MicronPage) {
    form = MicronForm(defaultsFrom: page.nodes)
    collapsed = MicronFold.initiallyCollapsed(page)
  }

  @ViewBuilder
  private func row(_ index: Int) -> some View {
    let node = nodes[index]
    if page.collapsibles[index] != nil {
      let isCollapsed = collapsed.contains(index)
      Button {
        collapsed.formSymmetricDifference([index])
      } label: {
        nodeView(MicronFold.heading(node, collapsed: isCollapsed, in: page), at: index)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
      .accessibilityHint("Shows or hides this section")
    } else {
      nodeView(node, at: index)
    }
  }

  private func nodeView(_ node: MicronNode, at index: Int) -> MicronNodeView {
    MicronNodeView(
      node: node,
      form: $form,
      partialNodes: partialNodes[index],
      loadImage: loadImage,
      foreground: page.foregroundColor,
      onLinkTapped: follow
    )
  }

  /// Loads each partial, then reloads it every `refreshInterval` seconds or when a `p:` link
  /// names it, checking once a second as `Browser.update_partials` does (Browser.py:1396-1428).
  private func updatePartials() async {
    partialNodes = [:]
    partialRefresh = []
    guard let loadPartial else { return }
    let partials = nodes.indices.compactMap { i -> (Int, MicronPartial)? in
      if case .partial(let p) = nodes[i] { return (i, p) }
      return nil
    }
    guard !partials.isEmpty else { return }
    var due: [Int: Date] = [:]
    while !Task.isCancelled {
      for (index, partial) in partials {
        let asked = partial.pid.map(partialRefresh.contains) ?? false
        guard asked || due[index].map({ $0 <= .now }) ?? true else { continue }
        if let pid = partial.pid { partialRefresh.remove(pid) }
        let started = Date.now
        let loaded = await loadPartial(
          partial, form.submission(for: partial.fields, in: formNodes))
        guard !Task.isCancelled else { return }
        partialNodes[index] = loaded
        form.resetFields(in: loaded)
        due[index] =
          partial.refreshInterval.map { started.addingTimeInterval($0) } ?? .distantFuture
      }
      try? await Task.sleep(for: .seconds(1))
    }
  }

  /// A row of text spans as one paragraph, so it wraps as NomadNet's `urwid.Text` does.
  ///
  /// `nil` when the row holds a link or a field, which still lay out side by side.
  static func paragraph(_ spans: [MicronSpan]) -> AttributedString? {
    var out = AttributedString()
    for span in spans {
      guard case .text(let content, let style) = span else { return nil }
      var run = AttributedString(content)
      var intent: InlinePresentationIntent = []
      if style.bold { intent.insert(.stronglyEmphasized) }
      if style.italic { intent.insert(.emphasized) }
      if !intent.isEmpty { run.inlinePresentationIntent = intent }
      if style.underline { run.swiftUI.underlineStyle = .single }
      if style.strikethrough { run.swiftUI.strikethroughStyle = .single }
      if style.fgColor != .default { run.swiftUI.foregroundColor = color(style.fgColor) }
      if style.bgColor != .default { run.swiftUI.backgroundColor = color(style.bgColor) }
      out += run
    }
    return out
  }

  /// Micron color → SwiftUI, normalised by each case's actual value range.
  ///
  /// The divisor is each component's maximum, not the number of hex digits. A 3-nibble
  /// component is one hex digit parsed `radix: 16`, so 0–15; a 6-digit component is two,
  /// so 0–255 (MicronParser.parseColor3/parseColor6). Dividing by the digit count instead
  /// saturates every color to white: `` `F888 `` gives 8/3 = 2.67, clamped to 1.0.
  static func color(_ c: MicronColor) -> Color {
    switch c {
    case .default: return .primary
    case .rgb3(let r, let g, let b):
      return Color(red: Double(r) / 15, green: Double(g) / 15, blue: Double(b) / 15)
    case .rgb6(let r, let g, let b):
      return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    case .grey(let pct):
      // urwid's `gNN` is a percentage of white (MicronParser.py:821-829).
      return Color(white: Double(pct) / 100)
    }
  }

  /// NomadNet's section indent: two cells per level past the first (MicronParser.py:696-700).
  static func indent(_ depth: Int) -> CGFloat { CGFloat(max(0, depth - 1) * 2) * cellWidth }

  /// The width of one terminal cell, in points.
  static let cellWidth: CGFloat = 8
  /// The height of one terminal row, in points.
  static let cellHeight: CGFloat = 16

  static func frameAlignment(_ alignment: MicronAlignment?) -> Alignment {
    switch alignment {
    case .center: return .center
    case .right: return .trailing
    case .left, nil: return .leading
    }
  }
}

// MARK: - Node

private struct MicronNodeView: View {
  let node: MicronNode
  @Binding var form: MicronForm
  /// A partial's loaded rows; `nil` until it loads.
  var partialNodes: [MicronNode]? = nil
  var loadImage: ((MicronImage) async -> Data?)?
  var foreground: MicronColor? = nil
  var onLinkTapped: ((MicronLink) -> Void)?
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  var body: some View {
    switch node {
    case .emptyLine:
      Spacer().frame(height: 8)

    case .line(let spans, let depth, let alignment):
      MicronSpansView(
        spans: spans, alignment: alignment,
        form: $form, onLinkTapped: onLinkTapped
      )
      .padding(.horizontal, MicronView.indent(depth))

    case .heading(let level, let spans, let depth, _):
      MicronSpansView(
        spans: spans, alignment: .left,
        form: $form, onLinkTapped: onLinkTapped
      )
      .font(headingFont(level: level))
      .padding(.leading, MicronView.indent(depth))

    case .horizontalRule:
      Divider()
        .padding(.vertical, 4)

    case .table(let rows, let alignment, let maxWidth):
      VStack(alignment: .leading, spacing: 0) {
        let lines = MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          MicronNodeView(node: line, form: $form, loadImage: loadImage, onLinkTapped: onLinkTapped)
        }
      }

    case .partial:
      // NomadNet shows an hourglass until the partial loads (MicronParser.py:209).
      let rows =
        partialNodes ?? [.line([.text("\u{29D6}", style: .default)], depth: 0, alignment: .left)]
      VStack(alignment: .leading, spacing: 1) {
        let drawsAsText = { !voiceOver && MicronTextBlock.draws(rows[$0]) }
        let runs = MicronTextBlock.runs(
          Array(rows.indices), where: drawsAsText, isArt: { MicronTextBlock.isArt(rows[$0]) })
        ForEach(runs, id: \.self) { run in
          if drawsAsText(run[0]) {
            MicronTextBlock(
              nodes: run.map { rows[$0] }, foreground: foreground, onLinkTapped: onLinkTapped)
          } else {
            MicronNodeView(
              node: rows[run[0]], form: $form, loadImage: loadImage, onLinkTapped: onLinkTapped)
          }
        }
      }

    case .anchor:
      EmptyView()

    case .image(let image, let depth):
      MicronImageView(image: image, depth: depth, loadImage: loadImage)
    }
  }

  private func headingFont(level: Int) -> Font {
    switch level {
    case 1: return MicronView.font(.title).bold()
    case 2: return MicronView.font(.title2).bold()
    case 3: return MicronView.font(.title3).bold()
    default: return MicronView.font(.headline).bold()
    }
  }
}

// MARK: - Spans

private struct MicronSpansView: View {
  let spans: [MicronSpan]
  let alignment: MicronAlignment
  @Binding var form: MicronForm
  var onLinkTapped: ((MicronLink) -> Void)?

  var body: some View {
    // NOTE: no trailing `Spacer` here. A `Spacer` would force the HStack to
    // always fill the available width with content pinned leading, which
    // silently defeated the `.frame(alignment:)` below—Micron `.center`
    // and `.right` lines always rendered left. Letting the HStack size to
    // its intrinsic width lets the frame alignment actually place the line.
    Group {
      if let paragraph = MicronView.paragraph(spans) {
        Text(paragraph).multilineTextAlignment(textAlignment)
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
            MicronSpanView(span: span, form: $form, onLinkTapped: onLinkTapped)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: swiftAlignment)
  }

  private var textAlignment: TextAlignment {
    switch alignment {
    case .left: return .leading
    case .center: return .center
    case .right: return .trailing
    }
  }

  private var swiftAlignment: Alignment {
    switch alignment {
    case .left: return .leading
    case .center: return .center
    case .right: return .trailing
    }
  }
}

// MARK: - Span

private struct MicronSpanView: View {
  let span: MicronSpan
  @Binding var form: MicronForm
  var onLinkTapped: ((MicronLink) -> Void)?

  var body: some View {
    switch span {
    case .text(let str, let style):
      styledText(str, style: style)
    case .link(let link):
      Button(action: { onLinkTapped?(link) }) {
        linkLabel(for: link)
      }
      .buttonStyle(.plain)
    case .field(let field):
      MicronFieldView(field: field, form: $form)
    }
  }

  /// Link label: underlined, using the markup's own color when it specifies
  /// one, otherwise the app accent (the default tappable-link color).
  ///
  /// Previously a hardcoded `.blue` overrode any markup-specified link color.
  private func linkLabel(for link: MicronLink) -> Text {
    let text = styledText(link.label.isEmpty ? link.url : link.label, style: link.style)
      .underline()
    return link.style.fgColor == .default ? text.foregroundColor(.rnsAccent) : text
  }

  private func styledText(_ content: String, style: MicronStyle) -> Text {
    var t = Text(content)
    if style.bold { t = t.bold() }
    if style.italic { t = t.italic() }
    if style.underline { t = t.underline() }
    if style.strikethrough { t = t.strikethrough() }
    if style.fgColor != .default {
      t = t.foregroundColor(MicronView.color(style.fgColor))
    }
    return t
  }
}

// MARK: - Field

/// Renders a Micron form field as an interactive SwiftUI control.
///
/// - `.text` / `.masked` → `TextField` / `SecureField` with configurable width
/// - `.checkbox`         → `Toggle` bound to its entry in `MicronForm.checked`
/// - `.radio`            → button that sets `form.values[name]` to `field.value` when tapped
private struct MicronFieldView: View {
  let field: MicronField
  @Binding var form: MicronForm

  var body: some View {
    switch field.fieldType {
    case .text:
      // A `WxR` field shows R rows (MicronParser.py:984-995).
      TextField(
        placeholder, text: textBinding,
        axis: MicronForm.lines(field) == nil ? .horizontal : .vertical
      )
      .lineLimit(MicronForm.lines(field) ?? 1, reservesSpace: true)
      .textFieldStyle(.roundedBorder)
      .frame(maxWidth: fieldWidth)
      .font(.caption.monospaced())
      .autocorrectionDisabled()
      .rnsNoAutocapitalization()

    case .masked:
      SecureField(placeholder, text: textBinding)
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: fieldWidth)
        .font(.caption.monospaced())

    case .checkbox:
      Toggle(isOn: checkedBinding) {
        if !field.label.isEmpty {
          Text(field.label).font(.caption)
        }
      }
      .toggleStyle(.switch)
      .controlSize(.mini)
      .accessibilityLabel(field.label.isEmpty ? field.name : field.label)

    case .radio:
      Button(action: { form.values[field.name] = field.value }) {
        HStack(spacing: 4) {
          Image(systemName: isRadioSelected ? "circle.fill" : "circle")
            .font(.caption)
            .foregroundStyle(isRadioSelected ? Color.rnsAccent : .secondary)
          if !field.label.isEmpty {
            Text(field.label)
              .font(.caption)
              .foregroundStyle(.primary)
          }
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(field.label.isEmpty ? field.name : field.label)
      .accessibilityAddTraits(isRadioSelected ? .isSelected : [])
    }
  }

  // MARK: Computed

  private var placeholder: String { field.label.isEmpty ? field.name : field.label }

  /// Translate the `width` column-count to a SwiftUI point width.
  ///
  /// Assumes monospaced character ≈ 8 pt wide; clamp to [64, 320] so a very
  /// wide `width` can't overflow / clip its container.
  private var fieldWidth: CGFloat {
    min(320, CGFloat(max(8, field.width)) * 8)
  }

  private var textBinding: Binding<String> {
    Binding(
      get: { form.values[field.name] ?? field.value },
      set: { form.values[field.name] = $0 }
    )
  }

  /// Each checkbox has its own state, even when it shares a name with another.
  private var checkedBinding: Binding<Bool> {
    let box = MicronForm.Checkbox(name: field.name, value: field.value)
    return Binding(
      get: { form.checked.contains(box) },
      set: { if $0 { form.checked.insert(box) } else { form.checked.remove(box) } }
    )
  }

  private var isRadioSelected: Bool {
    form.values[field.name] == field.value
  }
}

// MARK: - Image

/// A page image, drawn once its bytes load, and its alt text until then (Browser.py:953-996).
///
/// `w=` and `h=` bound it in cells when they're all digits (MicronParser.py:261-265).
private struct MicronImageView: View {
  let image: MicronImage
  let depth: Int
  var loadImage: ((MicronImage) async -> Data?)?
  @State private var data: Data?

  var body: some View {
    Group {
      if let data, let picture = platformImage(data) {
        picture
          .resizable()
          .scaledToFit()
          .frame(
            maxWidth: MicronMedia.cells(image.width).map { CGFloat($0) * MicronView.cellWidth },
            maxHeight: MicronMedia.cells(image.height).map { CGFloat($0) * MicronView.cellHeight }
          )
          .accessibilityLabel(image.altText)
          .accessibilityHidden(image.altText.isEmpty)
      } else {
        Text(image.altText.isEmpty ? image.url : image.altText)
          .italic()
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: MicronView.frameAlignment(image.alignment))
    .padding(.leading, MicronView.indent(depth))
    .task(id: image.url) { data = await loadImage?(image) }
  }
}
