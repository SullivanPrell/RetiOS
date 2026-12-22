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
import XCTest

@testable import RetiOS

/// Consecutive rows share one text view, so a selection can run across them.
@MainActor
final class MicronTextBlockTests: XCTestCase {

  private func runs(_ markup: String) -> [[Int]] {
    let nodes = MicronParser.parsePage(markup).nodes
    return MicronTextBlock.runs(Array(nodes.indices)) { MicronTextBlock.draws(nodes[$0]) }
  }

  func testTextRowsJoinAndAFieldSplitsThem() {
    XCTAssertEqual(runs(">A\nx\n\n-\nsee `[here`:/page/a.mu]"), [[0, 1, 2, 3, 4]])
    XCTAssertEqual(runs("x\n`<name`>\ny\nz"), [[0], [1], [2, 3]])
  }

  func testHiddenRowsSplitTheRun() {
    XCTAssertEqual(MicronTextBlock.runs([0, 1, 4, 5]) { _ in true }, [[0, 1], [4, 5]])
  }

  func testBoxArtIsARunOfItsOwn() {
    let nodes = MicronParser.parsePage("title\n┌──┐\n│ `[a`:/page/a.mu] │\n└──┘\n\nprose").nodes
    XCTAssertEqual(
      MicronTextBlock.runs(
        Array(nodes.indices), where: { MicronTextBlock.draws(nodes[$0]) },
        isArt: { MicronTextBlock.isArt(nodes[$0]) }),
      [[0], [1, 2, 3], [4, 5]])
  }

  func testTheTextHoldsEveryRowAndItsLinks() throws {
    let nodes = MicronParser.parsePage(">A\nx `!b`! y\nsee `[here`:/page/a.mu] now").nodes
    let text = MicronText()
    XCTAssertTrue(text.show(nodes, foreground: nil))
    XCTAssertFalse(text.show(nodes, foreground: nil), "An unchanged text keeps its selection.")
    XCTAssertEqual(text.storage.string, "A\nx b y\nsee here now\n")
    let at = (text.storage.string as NSString).range(of: "here").location
    let url = try XCTUnwrap(
      text.storage.attribute(.link, at: at, effectiveRange: nil) as? URL)
    XCTAssertEqual(text.link(url)?.url, ":/page/a.mu")
    XCTAssertEqual(text.top(ofRow: 0, width: 300), 0)
    XCTAssertLessThan(text.top(ofRow: 1, width: 300), text.top(ofRow: 2, width: 300))
    XCTAssertLessThan(text.top(ofRow: 2, width: 300), text.height(width: 300))
  }

  #if os(iOS)
  @Observable
  fileprivate final class Position {
    var top: Int? = 0
  }

  private struct Page: View {
    let page: NomadNet.MicronPage
    @Bindable var position: Position

    var body: some View {
      ScrollView { MicronView(page: page, collapsed: .constant([])) }
        .modifier(MicronScrollPosition(row: $position.top))
    }
  }

  private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
    (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { all(type, in: $0) }
  }

  /// SwiftUI sizes a view at widths it doesn't go on to use, such as a window's minimum.
  func testTryingANarrowWidthDoesNotRewrapTheText() async throws {
    let nodes = MicronParser.parsePage(String(repeating: "word ", count: 100)).nodes
    let host = UIHostingController(rootView: MicronTextBlock(nodes: nodes))
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    try await Task.sleep(for: .seconds(1))
    let view = try XCTUnwrap(all(UITextView.self, in: host.view).first)
    XCTAssertEqual(view.textContainer.size.width, view.bounds.width)

    _ = host.sizeThatFits(in: CGSize(width: 120, height: CGFloat.greatestFiniteMagnitude))
    XCTAssertEqual(view.textContainer.size.width, view.bounds.width)
  }

  /// A box wider than the screen pans sideways instead of wrapping its borders.
  func testWideBoxArtKeepsOneLinePerRow() async throws {
    let bar = String(repeating: "─", count: 98)
    let page = MicronParser.parsePage(
      "┌\(bar)┐\n│ short\(String(repeating: " ", count: 92))│\n└\(bar)┘")
    let host = UIHostingController(rootView: Page(page: page, position: Position()))
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    try await Task.sleep(for: .seconds(1))
    let view = try XCTUnwrap(all(UITextView.self, in: host.view).first)
    XCTAssertGreaterThan(view.bounds.width, window.bounds.width)
    let text = MicronText()
    _ = text.show(page.nodes, foreground: nil)
    XCTAssertEqual(view.bounds.height, text.height(width: 10_000), accuracy: 1)
  }

  /// A jump still lands on its row.
  func testARowInsideABlockIsAScrollTarget() async throws {
    let page = MicronParser.parsePage(
      (0..<200).map { "line \($0)" }.joined(separator: "\n"))
    let position = Position()
    let host = UIHostingController(rootView: Page(page: page, position: position))
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    try await Task.sleep(for: .seconds(1))
    let views = all(UITextView.self, in: host.view)
    XCTAssertEqual(views.count, 1)
    let scroll = try XCTUnwrap(
      sequence(first: views[0] as UIView, next: \.superview).dropFirst()
        .compactMap { $0 as? UIScrollView }.first)
    let text = MicronText()
    _ = text.show(page.nodes, foreground: nil)
    let row = text.top(ofRow: 100, width: views[0].bounds.width)
    XCTAssertGreaterThan(row, 1000)

    position.top = 100
    try await Task.sleep(for: .seconds(1))
    let inset = scroll.adjustedContentInset.top
    XCTAssertEqual(scroll.contentOffset.y + inset, row, accuracy: 3)
  }
  #endif
}
