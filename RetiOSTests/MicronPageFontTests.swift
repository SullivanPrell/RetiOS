//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CoreText
import XCTest

@testable import RetiOS

/// Pages draw in the bundled Ubuntu Sans Mono, and bold and italic spans find its other faces.
final class MicronPageFontTests: XCTestCase {

  /// CoreText falls back to another font for a name nobody registered, so compare the name back.
  private func postScriptName(_ traits: CTFontSymbolicTraits) -> String? {
    let regular = CTFontCreateWithName(MicronView.fontName as CFString, 17, nil)
    guard !traits.isEmpty else { return CTFontCopyPostScriptName(regular) as String }
    let styled = CTFontCreateCopyWithSymbolicTraits(regular, 17, nil, traits, traits)
    return styled.map { CTFontCopyPostScriptName($0) as String }
  }

  func testEveryFaceTheRendererUsesIsRegistered() {
    XCTAssertEqual(postScriptName([]), "UbuntuSansMonoNFM")
    XCTAssertEqual(postScriptName(.traitBold), "UbuntuSansMonoNFM-Bold")
    XCTAssertEqual(postScriptName(.traitItalic), "UbuntuSansMonoNFM-Italic")
    XCTAssertEqual(postScriptName([.traitBold, .traitItalic]), "UbuntuSansMonoNFM-BoldItalic")
  }
}
