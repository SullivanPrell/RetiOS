//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import SwiftUI

#if os(iOS)
import UIKit
import Runestone
#endif

// MARK: - iOS and iPadOS only
//
// The editor is Runestone's `TextView`, and Runestone is UIKit-only. XcodeGen links it with
// `destinationFilters: [iOS]`, so every `Runestone` symbol below must stay inside `#if os(iOS)`.
//
// The Mac app has no Pages section: `NomadSection` has no `.pages` case there, and PagesView.swift
// and MicronPageEditorView.swift are `#if os(iOS)`. A Mac version needs syntax coloring at least,
// for example an `NSTextView` with an `NSTextStorage` delegate. A plain `TextEditor` doesn't let an
// author tell markup from prose.

// MARK: - Tree-sitter capture styling
//
// Maps each tree-sitter-micron `highlights.scm` capture name to a color role and font weight. Plain
// data, outside the `#if os(iOS)` gate, so tests on macOS can reach it.

/// A color role from the RNS brand palette (`Design/RNSBrand.swift`).
///
/// Deliberately not resolved to `UIColor` here—`UIColor` is UIKit, and this
/// type must build on macOS for `RetiOSTests`. See `MicronEditorTheme` below
/// for the half of this that does resolve to `UIColor`, which has no reason
/// to exist outside iOS and stays inside the guard.
enum MicronCaptureColor: Equatable {
  case accent, textPrimary, textSecondary, success, info, textMuted
}

struct MicronCaptureStyle: Equatable {
  let color: MicronCaptureColor
  let bold: Bool
  let italic: Bool
}

/// The capture names of tree-sitter-micron's `queries/highlights.scm`, mapped to a color and
/// weight.
///
/// `rnsWarning` and `rnsError` are left out, because `MicronLinter` uses them for real problems on
/// the same screen.
enum MicronCaptureStyling {
  static let styles: [String: MicronCaptureStyle] = [
    "markup.heading": MicronCaptureStyle(color: .accent, bold: true, italic: false),
    "function.builtin": MicronCaptureStyle(color: .accent, bold: true, italic: false),
    "keyword": MicronCaptureStyle(color: .accent, bold: false, italic: false),
    "markup.link": MicronCaptureStyle(color: .accent, bold: false, italic: false),
    "markup.bold": MicronCaptureStyle(color: .textPrimary, bold: true, italic: false),
    "markup.italic": MicronCaptureStyle(color: .textPrimary, bold: false, italic: true),
    "markup.underline": MicronCaptureStyle(color: .textPrimary, bold: false, italic: false),
    "markup.link.label": MicronCaptureStyle(color: .textPrimary, bold: false, italic: false),
    "markup.link.url": MicronCaptureStyle(color: .textSecondary, bold: false, italic: false),
    "markup.raw.block": MicronCaptureStyle(color: .textSecondary, bold: false, italic: false),
    "string": MicronCaptureStyle(color: .textSecondary, bold: false, italic: false),
    "constant.numeric": MicronCaptureStyle(color: .success, bold: false, italic: false),
    "number": MicronCaptureStyle(color: .success, bold: false, italic: false),
    "constant.builtin": MicronCaptureStyle(color: .success, bold: true, italic: false),
    "variable": MicronCaptureStyle(color: .info, bold: false, italic: false),
    "attribute": MicronCaptureStyle(color: .info, bold: true, italic: false),
    "label": MicronCaptureStyle(color: .info, bold: true, italic: false),
    "property": MicronCaptureStyle(color: .info, bold: false, italic: false),
    "comment": MicronCaptureStyle(color: .textMuted, bold: false, italic: true),
    "string.escape": MicronCaptureStyle(color: .textMuted, bold: false, italic: false),
    "punctuation.special": MicronCaptureStyle(color: .textMuted, bold: false, italic: false),
  ]

  /// Returns the style for `highlightName`, falling back through its dotted prefixes.
  ///
  /// Runestone leaves this fallback to the theme (`CreatingATheme.md`). `styles` covers every
  /// capture the grammar emits, so the fallback is for captures the grammar adds later.
  static func style(for highlightName: String) -> MicronCaptureStyle? {
    var components = highlightName.components(separatedBy: ".")
    while !components.isEmpty {
      let candidate = components.joined(separator: ".")
      if let match = styles[candidate] { return match }
      components.removeLast()
    }
    return nil
  }
}

#if os(iOS)

// MARK: - The editor

