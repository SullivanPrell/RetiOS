//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import ReticulumSwift
import SwiftUI

// MARK: - ToolsView
//
// Top-level "RNS Tools" menu item—two sub-pages via a segmented control:
//   Paths—the live transport path table; a row opens that path's detail
//   Lookup—rnpath: request a path and watch it resolve

struct ToolsView: View {
  @Environment(StackController.self) private var stack
  @State private var selection: Tab = .launchSelection

  enum Tab: String, CaseIterable {
    case paths = "Paths"
    case lookup = "Lookup"
    #if os(iOS)
    // The Mac has no Shell tab.
    case shell = "Shell"
    #endif

    /// Which segment this screen starts on.
    ///
    /// Normally Paths. A DEBUG build additionally honours
    /// `-startSection <raw>`, mirroring `AppTab.launchSelection`'s
    /// `-startTab`. Without it `scripts/mac-screens.sh` could only ever
    /// photograph the Paths segment, so the Lookup pane was unreachable by
    /// any harness in the repo. Case-insensitive because the raw values are
    /// display strings ("Lookup") while every other launch argument in the app
    /// is lowercase. Never compiled into Release.
    static var launchSelection: Tab {
      #if DEBUG
      if let raw = UserDefaults.standard.string(forKey: "startSection"),
        let tab = Tab.allCases.first(where: {
          $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame
        })
      {
        return tab
      }
      #endif
      return .paths
    }
  }

  var body: some View {
    Group {
      switch selection {
      case .paths: PathTableView()
      case .lookup: NetworkToolsView()
      #if os(iOS)
      case .shell: ShellView()
      #endif
      }
    }
    .environment(stack)
    .rnsSectionPicker(
      Tab.allCases.map { ($0.rawValue, $0) },
      selection: $selection
    )
    .rnsCanvasBackground()
    .navigationTitle("Tools")
  }
}

// MARK: - Path table

private struct PathTableView: View {
  @Environment(StackController.self) private var stack
  @State private var paths: [(hash: String, hops: UInt8, interface: String)] = []
  private let refreshInterval: TimeInterval = 3

  var body: some View {
    Group {
      if paths.isEmpty {
        emptyState
      } else {
        List(paths, id: \.hash) { path in
          NavigationLink(destination: PathDetailView(hashHex: path.hash)) {
            PathRow(hash: path.hash, hops: path.hops, interfaceName: path.interface)
          }
        }
        .rnsContentListStyle()
        .rnsScreenBackground()
        // safeAreaInset (not overlay) so the last row isn't hidden
        // behind the translucent count bar.
        .safeAreaInset(edge: .bottom) {
          Text("\(paths.count) path\(paths.count == 1 ? "" : "s")")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial)
        }
      }
    }
    .task {
      while !Task.isCancelled {
        await refresh()
        try? await Task.sleep(for: .seconds(refreshInterval))
      }
    }
  }

  private func refresh() async {
    paths = await stack.pathTable().map { entry in
      let hashHex = entry.destinationHash.map { String(format: "%02x", $0) }.joined()
      return (hash: hashHex, hops: entry.hops, interface: entry.interfaceName)
    }
    .sorted { $0.hops < $1.hops }
  }

  private var emptyState: some View {
    RNSEmptyState(
      title: "No paths yet",
      systemImage: "map",
      description:
        "Reticulum path entries appear here as announces and traffic arrive across the mesh."
    )
  }
}

private struct PathRow: View {
  let hash: String
  let hops: UInt8
  let interfaceName: String

