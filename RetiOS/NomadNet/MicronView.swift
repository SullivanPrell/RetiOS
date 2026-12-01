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
/// `onLinkTapped` is called with the link and the fields it submits. A collapsible
/// heading toggles its section when tapped (Browser.py:1155-1178).
struct MicronView: View {
  let page: NomadNet.MicronPage
  /// Fetches a page image's bytes. `nil` keeps every image as its alt-text placeholder.
  var loadImage: ((MicronImage) async -> Data?)?
  /// Called when a link is tapped.
  ///
  /// The second argument holds the `field_` values the link submits, keyed by
  /// field name, as `MicronForm.submission(for:in:)` gathers them.
  var onLinkTapped: ((MicronLink, [String: String]) -> Void)?

  @State private var form = MicronForm()
  @State private var collapsed: Set<Int> = []

  var body: some View {
    let hidden = MicronFold.hidden(page, collapsed: collapsed)
    LazyVStack(alignment: .leading, spacing: 1) {
      ForEach(page.nodes.indices.filter { !hidden.contains($0) }, id: \.self) { index in
        row(index)
      }
    }
    .onAppear { reset(page) }
    .onChange(of: page) { _, newPage in reset(newPage) }
  }

  /// Field defaults come from every node, so a field in a collapsed section still submits.
  private func reset(_ page: NomadNet.MicronPage) {
    form = MicronForm(defaultsFrom: page.nodes)
    collapsed = MicronFold.initiallyCollapsed(page)
  }

  @ViewBuilder
  private func row(_ index: Int) -> some View {
    let node = page.nodes[index]
    if page.collapsibles[index] != nil {
      let isCollapsed = collapsed.contains(index)
      Button {
        collapsed.formSymmetricDifference([index])
      } label: {
        nodeView(MicronFold.heading(node, collapsed: isCollapsed, in: page))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
      .accessibilityHint("Shows or hides this section")
    } else {
      nodeView(node)
    }
  }

  private func nodeView(_ node: MicronNode) -> MicronNodeView {
    MicronNodeView(
      node: node,
      form: $form,
      loadImage: loadImage,
      onLinkTapped: { link in
        onLinkTapped?(link, form.submission(for: link.fields, in: page.nodes))
      }
    )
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
  var loadImage: ((MicronImage) async -> Data?)?
  var onLinkTapped: ((MicronLink) -> Void)?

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
      // Box-drawn columns line up only in a fixed-width font.
      VStack(alignment: .leading, spacing: 0) {
        let lines = MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          MicronNodeView(node: line, form: $form, loadImage: loadImage, onLinkTapped: onLinkTapped)
        }
      }
      .font(.body.monospaced())

    case .partial(let partial):
      MicronPartialView(partial: partial, onLinkTapped: onLinkTapped)

    case .anchor:
      EmptyView()

    case .image(let image, let depth):
      MicronImageView(image: image, depth: depth, loadImage: loadImage)
    }
  }

  private func headingFont(level: Int) -> Font {
    switch level {
    case 1: return .title.bold()
    case 2: return .title2.bold()
    case 3: return .title3.bold()
    default: return .headline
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

// MARK: - Partial

private struct MicronPartialView: View {
  let partial: MicronPartial
  var onLinkTapped: ((MicronLink) -> Void)?

  var body: some View {
    let link = MicronLink(label: partial.url, url: partial.url)
    Button(action: { onLinkTapped?(link) }) {
      Label(partial.url, systemImage: "arrow.right.square")
        .font(.caption.monospaced())
        .foregroundStyle(Color.rnsAccent)
    }
    .buttonStyle(.plain)
  }
}
