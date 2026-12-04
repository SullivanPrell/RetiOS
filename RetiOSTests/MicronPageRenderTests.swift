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

/// Collapsible headings, multi-row fields and page images, against NomadNet 1.5.1's
/// `Browser.py` and `MicronParser.py`.
final class MicronPageRenderTests: XCTestCase {

  private let node = "0123456789abcdef0123456789abcdef"

  // MARK: - Folds (Browser.py:1127-1178)

  func testInitiallyCollapsedHeadingsComeFromThePage() {
    let page = MicronParser.parsePage("`->A\nx\n`+>B\ny")
    XCTAssertEqual(MicronFold.initiallyCollapsed(page), [0])
  }

  func testCollapsedHeadingHidesItsSectionAndOpenHidesNothing() {
    let page = MicronParser.parsePage("`->A\nx\ny\n>B\nz")
    XCTAssertEqual(MicronFold.hidden(page, collapsed: [0]), [1, 2])
    XCTAssertEqual(MicronFold.hidden(page, collapsed: []), [])
  }

  func testNestedCollapsedSectionsHideTheirUnion() {
    let page = MicronParser.parsePage("`->A\n`->>B\nx\n>>C\ny\n>D")
    XCTAssertEqual(MicronFold.hidden(page, collapsed: [1]), [2])
    XCTAssertEqual(MicronFold.hidden(page, collapsed: [0, 1]), [1, 2, 3, 4])
  }

  func testHiddenSectionKeepsItsFieldDefaults() {
    let page = MicronParser.parsePage("`->A\n`<name`alice>\n>B\n`[Go`:/page/go.mu`*]")
    XCTAssertEqual(MicronFold.hidden(page, collapsed: [0]), [1])
    let form = MicronForm(defaultsFrom: page.nodes)
    XCTAssertEqual(form.submission(for: ["*"], in: page.nodes), ["name": "alice"])
  }

  /// A jump opens every collapsed section that holds the row (Browser.py:1193-1202).
  func testRevealingARowOpensTheSectionsThatHoldIt() {
    // Rows: 0 A, 1 B, 2 x, 3 C, 4 D, 5 y. A folds 1..<3, B folds 2..<3, D folds 5..<6.
    let page = MicronParser.parsePage("`->A\n`->>B\nx\n>C\n`->D\ny")
    XCTAssertEqual(MicronFold.revealing(2, in: page, collapsed: [0, 1, 4]), [4])
    XCTAssertEqual(MicronFold.revealing(1, in: page, collapsed: [0, 1, 4]), [1, 4])
    XCTAssertEqual(MicronFold.revealing(3, in: page, collapsed: [0, 1, 4]), [0, 1, 4])
    XCTAssertEqual(MicronFold.revealing(5, in: page, collapsed: [0, 4]), [0])
  }

  /// The glyph goes before the heading text (MicronParser.py:425-432), from the page's `#!fold`.
  func testHeadingShowsTheGlyphForItsState() {
    let page = MicronParser.parsePage("#!fold - +\n`->A")
    XCTAssertEqual(
      MicronFold.heading(page.nodes[0], collapsed: true, in: page),
      .heading(
        level: 1, spans: [.text("+ ", style: .default), .text("A", style: .default)], depth: 1,
        slug: "a"))
    XCTAssertEqual(
      MicronFold.heading(page.nodes[0], collapsed: false, in: page),
      .heading(
        level: 1, spans: [.text("- ", style: .default), .text("A", style: .default)], depth: 1,
        slug: "a"))
  }

  // MARK: - WxR fields (MicronParser.py:984-995)

  func testMultiRowTextFieldHasItsRowsAndSingleRowHasNone() {
    func field(_ markup: String) -> MicronField {
      MicronForm.fields(in: MicronParser.parsePage(markup).nodes)[0]
    }
    XCTAssertEqual(MicronForm.lines(field("`<20x5|msg`>")), 5)
    XCTAssertNil(MicronForm.lines(field("`<20|msg`>")))
    XCTAssertNil(MicronForm.lines(field("`<!20x5|pw`>")))
  }

  // MARK: - Images (Browser.py:953-996, :1204-1229)

  func testImageURLResolvesAsParseURLDoes() throws {
    let current = try XCTUnwrap(NomadNetURL.parse(node + ":/page/index.mu"))
    let other = "fedcba9876543210fedcba9876543210"
    let hash = try XCTUnwrap(Data(hex: node))
    let otherHash = try XCTUnwrap(Data(hex: other))

    XCTAssertEqual(MicronMedia.target(":/media/a.webp", current: current)?.path, "/media/a.webp")
    XCTAssertEqual(MicronMedia.target(":/media/a.webp", current: current)?.hash, hash)
    XCTAssertEqual(MicronMedia.target(other + ":/media/b.webp", current: current)?.hash, otherHash)
    XCTAssertEqual(MicronMedia.target(other, current: nil)?.path, "/page/index.mu")
    XCTAssertEqual(MicronMedia.target(other + ":", current: nil)?.path, "/page/index.mu")
    XCTAssertNil(MicronMedia.target(":/media/a.webp", current: nil))
    XCTAssertNil(MicronMedia.target("/media/a.webp", current: current))
    XCTAssertNil(MicronMedia.target("a:b:c", current: current))
    XCTAssertNil(MicronMedia.target("+" + other.dropFirst() + ":/x", current: current))
  }

  /// Python's `umsgpack.packb({"path": "/media/logo.webp", "key": None})`, RNS 1.6.1.
  func testMediaRequestMatchesPythonsEncoding() {
    let packed = MsgPack.encode(MicronMedia.request(path: "/media/logo.webp"))
    XCTAssertEqual(packed.hexString, "82a470617468b02f6d656469612f6c6f676f2e77656270a36b6579c0")
  }

  /// `w=` and `h=` apply only when all digits (MicronParser.py:261-265).
  func testImageSizeAppliesOnlyToDigits() {
    XCTAssertEqual(MicronMedia.cells("12"), 12)
    XCTAssertNil(MicronMedia.cells("1.5"))
    XCTAssertNil(MicronMedia.cells("-3"))
    XCTAssertNil(MicronMedia.cells("\u{00B2}"))
    XCTAssertNil(MicronMedia.cells(nil))
  }
}
