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

/// The app's notice and license, then the license of each component in it.
///
/// A component is one text file in `Resources/Licenses`, titled by its filename.
struct LicensesView: View {
  static let files: [URL] =
    ["NOTICE", "LICENSE"].compactMap { Bundle.main.url(forResource: $0, withExtension: nil) }
    + (Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? [])
    .sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }

  static func title(_ file: URL) -> String {
    file.deletingPathExtension().lastPathComponent
  }

  /// Split up because one `Text` as long as the GPL is slow to lay out.
  static func paragraphs(of file: URL) -> [String] {
    ((try? String(contentsOf: file, encoding: .utf8)) ?? "")
      .components(separatedBy: "\n\n")
      .filter { !$0.isEmpty }
  }

  var body: some View {
    rnsSettingsContainer {
      ForEach(Self.files, id: \.self) { file in
        NavigationLink(Self.title(file)) { LicenseTextView(file: file) }
      }
    }
    .rnsScreenBackground()
    .navigationTitle("Licenses")
    .rnsInlineNavigationTitle()
  }
}

private struct LicenseTextView: View {
  let file: URL

  var body: some View {
    let paragraphs = LicensesView.paragraphs(of: file)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(paragraphs.indices, id: \.self) { Text(paragraphs[$0]) }
      }
      .font(.footnote)
      .textSelection(.enabled)
      .padding()
    }
    .rnsScreenBackground()
    .navigationTitle(LicensesView.title(file))
    .rnsInlineNavigationTitle()
  }
}
