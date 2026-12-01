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
import XCTest

@testable import RetiOS

/// What a tapped link sends and where it goes, against NomadNet 1.5.1's
/// `Browser.handle_link` (`Browser.py:395-501`).
final class MicronLinkTests: XCTestCase {

  private let node = "0123456789abcdef0123456789abcdef"

  private func submission(
    _ markup: String, link names: [String], edit: (inout MicronForm) -> Void = { _ in }
  )
    -> [String: String]
  {
    let nodes = MicronParser.parsePage(markup).nodes
    var form = MicronForm(defaultsFrom: nodes)
    edit(&form)
    return form.submission(for: names, in: nodes)
  }

  // MARK: - Form submission (Browser.py:403-445)

  func testStarSubmitsEveryField() {
    let sent = submission("`<user`alice>\n`<!|pass`pw>", link: ["*"])
    XCTAssertEqual(sent, ["user": "alice", "pass": "pw"])
  }

  func testCheckedCheckboxSendsItsValueAndUncheckedSendsNothing() {
    let markup = "`<?|agree|yes`>I agree\n`<?|news|weekly`>News"
    var sent = submission(markup, link: ["agree", "news"]) {
      $0.checked.insert(.init(name: "agree", value: "yes"))
    }
    XCTAssertEqual(sent, ["agree": "yes"])
    sent = submission(markup, link: ["agree", "news"])
    XCTAssertEqual(sent, [:])
  }

  func testCheckboxesSharingANameJoinCheckedValuesInPageOrder() {
    let markup = "`<?|topic|a`>A\n`<?|topic|b`>B\n`<?|topic|c`>C"
    let sent = submission(markup, link: ["topic"]) {
      $0.checked.insert(.init(name: "topic", value: "c"))
      $0.checked.insert(.init(name: "topic", value: "a"))
    }
    XCTAssertEqual(sent, ["topic": "a,c"])
  }

  func testPrecheckedCheckboxIsSentByDefault() {
    XCTAssertEqual(submission("`<?|agree|yes|*`>I agree", link: ["agree"]), ["agree": "yes"])
  }

  func testEmptyTextFieldIsStillSent() {
    XCTAssertEqual(submission("`<comment`>", link: ["comment"]), ["comment": ""])
  }

  func testOnlyNamedFieldsAreSent() {
    XCTAssertEqual(submission("`<a`1>\n`<b`2>", link: ["b", "x=1"]), ["b": "2"])
  }

  func testLastPrecheckedRadioWinsAsInAnURWIDGroup() {
    let markup = "`<^|size|s|*`>S\n`<^|size|l|*`>L"
    XCTAssertEqual(submission(markup, link: ["size"]), ["size": "l"])
  }

  // MARK: - Link targets (Browser.py:450-501)

  private func resolve(_ url: String, fields: [String] = [], current: String? = nil)
    -> MicronLinkAction?
  {
    MicronLinkAction.resolve(
      MicronLink(label: "x", url: url, fields: fields),
      current: current.flatMap(NomadNetURL.parse))
  }

  func testNomadNetShorthandOpensTheNode() {
    XCTAssertEqual(resolve("nnn@\(node):/page/a.mu"), .page("\(node):/page/a.mu"))
  }

  func testLXMFLinkIsNotLoadedAsAPage() {
    XCTAssertEqual(
      resolve("lxmf@\(node)", current: "\(node):/page/index.mu"),
      .unsupported("Can't open LXMF links here yet"))
  }

  func testUnknownDestinationTypeIsReported() {
    XCTAssertEqual(
      resolve("foo@\(node)", current: "\(node):/page/index.mu"),
      .unsupported("No known handler for destination type foo"))
  }

  func testPartialRefreshLinkIsNotLoadedAsAPage() {
    XCTAssertEqual(
      resolve("p:clock", current: "\(node):/page/index.mu"),
      .unsupported("Can't refresh partials here yet"))
  }

  func testAnchorAndRRCLinksAreReported() {
    XCTAssertEqual(resolve("#top"), .unsupported("Can't jump to anchors here yet"))
    XCTAssertEqual(resolve("rrc://\(node)/lobby"), .unsupported("Can't open RRC links here yet"))
  }

  func testNodeTargetsResolveAsBefore() {
    let current = "\(node):/page/dir/index.mu"
    XCTAssertEqual(resolve(":/page/a.mu", current: current), .page("\(node):/page/a.mu"))
    XCTAssertEqual(resolve("/page/a.mu", current: current), .page("\(node):/page/a.mu"))
    XCTAssertEqual(resolve("\(node):/page/a.mu"), .page("\(node):/page/a.mu"))
    XCTAssertEqual(resolve("b.mu", current: current), .page("\(node):/page/dir/b.mu"))
  }

  func testVariablesRideTheURLTail() {
    XCTAssertEqual(
      resolve(
        ":/page/a.mu", fields: ["user", "k=v", "bad=x=y"], current: "\(node):/page/index.mu"),
      .page("\(node):/page/a.mu`k=v|bad=x=y"))
    XCTAssertEqual(NomadNetURL.parse("\(node):/page/a.mu`k=v|bad=x=y")?.variables, ["k": "v"])
  }

  // MARK: - Tables (MicronParser.py:291-311)

  func testTableRendersAsABoxNotRawMarkdown() {
    let page = MicronParser.parsePage("`t\n| Name | Age |\n|---|---:|\n| `!Al`! | 7 |\n`t")
    guard case .table(let rows, let alignment, let maxWidth)? = page.nodes.first else {
      return XCTFail("no table node: \(page.nodes)")
    }
    let text = MicronTable.nodes(rows: rows, alignment: alignment, maxWidth: maxWidth)
      .map(Self.plainText).joined(separator: "\n")
    XCTAssertFalse(text.contains("---"), text)
    XCTAssertFalse(text.contains("`!"), text)
    XCTAssertTrue(text.hasPrefix("\u{250C}"), text)
    // `---:` right-aligns the second column; the bold markup is parsed, not shown.
    XCTAssertTrue(text.contains("\u{2502} Al   \u{2502}   7 \u{2502}"), text)
  }

  // MARK: - Rendering

  func testStyledWordsJoinOneParagraphWithBackgroundColor() throws {
    let page = MicronParser.parsePage("plain `!bold`! `B00fblue`b end")
    guard case .line(let spans, _, _)? = page.nodes.first else { return XCTFail("\(page.nodes)") }
    XCTAssertGreaterThan(spans.count, 1)
    let text = try XCTUnwrap(MicronView.paragraph(spans))
    XCTAssertEqual(String(text.characters), "plain bold blue end")
    XCTAssertEqual(text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count, 1)
    XCTAssertEqual(text.runs.filter { $0.swiftUI.backgroundColor != nil }.count, 1)

    let linked = MicronParser.parsePage("see `[here`:/page/a.mu] now").nodes
    guard case .line(let linkSpans, _, _)? = linked.first else { return XCTFail("\(linked)") }
    XCTAssertNil(MicronView.paragraph(linkSpans))
  }

  private static func plainText(_ node: MicronNode) -> String {
    guard case .line(let spans, _, _) = node else { return "" }
    return spans.map {
      if case .text(let s, _) = $0 { return s }
      return ""
    }.joined()
  }
}
