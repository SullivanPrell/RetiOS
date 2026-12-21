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
import ReticulumSwift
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

  func testLastPrecheckedRadioIsSent() {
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

  func testLXMFLinkOpensAConversation() {
    XCTAssertEqual(resolve("lxmf@\(node.uppercased())"), .lxmf(node))
    XCTAssertEqual(
      resolve("lxmf@abc"), .unsupported("Could not open LXMF link: Invalid length for LXMF link"))
  }

  func testUnknownDestinationTypeIsReported() {
    XCTAssertEqual(
      resolve("foo@\(node)", current: "\(node):/page/index.mu"),
      .unsupported("No known handler for destination type foo"))
  }

  func testPartialRefreshLinkNamesItsPartials() {
    XCTAssertEqual(resolve("p:clock:news"), .refreshPartials(["clock", "news"]))
  }

  func testAnchorLinks() {
    XCTAssertEqual(resolve("#top"), .anchor("top"))
    XCTAssertEqual(resolve("#"), .anchor(""))
  }

  func testRRCLinksParseAsHandleRRCLinkDoes() throws {
    let hub = try XCTUnwrap(NomadNetURL.parse(node)?.destinationHash)
    XCTAssertEqual(
      resolve("rrc://\(node)/lobby"), .rrc(.init(hub: hub, destName: nil, room: "lobby")))
    XCTAssertEqual(
      resolve("rrc@/\(node):custom.hub / #Lobby "),
      .rrc(.init(hub: hub, destName: "custom.hub", room: "lobby")))
    XCTAssertEqual(resolve("rrc@\(node)"), .rrc(.init(hub: hub, destName: nil, room: nil)))
    XCTAssertEqual(resolve("rrc@zz/x"), .unsupported("Could not open RRC link: invalid hub hash"))
    XCTAssertEqual(
      resolve("rrc@abcd/x"), .unsupported("Could not open RRC link: hub hash must be 16 bytes"))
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

  // MARK: - Anchors (Browser.py:503-531)

  func testAnchorRowFindsNamedAnchorsAndTheNextHeading() {
    let page = MicronParser.parsePage(">One\ntext\n`:here\nmarked\n>Two\nmore")
    XCTAssertEqual(MicronLinkAction.anchorRow("nope", in: page, top: 0), nil)
    guard let here = MicronLinkAction.anchorRow("here", in: page, top: 0),
      case .line = page.nodes[here]
    else { return XCTFail("\(page.nodes)") }
    let headings = page.nodes.indices.filter {
      if case .heading = page.nodes[$0] { return true }
      return false
    }
    XCTAssertEqual(headings.count, 2)
    XCTAssertEqual(MicronLinkAction.anchorRow("", in: page, top: 0), headings[1])
    XCTAssertEqual(MicronLinkAction.anchorRow("", in: page, top: headings[1]), nil)
  }

  // MARK: - Partials (Browser.py:1204-1229, :1339-1350)

  func testPartialURLResolvesAgainstTheLoadedNodeAndCarriesVariables() {
    let current = NomadNetURL.parse("\(node):/page/index.mu")
    let partial = MicronPartial(url: ":/page/clock.mu", fields: ["pid=clock", "user", "k=v"])
    let url = MicronLinkAction.partialURL(partial, current: current)
    XCTAssertEqual(url?.destinationHash, current?.destinationHash)
    XCTAssertEqual(url?.path, "/page/clock.mu")
    XCTAssertEqual(url?.variables, ["pid": "clock", "k": "v"])
    XCTAssertEqual(partial.pid, "clock")
    XCTAssertNil(MicronLinkAction.partialURL(MicronPartial(url: "/page/a.mu"), current: current))
    XCTAssertNil(MicronLinkAction.partialURL(MicronPartial(url: ":/page/a.mu"), current: nil))
  }

  // MARK: - File downloads (Browser.py:2211-2257)

  func testFileNameComesFromMetadataOrTheLegacyList() {
    let body = Data([0, 1, 2])
    let named = NomadNetFile.file(
      in: body, metadata: .map([(.string("name"), .bytes(Data("a.bin".utf8)))]))
    XCTAssertEqual(named?.name, "a.bin")
    XCTAssertEqual(named?.data, body)
    let legacy = MsgPack.encode(.array([.string("../b.txt"), .bytes(body)]))
    XCTAssertEqual(NomadNetFile.file(in: legacy, metadata: nil)?.name, "b.txt")
    XCTAssertEqual(NomadNetFile.file(in: legacy, metadata: nil)?.data, body)
    XCTAssertNil(NomadNetFile.file(in: Data(">Page".utf8), metadata: nil))
  }

  // Expectations are safe_attachment_name's output in the reticulum-interop venv.
  func testSafeNameMatchesSafeAttachmentName() {
    let cases: [(String, String)] = [
      ("../../etc/passwd", "passwd"), ("a\\b.txt", "b.txt"), ("C:evil.txt", "evil.txt"),
      ("...hidden", "hidden"), ("", "attachment"), ("..", "attachment"), ("ok\u{07}.txt", "ok.txt"),
    ]
    for (name, expected) in cases {
      XCTAssertEqual(NomadNetFile.safeName(.string(name)), expected, name)
    }
    let long = NomadNetFile.safeName(.string(String(repeating: "x", count: 250) + ".tar.gz"))
    XCTAssertEqual(long.count, 200)
    XCTAssertTrue(long.hasSuffix("xxx.gz"), long)
  }

  func testSaveAddsACounterInsteadOfOverwriting() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = try NomadNetFile.save(Data("1".utf8), name: "f.txt", in: dir)
    let second = try NomadNetFile.save(Data("2".utf8), name: "f.txt", in: dir)
    XCTAssertEqual(first.lastPathComponent, "f.txt")
    XCTAssertEqual(second.lastPathComponent, "f.txt.1")
    XCTAssertEqual(try Data(contentsOf: first), Data("1".utf8))
  }

  // MARK: - Fields in tables and partials (Browser.py:403-445 walks every widget)

  func testAFieldInATableIsSubmitted() {
    let sent = submission(
      "`t\n| Field | Value |\n|---|---|\n| Name | `<user`alice> |\n`t", link: ["*"])
    XCTAssertEqual(sent, ["user": "alice"])
  }

  /// A loaded partial's widgets sit in the page's tree, in the partial's place.
  func testALoadedPartialsFieldsAreSubmittedInPageOrder() {
    let page = MicronParser.parsePage(
      "`<?|topic|a`>A\n`{f64a846313b874ee4a357040807f8c77:/page/p.mu}\n`<?|topic|c`>C")
    let index = try? XCTUnwrap(
      page.nodes.firstIndex { if case .partial = $0 { true } else { false } })
    guard let index else { return XCTFail("no partial: \(page.nodes)") }
    let loaded = MicronParser.parsePage("`<?|topic|b`>B\n`<note`hi>").nodes
    let nodes = MicronForm.nodes(page.nodes, partials: [index: loaded])

    var form = MicronForm(defaultsFrom: page.nodes)
    form.resetFields(in: loaded)
    for value in ["a", "b", "c"] { form.checked.insert(.init(name: "topic", value: value)) }
    XCTAssertEqual(form.submission(for: ["*"], in: nodes), ["topic": "a,b,c", "note": "hi"])
    XCTAssertEqual(
      form.submission(for: ["*"], in: page.nodes), ["topic": "a,c"],
      "an unloaded partial has no fields")
  }

  /// NomadNet renders a partial's widgets afresh each time it loads, with the markup's defaults.
  func testReloadingAPartialResetsOnlyItsFields() {
    let loaded = MicronParser.parsePage("`<note`hi>\n`<?|ok|y|*`>OK").nodes
    var form = MicronForm(defaultsFrom: MicronParser.parsePage("`<user`alice>").nodes)
    form.values["user"] = "bob"
    form.values["note"] = "edited"
    form.resetFields(in: loaded)
    XCTAssertEqual(form.values, ["user": "bob", "note": "hi"])
    XCTAssertEqual(form.checked, [.init(name: "ok", value: "y")])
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