/// A source editor for Micron (`.mu`) documents, over Runestone's `TextView`.
///
/// Static configuration belongs in `makeUIView(context:)`. `updateUIView(_:context:)` runs on every
/// keystroke, and several of Runestone's setters have side effects: `isEditable` can resign first
/// responder, and `theme` triggers a full layout. So `updateUIView` must be cheap and idempotent.
struct MicronSourceEditor: UIViewRepresentable {
  @Binding var text: String
  var isEditable: Bool = true

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text)
  }

  func makeUIView(context: Context) -> TextView {
    let view = TextView()
    view.editorDelegate = context.coordinator

    // Markup editing, not prose editing. Every one of these is a
    // correctness fix, not a preference: iOS happily turns `"` into a
    // curly quote and `--` into an em dash, and Micron's parser does not
    // recognize either. Autocapitalisation alone silently breaks
    // lower-case tag names.
    view.autocorrectionType = .no
    view.autocapitalizationType = .none
    view.smartQuotesType = .no
    view.smartDashesType = .no
    view.smartInsertDeleteType = .no
    view.spellCheckingType = .no
    view.keyboardType = .asciiCapable

    view.showLineNumbers = true
    view.lineSelectionDisplayType = .line
    view.isLineWrappingEnabled = true
    view.lineBreakMode = .byWordWrapping
    // Micron is space-indented in every reference page NomadNet ships.
    view.indentStrategy = .space(length: 2)
    view.textContainerInset = UIEdgeInsets(top: 12, left: 4, bottom: 12, right: 12)
    // Lets the last line scroll clear of the keyboard instead of sitting
    // flush against it.
    view.verticalOverscrollFactor = 0.3
    view.isFindInteractionEnabled = true

    view.backgroundColor = UIColor(Color.rnsCanvas)
    let accent = UIColor(Color.rnsAccent)
    view.insertionPointColor = accent
    view.selectionBarColor = accent
    view.selectionHighlightColor = accent.withAlphaComponent(0.25)

    view.isEditable = isEditable

    // `setState` is the documented way to install text and theme. It builds the line manager and
    // runs the first parse, which gives `MicronEditorTheme` the captures to color.
    //
    // shortcut: this builds the state on the main queue, which is fine for a page of a few
    // kilobytes; move it off the main queue if the editor ever opens large files.
    view.setState(TextViewState(text: text, theme: MicronEditorTheme.shared, language: .micron))

    return view
  }

  func updateUIView(_ uiView: TextView, context: Context) {
    // The coordinator outlives any single `self`, so refresh its binding
    // handle before anything can call back into it.
    context.coordinator.text = $text

    if uiView.isEditable != isEditable {
      uiView.isEditable = isEditable
    }

    // Never assign `uiView.text` here. Runestone's `text` setter swaps the backing `StringView`
    // without rebuilding the line manager, which leaves layout objects that point into the old
    // string and can crash. `setState` rebuilds everything and clamps the selection.
    //
    // Reload only for a change from outside the editor. Typing writes the binding, which brings
    // control back here with the view and the binding already equal, so this comparison is also the
    // re-entrancy guard.
    if uiView.text != text {
      // `addUndoAction: true`, NOT the default. `setState` defaults to
      // false, which REPLACES the document without registering an undo
      // operation—and that discards the whole existing undo stack. Every
      // insert-palette tap and every builder sheet goes through this path
      // (they mutate the binding, not the view), so with the default a
      // single "Bold" tap made every keystroke before it un-undoable.
      // With true, the replacement registers as one undo group and prior
      // history survives.
      uiView.setState(
        TextViewState(text: text, theme: MicronEditorTheme.shared, language: .micron),
        addUndoAction: true)
    }
  }

  /// Delegate target and owner of the representable's mutable state.
  ///
  /// SwiftUI retains it for the lifetime of the view's identity, which `editorDelegate` needs
  /// because it's `weak`.
  final class Coordinator: TextViewDelegate {
    var text: Binding<String>

    init(text: Binding<String>) {
      self.text = text
    }

    func textViewDidChange(_ textView: TextView) {
      let new = textView.text
      // Guard the write as well as the read. Writing an unchanged value
      // still invalidates the SwiftUI view tree, and `textViewDidChange`
      // fires for edits that leave the string identical.
      guard new != text.wrappedValue else { return }
      text.wrappedValue = new
    }
  }
}

// MARK: - Theme

/// Runestone `Theme` wired to the RNS design tokens.
///
/// Shared, because Runestone holds the theme for the lifetime of the state, and a new one per
/// `setState` would rebuild the font metrics. Runestone passes capture names through unchanged, and
/// `MicronCaptureStyling` maps them.
///
/// The hairline widths and the marked-text corner radius keep the protocol's defaults, which use a
/// Runestone value that isn't public.
private final class MicronEditorTheme: Theme {
  @MainActor static let shared = MicronEditorTheme()