  var body: some View {
    RNSAdaptiveRow(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(hash.truncatedHash)
          .font(.caption.monospaced())
          .foregroundStyle(.primary)
        Text(interfaceName)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Spacer()
      HStack(spacing: 4) {
        Image(systemName: "arrow.forward.circle.fill")
          .font(.caption2)
          .foregroundStyle(Color.rnsAccent)
          .accessibilityHidden(true)
        Text("\(hops) hop\(hops == 1 ? "" : "s")")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
    // The hash is shown truncated; let people copy the full value (for example, to
    // paste into the Lookup field). Copying the full hash, not the ellipsis form.
    .contextMenu {
      Button {
        rnsCopyToPasteboard(hash)
      } label: {
        Label("Copy Hash", systemImage: "doc.on.doc")
      }
    }
  }
}

// MARK: - Network tools

private struct NetworkToolsView: View {
  @Environment(StackController.self) private var stack
  @State private var lookupTarget = ""
  @State private var events: [PathLookup.Event] = []
  @State private var lookup: Task<Void, Never>?
  @State private var lookupStarted = Date()
  @State private var lookupTimeout: TimeInterval = 0
  @State private var requestInterfaces: [String] = []
  @State private var foundEntry: RNPathTableEntry?
  @State private var foundHex = ""
  @State private var nodeInfo: NodeInfo?

  /// `Equatable` so `refreshNodeInfo` can assign only on change.
  ///
  /// Writing
  /// `@State` unconditionally re-rendered the whole pane every 3 s even when
  /// the counts were identical—the same defect
  /// `SettingsView.refreshCachedStats` already carries a comment about. It
  /// matters more here than there: a 3-second full-pane invalidation next to a
  /// focused macOS text field is a focus and selection hazard.
  private struct NodeInfo: Equatable {
    let paths: Int
    let identities: Int
    let interfaces: Int
  }

  private let infoRefreshInterval: TimeInterval = 3

  var body: some View {
    // `rnsSettingsContainer`, not a bare `Form`. An unstyled Form on macOS
    // resolves to the *columns* layout—"a non-scrolling form style with a
    // trailing aligned column of labels next to a leading aligned column of
    // values". Both halves of that were visible here:
    //   • the label column tore the hash field's title out of the field and
    //     right-aligned it (wearing the field's monospaced font, since
    //     `.font` is an environment value), and pushed the Section header
    //     and footer into the value column as loose prose;
    //   • non-scrolling means the lookup steps and the Node Info rows simply
    //     fall out of reach in a short window, with no scrollbar.
    // `rnsSettingsContainer` gives macOS `Form` + `.formStyle(.grouped)`—scrolling,
    // grouped rows with leading labels and trailing controls—and
    // keeps iOS on `List` + `.insetGrouped`. Nothing here uses
    // `swipeActions`, the one thing that would rule out the macOS branch.
    //
    // This is a *pushed pane*, not a sheet, so it needs no macOS frame. The
    // Form-based sheets elsewhere in the app must NOT take this change
    // without one: non-scrolling columns style is what gives a macOS sheet
    // its intrinsic height, and `InterfaceDirectoryView` already records
    // what happens when that is lost ("pop-up opens collapsed with no
    // options").
    rnsSettingsContainer {
      lookupSection
      if let foundEntry {
        PathHeaderSection(hashHex: foundHex)
        PathEntrySections(entry: foundEntry)
      }
      infoSection
    }
    .rnsScreenBackground()
    // Node Info counts were read once at render and never updated. Poll on
    // the same cadence as the Paths/Announces tabs so the figures stay live.
    .task {
      while !Task.isCancelled {
        await refreshNodeInfo()
        try? await Task.sleep(for: .seconds(infoRefreshInterval))
      }
    }
  }

  private func refreshNodeInfo() async {
    guard let transport = stack.transport else {
      if nodeInfo != nil { nodeInfo = nil }
      return
    }
    let next = NodeInfo(
      paths: await stack.pathTable().count,
      identities: transport.knownIdentities.count,
      interfaces: transport.interfaces.count
    )
    if nodeInfo != next { nodeInfo = next }
  }

  private var hexCount: Int { lookupTarget.filter(\.isHexDigit).count }
  private var canLookUp: Bool { hexCount == 32 && stack.isRunning && lookup == nil }

  private var lookupSection: some View {
    Section {
      // `RNSHashField`, not `TextField(_:text:).rnsHashFieldStyle()`: the
      // first argument of that initializer is a *label*, and a Form on
      // macOS always places the label outside the field, using only a
      // `prompt` as in-field placeholder text. The container swap above
      // fixes the grouping; on its own it would still have left the hint
      // stranded in a column of its own.
      RNSHashField(
        "Destination",
        prompt: "32 hex characters",
        compactPrompt: "Destination hash (32 hex chars)",
        text: $lookupTarget
      )
      .onChange(of: lookupTarget) { _, new in
        // Assign only when the filter actually changed something—writing
        // the binding on every keystroke schedules a
        // redundant update pass.
        let filtered = String(new.filter(\.isHexDigit).prefix(32))
        if filtered != new { lookupTarget = filtered }
        if lookup == nil, !events.isEmpty {
          events = []
          foundEntry = nil
        }
      }
      // Gives the Done key on iOS something to do, and matches the
      // Return behaviour of the default-action button below.
      // Previously `.submitLabel(.done)` from `rnsHashFieldStyle()`
      // labelled a key that was inert.
      .onSubmit { if canLookUp { lookUp() } }

      // Live progress toward 32. The placeholder disappears the moment
      // typing starts (HIG ▸ Text fields), so this is what tells people
      // how far they have to go while pasting or correcting.
      if !lookupTarget.isEmpty && hexCount != 32 {
        Text("\(hexCount)/32 hex characters")
          .font(.caption)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }

      Button {
        lookUp()
      } label: {
        Text("Look Up")
          // The frame belongs on the *label*, inside the style. Outside
          // `.buttonStyle` it does not stretch the bezel—the style body
          // is `label.padding().background(…)`, and `.background` sizes to
          // its content, so a wider proposal just centers a content-sized
          // capsule in a box of inert space. Clicking the row anywhere but
          // the capsule would do nothing.
          .frame(maxWidth: .infinity, minHeight: 44)
      }
      // HIG ▸ Buttons: "use a button that has a prominent visual style for
      // the most likely action in a view", and a primary button that
      // responds to Return "makes it easy for people to quickly confirm
      // their choice". Look Up is the only action on this pane.
      //
      // This also changes iOS, where an unstyled Button fills the row and
      // a bordered-prominent one would otherwise collapse to a
      // content-sized capsule—hence the frame on the label above, which
      // keeps the ≥44 pt target the full-width row had.
      .buttonStyle(.borderedProminent)
      .tint(.rnsAccentFill)
      .keyboardShortcut(.defaultAction)
      .disabled(!canLookUp)

      ForEach(Array(events.enumerated()), id: \.offset) { _, event in
        stepRow(event)
      }
    } header: {
      Text("Path Lookup")
    } footer: {
      Text(
        "Asks the network for a route, as rnpath does. Reticulum reports only the hop count, "
          + "next hop and interface, never the relays in between.")
    }
  }

  private var infoSection: some View {
    Section("Node Info") {
      if let info = nodeInfo {
        // The wide label/value gap under grouped style is the *correct*
        // native appearance—leading-aligned labels with trailing
        // controls is exactly how System Settings renders a row. No
        // `.fixedSize` or width frame is warranted.
        LabeledContent("Paths known") { Text("\(info.paths)").foregroundStyle(.secondary) }
        LabeledContent("Identities known") {
          Text("\(info.identities)").foregroundStyle(.secondary)
        }
        LabeledContent("Interfaces") { Text("\(info.interfaces)").foregroundStyle(.secondary) }
      } else {
        // Not an error—an unavailable-because-not-running state.
        Label("Stack not running", systemImage: "bolt.horizontal.circle")
          .foregroundStyle(.secondary)
      }
    }
    // Applied per-section rather than per-row: `monospacedDigit` is an
    // environment font trait, so it flows to the rows without needing three
    // call sites.
    .monospacedDigit()
  }

  @ViewBuilder
  private func stepRow(_ event: PathLookup.Event) -> some View {
    switch event {
    case .alreadyKnown:
      Label("Path already known", systemImage: "checkmark.circle")
    case .requested:
      VStack(alignment: .leading, spacing: 6) {
        Label(
          requestInterfaces.isEmpty
            ? "Path request sent"
            : "Path request sent on \(requestInterfaces.formatted())",
          systemImage: "paperplane")
        if lookup != nil {
          ProgressView(
            timerInterval: lookupStarted...lookupStarted.addingTimeInterval(lookupTimeout),
            countsDown: false
          ) {
            Text("Waiting for an answer…").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    case .found(let hops):
      Label(
        hops.map { "Path found, \($0) hop\($0 == 1 ? "" : "s") away" } ?? "Path found",
        systemImage: "checkmark.circle.fill"
      )
      .foregroundStyle(Color.rnsSuccess)
    case .timedOut:
      Label(
        "No answer after \(Int(lookupTimeout)) s. The destination may be offline.",
        systemImage: "xmark.octagon.fill"
      )
      .foregroundStyle(Color.rnsError)
    }
  }

  private func lookUp() {
    let hex = String(lookupTarget.filter(\.isHexDigit).prefix(32))
    guard let hash = Data(hexString: hex), let transport = stack.transport else { return }
    lookup?.cancel()
    events = []
    foundEntry = nil
    foundHex = hex
    requestInterfaces = transport.interfaces.filter(\.isOnline).map(\.name)
    lookupTimeout = PathLookup.timeout(for: stack)
    lookupStarted = Date()
    lookup = Task {
      await PathLookup.run(
        hash, resolver: TransportPathResolver(transport: transport), timeout: lookupTimeout
      ) { event in
        if !Task.isCancelled { events.append(event) }
      }
      guard !Task.isCancelled else { return }
      if case .found = events.last {
        foundEntry = await stack.pathTable().first { $0.destinationHash == hash }
      }
      lookup = nil
    }
  }
}
