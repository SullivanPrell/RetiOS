//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Combine
import NomadNet
import SwiftData
import SwiftUI

// NomadNetBrowserContent is the inner content—no NavigationStack—so
// it can be embedded in NomadNetContainerView without nesting stacks.
struct NomadNetBrowserContent: View {
  @Binding var isFullScreen: Bool
  @Environment(NomadNetController.self) private var nomadNet
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var urlInput = ""
  @FocusState private var urlBarFocused: Bool
  /// The page row at the top of the screen, by its index into the page's nodes.
  @State private var topRow: Int?
  /// The page's collapsed headings, kept here so an anchor jump can open its section.
  @State private var collapsed: Set<Int> = []
  /// An RRC link to a hub not yet joined, waiting for the user to confirm it.
  @State private var pendingRRC: MicronLinkAction.RRCLink?

  var body: some View {
    VStack(spacing: 0) {
      if !isFullScreen {
        urlBar
        Divider()
      }
      pageContent
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .rnsCanvasBackground()
    .overlay(alignment: .bottomTrailing) {
      if isFullScreen { fullScreenControls }
    }
    .preference(key: HidesTabBarKey.self, value: isFullScreen)
  }

  /// An iPhone has room for the address or for every control beside it, not both.
  private var isCompact: Bool { sizeClass == .compact }

  // MARK: - Full screen

  private var fullScreenControls: some View {
    HStack(spacing: 0) {
      if nomadNet.isLoading { ProgressView().frame(width: 44, height: 44) }
      barButton("Back", systemImage: "chevron.left") { nomadNet.goBack() }
        .disabled(!nomadNet.canGoBack)
      barButton("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
        isFullScreen = false
      }
    }
    .tint(Color.rnsAccent)
    .background(.regularMaterial, in: Capsule())
    .padding()
  }

  private func barButton(
    _ title: String, systemImage: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        // Body-sized symbols are only ~17pt—pad the hit region to 44x44pt.
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(title)
  }

  /// Forward, Identify and Favorite, which the compact address bar has no room for.
  private var moreMenu: some View {
    Menu {
      Button("Forward", systemImage: "chevron.right") { nomadNet.goForward() }
        .disabled(!nomadNet.canGoForward)
      Toggle(
        "Identify to This Node", systemImage: "person.fill.checkmark",
        isOn: Binding(get: { nomadNet.identifyToNode }, set: { nomadNet.setIdentify($0) }))
      if let hash = currentNodeHash { FavoriteStarButton(hash: hash, inMenu: true) }
    } label: {
      Image(systemName: "ellipsis.circle")
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
    .accessibilityLabel("Page Options")
  }

  // MARK: - URL bar

  private var urlBar: some View {
    HStack(spacing: 8) {
      Button(action: { nomadNet.goBack() }) {
        Image(systemName: "chevron.left")
      }
      // Body-sized chevrons are only ~17pt—pad the hit region to 44x44pt.
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
      .accessibilityLabel("Back")
      .disabled(!nomadNet.canGoBack)
      .keyboardShortcut("[", modifiers: .command)

      if !isCompact {
        Button(action: { nomadNet.goForward() }) {
          Image(systemName: "chevron.right")
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("Forward")
        .disabled(!nomadNet.canGoForward)
        .keyboardShortcut("]", modifiers: .command)
      }

      TextField("hash:path  e.g. abc123…:/page/index.mu", text: $urlInput)
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
        .rnsNoAutocapitalization()
        .font(.caption.monospaced())
        .focused($urlBarFocused)
        .onSubmit { navigate() }
        #if os(iOS)
      // Match the address content and label Return as the load action.
      // (Not folded into rnsHashFieldStyle—that helper forces a body
      // font that would enlarge this deliberately compact caption bar.)
      .keyboardType(.asciiCapable)
      .submitLabel(.go)
        #endif

      // Identify ("log in") toggle—reveals the local identity to the current
      // node so it can serve logged-in / gated content, exactly like
      // Python NomadNet's per-node "Identify when connecting". Persisted
      // per-node; toggling reloads the page so it takes effect at once.
      // Only meaningful once a page is loaded (there's a node to log in to).
      if nomadNet.currentURL != nil, !isCompact {
        Button(action: { nomadNet.setIdentify(!nomadNet.identifyToNode) }) {
          Image(systemName: nomadNet.identifyToNode ? "person.fill.checkmark" : "person")
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .tint(nomadNet.identifyToNode ? Color.rnsAccent : Color.rnsTextSecondary)
        .accessibilityLabel(
          nomadNet.identifyToNode
            ? "Identified to this node. Tap to browse anonymously."
            : "Browsing anonymously. Tap to identify (log in) to this node."
        )
        .help(
          nomadNet.identifyToNode
            ? "Identified — click to browse anonymously"
            : "Identify to this node (log in)")

        // Star the node being browsed. Deliberately the same glyph and
        // colors as the star in NomadNodeRow (Peers/Favorites lists) so
        // both affordances read as one control. Same condition as the
        // identify button: with no page loaded there is nothing to star.
        if let hash = currentNodeHash {
          FavoriteStarButton(hash: hash)
        }
      }

      if nomadNet.isLoading {
        ProgressView()
          .scaleEffect(0.75)
      } else {
        Button(action: {
          if urlInput.isEmpty { nomadNet.reload() } else { navigate() }
        }) {
          Image(systemName: urlInput.isEmpty ? "arrow.clockwise" : "arrow.right.circle.fill")
        }
        .accessibilityLabel(urlInput.isEmpty ? "Reload" : "Navigate")
      }

      if isCompact, nomadNet.currentURL != nil {
        moreMenu
        barButton("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
          urlBarFocused = false
          isFullScreen = true
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    // This is a bar the app draws itself, sitting directly under the system
    // toolbar. A flat fill left it as the one obviously non-glass surface
    // abutting chrome that the OS had already restyled.
    .rnsBarMaterial()
    // `onChange`, not `onReceive(controller.$currentURL)`: @Observable
    // publishes no Combine projection. It also fires only on a real change
    // rather than on every assignment, which is what this call site needs.
    .onChange(of: nomadNet.currentURL) { _, _ in syncURLBar() }
    // `onChange` alone left the address blank on a page that was plainly
    // loaded. Each branch of the section switcher is its own view identity,
    // so re-entering Browse rebuilds this view with `urlInput` back at ""—and
    // the Peers list's Browse button sets `currentURL` and flips the
    // section in the same update, so the change lands before this view
    // exists and `onChange` never fires for it. Seed from the loaded page.
    .onAppear { syncURLBar() }
  }

  /// Mirror the loaded page's address into the field.
  ///
  /// Never clobbers text the
  /// user is actively editing—only syncs while the field isn't focused.
  private func syncURLBar() {
    guard !urlBarFocused, let url = nomadNet.currentURL else { return }
    urlInput = url.toString()
  }

  // MARK: - Favorites

  /// Hex form of the browsed node's hash.
  ///
  /// NomadNetURL carries `Data`; the
  /// entity keys on the 32-char hex string, so everything here goes through
  /// this one conversion.
  private var currentNodeHash: String? {
    nomadNet.currentURL?.destinationHash.hexString
  }

  // MARK: - Page content

  @ViewBuilder
  private var pageContent: some View {
    let hasPage = !nomadNet.currentNodes.isEmpty

    if hasPage || nomadNet.isLoading {
      // Keep the page visible; any error from a link tap appears as a banner, above the
      // page so a jump to row 0 doesn't hide it.
      if let error = nomadNet.errorMessage, hasPage {
        Label(error, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(Color.rnsWarning)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let file = nomadNet.downloadedFile {
        ShareLink(item: file) {
          Label("Saved \(file.lastPathComponent)", systemImage: "arrow.down.circle")
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      ScrollView {
        MicronView(
          page: nomadNet.currentPage ?? NomadNet.MicronPage(nodes: []),
          loadImage: { await nomadNet.imageData(for: $0) },
          onLinkTapped: { link, fields in handleLink(link, fields: fields) },
          loadPartial: { partial, fields in await nomadNet.loadPartial(partial, fields: fields) },
          collapsed: $collapsed
        )
        .foregroundStyle(nomadNet.currentPage?.foregroundColor.map(MicronView.color) ?? .primary)
      }
      // Margins, not padding: rows then span the scroll view, so keeping a row at the top
      // after a layout change can't shift the page sideways.
      .contentMargins(16, for: .scrollContent)
      // Clear of the full-screen controls.
      .contentMargins(.bottom, isFullScreen ? 76 : 16, for: .scrollContent)
      .modifier(MicronScrollPosition(row: $topRow))
      .background(nomadNet.currentPage?.backgroundColor.map(MicronView.color) ?? .clear)
      // A new page opens at the top, then jumps to its `anchor` variable once laid out
      // (Browser.py:1947-1949).
      .onChange(of: nomadNet.currentPage) { _, _ in
        topRow = 0
        guard let name = nomadNet.currentURL?.variables["anchor"] else { return }
        Task { @MainActor in jump(to: name) }
      }
      .confirmationDialog(
        "Join this RRC hub?",
        isPresented: Binding(get: { pendingRRC != nil }, set: { if !$0 { pendingRRC = nil } }),
        titleVisibility: .visible, presenting: pendingRRC
      ) { link in
        Button("Join") {
          nomadNet.openRRC(link)
          pendingRRC = nil
        }
        Button("Cancel", role: .cancel) { pendingRRC = nil }
      } message: { link in
        Text("Hub \(link.hub.hexString)" + (link.room.map { "\nRoom #\($0)" } ?? ""))
      }
    } else if let error = nomadNet.errorMessage {
      // Full-screen error only on initial load failure (no page to show).
      // Uses RNSEmptyState (not a bare ContentUnavailableView) so it fills
      // the pane on macOS—otherwise the fixed-size card lets this whole
      // VStack center vertically and drags the URL bar into the middle.
      RNSEmptyState(
        title: "Page Unavailable",
        systemImage: "exclamationmark.triangle",
        description: error,
        actionTitle: "Retry"
      ) { nomadNet.reload() }
    } else {
      emptyState
    }
  }

  private var emptyState: some View {
    RNSEmptyState(
      title: "No Page Loaded",
      systemImage: "network",
      description: "Enter a NomadNet node hash to browse Micron pages over the mesh."
    )
  }

  // MARK: - Navigation

  private func navigate() {
    urlBarFocused = false
    let trimmed = urlInput.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return }
    nomadNet.navigate(to: trimmed)
  }

  private func handleLink(_ link: MicronLink, fields: [String: String]) {
    switch MicronLinkAction.resolve(link, current: nomadNet.currentURL) {
    case .page(let url)?: nomadNet.navigate(to: url, fields: fields)
    case .anchor(let name)?: jump(to: name)
    case .lxmf(let hash)?:
      NotificationManager.shared.navigateTo = .messages
      NotificationManager.shared.openConversationHash = hash
    case .rrc(let rrc)?:
      // A hub not yet joined is confirmed first (Channels.py:1960-1990).
      if nomadNet.hasHub(rrc) { nomadNet.openRRC(rrc) } else { pendingRRC = rrc }
    case .unsupported(let message)?: nomadNet.showLinkError(message)
    case .refreshPartials?, nil: break  // MicronView reloads partials itself.
    }
  }

  private func jump(to anchor: String) {
    guard let page = nomadNet.currentPage else { return }
    if let row = MicronLinkAction.anchorRow(anchor, in: page, top: topRow ?? 0) {
      collapsed = MicronFold.revealing(row, in: page, collapsed: collapsed)
      topRow = row
    } else if !anchor.isEmpty {
      nomadNet.showLinkError("Unknown anchor: #\(anchor)")
    }
  }
}

/// Tracks the page's top row.
///
/// A modifier of its own, so scrolling past a row doesn't redraw the page.
struct MicronScrollPosition: ViewModifier {
  @Binding var row: Int?

  func body(content: Content) -> some View {
    content.scrollPosition(id: $row, anchor: .top)
  }
}

/// The URL bar's star for the node being browsed.
///
/// Its own view, so a save that republishes the query re-renders only the star, not the page.
/// The query reads one row through the unique `destinationHash` index: a query over every
/// favorite was a table scan, rerun on the main thread after each background announce save.
struct FavoriteStarButton: View {
  let hash: String
  let inMenu: Bool
  @Environment(\.modelContext) private var context
  @Query private var starred: [NomadNodeEntity]

  init(hash: String, inMenu: Bool = false) {
    self.hash = hash
    self.inMenu = inMenu
    _starred = Query(Self.descriptor(hash: hash))
  }

  static func descriptor(hash: String) -> FetchDescriptor<NomadNodeEntity> {
    FetchDescriptor(predicate: #Predicate { $0.destinationHash == hash && $0.isFavorite == true })
  }

  var body: some View {
    let isFavorite = !starred.isEmpty
    if inMenu {
      Button(
        isFavorite ? "Remove from Favorites" : "Add to Favorites",
        systemImage: isFavorite ? "star.slash" : "star", action: toggle)
    } else {
      star(isFavorite)
    }
  }

  private func star(_ isFavorite: Bool) -> some View {
    Button(action: toggle) {
      Image(systemName: isFavorite ? "star.fill" : "star")
        .foregroundStyle(isFavorite ? Color.rnsWarning : Color.rnsTextMuted)
    }
    .buttonStyle(.plain)
    .frame(minWidth: 44, minHeight: 44)
    .contentShape(Rectangle())
    .accessibilityLabel(
      isFavorite
        ? "Remove this node from favorites"
        : "Add this node to favorites"
    )
    .help(
      isFavorite
        ? "Favorited — click to remove from favorites"
        : "Add this node to favorites")
  }

  private func toggle() {
    if let node = starred.first {
      node.isFavorite = false
    } else {
      // A hash typed by hand may have no NomadNodeEntity yet—the browser
      // never requires an announce, only the announce handler creates rows.
      // destinationHash is @Attribute(.unique), so fetch before inserting:
      // a blind insert of an existing hash would collide with the row the
      // announce handler may already have written from its background
      // context. displayName stays nil (the URL bar has no name to offer);
      // the next announce fills it in, and `label` shows the short hash
      // meanwhile.
      var descriptor = FetchDescriptor<NomadNodeEntity>(
        predicate: #Predicate { $0.destinationHash == hash }
      )
      descriptor.fetchLimit = 1
      if let existing = try? context.fetch(descriptor).first {
        existing.isFavorite = true
      } else {
        context.insert(NomadNodeEntity(destinationHash: hash, isFavorite: true))
      }
    }
    try? context.save()
  }
}

// Standalone view (used by iPad sidebar detail pane).
struct NomadNetBrowserView: View {
  var body: some View {
    NavigationStack {
      NomadNetBrowserContent(isFullScreen: .constant(false))
        .navigationTitle("NomadNet")
        .rnsInlineNavigationTitle()
    }
  }
}