  /// Dynamic Type-aware, but capped.
  ///
  /// Runestone caches an estimated line
  /// height off `theme.font` when the state is built, so this is sampled at
  /// state-construction time—a content-size change mid-session needs a new
  /// `setState` to take effect. The cap keeps the gutter from eating half the
  /// width at the top accessibility sizes.
  let font: UIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
    for: .monospacedSystemFont(ofSize: 14, weight: .regular),
    maximumPointSize: 28
  )
  let lineNumberFont: UIFont = UIFontMetrics(forTextStyle: .caption1).scaledFont(
    for: .monospacedSystemFont(ofSize: 12, weight: .regular),
    maximumPointSize: 22
  )

  let textColor = UIColor(Color.rnsTextPrimary)

  let gutterBackgroundColor = UIColor(Color.rnsCanvas)
  let gutterHairlineColor = UIColor(Color.rnsBorder)
  let lineNumberColor = UIColor(Color.rnsTextMuted)

  let selectedLineBackgroundColor = UIColor(Color.rnsSurface)
  let selectedLinesLineNumberColor = UIColor(Color.rnsTextSecondary)
  let selectedLinesGutterBackgroundColor = UIColor(Color.rnsSurfaceRaised)

  let invisibleCharactersColor = UIColor(Color.rnsTextMuted)

  let pageGuideHairlineColor = UIColor(Color.rnsBorder)
  let pageGuideBackgroundColor = UIColor(Color.rnsSurface)

  let markedTextBackgroundColor = UIColor(Color.rnsSurfaceRaised)

  private init() {}

  // MARK: Tree-sitter capture styling
  //
  // The capture → color/weight policy itself is `MicronCaptureStyling`,
  // above the `#if os(iOS)` guard. What's left here is resolving each
  // `MicronCaptureColor` to a dynamic `UIColor`, which has no reason to
  // exist outside iOS.

  private static let accentColor = resolvedColor(Color.rnsAccent)
  private static let textPrimaryColor = resolvedColor(Color.rnsTextPrimary)
  private static let textSecondaryColor = resolvedColor(Color.rnsTextSecondary)
  private static let successColor = resolvedColor(Color.rnsSuccess)
  private static let infoColor = resolvedColor(Color.rnsInfo)
  private static let textMutedColor = resolvedColor(Color.rnsTextMuted)

  /// Resolves a brand `Color` to a *dynamic* `UIColor`—deferred to draw
  /// time, per trait collection, so it doesn't go stale across a Light/Dark
  /// switch the way a plain `UIColor(Color.x)` captured once at first touch
  /// would.
  private static func resolvedColor(_ color: Color) -> UIColor {
    let base = UIColor(color)
    return UIColor { traits in base.resolvedColor(with: traits) }
  }

  private static func uiColor(for captureColor: MicronCaptureColor) -> UIColor {
    switch captureColor {
    case .accent: return accentColor
    case .textPrimary: return textPrimaryColor
    case .textSecondary: return textSecondaryColor
    case .success: return successColor
    case .info: return infoColor
    case .textMuted: return textMutedColor
    }
  }

  func textColor(for highlightName: String) -> UIColor? {
    MicronCaptureStyling.style(for: highlightName).map { Self.uiColor(for: $0.color) }
  }

  func font(for highlightName: String) -> UIFont? { nil }

  func fontTraits(for highlightName: String) -> FontTraits {
    guard let style = MicronCaptureStyling.style(for: highlightName) else { return [] }
    var traits: FontTraits = []
    if style.bold { traits.insert(.bold) }
    if style.italic { traits.insert(.italic) }
    return traits
  }

  func shadow(for highlightName: String) -> NSShadow? { nil }

  // MARK: Find interaction

  /// Overridden only to move the find highlights onto the brand accent; the
  /// protocol's default uses `systemYellow`, which collides with nothing in
  /// this file but matches nothing in the app either.
  func highlightedRange(
    forFoundTextRange foundTextRange: NSRange,
    ofStyle style: UITextSearchFoundTextStyle
  ) -> HighlightedRange? {
    let accent = UIColor(Color.rnsAccent)
    switch style {
    case .found:
      return HighlightedRange(
        range: foundTextRange,
        color: accent.withAlphaComponent(0.22),
        cornerRadius: 3)
    case .highlighted:
      return HighlightedRange(
        range: foundTextRange,
        color: accent.withAlphaComponent(0.45),
        cornerRadius: 3)
    case .normal:
      return nil
    @unknown default:
      return nil
    }
  }
}

#endif
