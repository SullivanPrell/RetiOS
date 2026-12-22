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

struct SettingsView: View {
  @Environment(StackController.self) private var stack
  // @Observable + @Environment, so this view depends only on the property it
  // reads (`logLevel`). Under the old @EnvironmentObject/ObservableObject
  // spelling, every appended log line invalidated this whole screen.
  @Environment(RNSLogStore.self) private var logStore

  private static let availableLogLevels: [Reticulum.LogLevel] = [
    .critical, .error, .warning, .notice, .info, .verbose, .debug,
  ]

  // Cached stats—refreshed on appear and every 5 s rather than computed in body.
  // Reading the path table inline blocks the main thread for O(n) work
  // on every re-render, causing visible hitches when typing in forms.
  @State private var cachedPathCount: Int = 0

  // NOTE: deliberately NOT wrapped in its own `NavigationStack` here.
  //
  // `SettingsView` is presented two different ways (see `RootView`):
  //   - `TabRootView` (compact width): as a `TabView` tab, which provides no
  //     navigation context of its own—the call site wraps it in
  //     `NavigationStack { SettingsView() }`.
  //   - `SidebarRootView` (regular width): as the `detail` of a
  //     `NavigationSplitView`, which *already* manages its own navigation
  //     stack for the detail column.
  //
  // Nesting a second `NavigationStack` inside `NavigationSplitView`'s detail
  // produces a duplicated/stacked back button the moment you push a
  // `NavigationLink` destination (exactly what this view's "Identity",
  // "Interfaces", "RNode", "BLE Mesh", "Logs" links do)—the split view's
  // own back-navigation chrome and the inner stack's back button both render.
  // Owning the wrapper at each call site (mirroring `ToolsView`'s existing
  // pattern) lets each presentation context supply exactly one stack.
  @ViewBuilder
  private var sections: some View {
    nodeSection
    connectivitySection
    messagingSection
    advancedSection
    debugSection
    aboutSection
  }

  var body: some View {
    rnsSettingsContainer { sections }
      .rnsScreenBackground()
      // Flush pinned title (no large-title dead space)—matches the other
      // tabs. Replaces `.navigationTitle`.
      // Settings lists Identity & Addresses itself.
      .rnsPinnedTitle("Settings", identityButton: false)
      .task {
        // Initial load + periodic refresh every 5 s.
        while !Task.isCancelled {
          await refreshCachedStats()
          try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
      }
  }

  private func refreshCachedStats() async {
    // Assign only on change—writing @State unconditionally re-rendered the
    // whole Settings list every 5 s even when the path count was identical.
    let count = await stack.pathTable().count
    if cachedPathCount != count { cachedPathCount = count }
  }

  // MARK: - Sections

  private var nodeSection: some View {
    Section("This Node") {
      LabeledContent("Stack") {
        HStack(spacing: 6) {
          Circle()
            .fill(stack.isRunning ? Color.rnsSuccess : Color.rnsWarning)
            .frame(width: 8, height: 8)
          Text(stack.isRunning ? "Running" : "Idle")
            .foregroundStyle(.secondary)
        }
      }

      #if os(macOS)
      LabeledContent("Mode") {
        Text(
          stack.inBackgroundNode
            ? "Background node" : stack.isClientMode ? "Daemon client" : "Embedded"
        )
        .foregroundStyle(.secondary)
      }
      #endif

      if !stack.nodeDisplayName.isEmpty {
        LabeledContent("Display name") {
          Text(stack.nodeDisplayName)
            .foregroundStyle(.secondary)
        }
      }

      LabeledContent("Identity hash") {
        Text(stack.identity?.hexHash ?? "—")
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .foregroundStyle(.secondary)
      }

      NavigationLink(destination: IdentityView()) {
        Label("Identity & Addresses", systemImage: "person.crop.circle")
      }
    }
  }

  /// How this device reaches the network.
  private var connectivitySection: some View {
    Section("Connectivity") {
      // iPhone only: iPad and macOS reach Interfaces through the sidebar.
      #if os(iOS)
      NavigationLink(destination: InterfacesView()) {
        Label("Interfaces", systemImage: "antenna.radiowaves.left.and.right")
      }
      #endif

      NavigationLink(destination: BackgroundNodeView()) {
        LabeledContent {
          Text(stack.backgroundNodeEnabled ? "On" : "Off")
            .foregroundStyle(.secondary)
        } label: {
          Label("Background Node", systemImage: "moon.circle")
        }
      }

      #if os(iOS)
      NavigationLink(destination: ShellView()) {
        Label("Remote Shell", systemImage: "terminal")
      }
      #endif

      LabeledContent("Known paths") {
        Text(stack.isRunning ? "\(cachedPathCount)" : "—")
          .foregroundStyle(.secondary)
      }
    }
  }

  private var messagingSection: some View {
    Section("Messaging") {
      NavigationLink(destination: PropagationNodeView()) {
        LabeledContent("Propagation node") {
          if let hex = stack.propagationNodeHash {
            Text(String(hex.prefix(8)) + "…")
              .font(.caption.monospaced())
              .foregroundStyle(.primary)
          } else {
            Text("None")
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }

  private var advancedSection: some View {
    Section("Advanced") {
      NavigationLink(destination: StampSettingsView()) {
        Label("Stamps & Gravity", systemImage: "seal")
      }

      // Lives here (rather than its own tab bar item) so the iPhone
      // tab bar stays at 5 tabs—see `TabRootView`'s comment for why
      // a sixth tab silently breaks navigation chrome via iOS's
      // automatic "More" tab folding.
      NavigationLink(destination: ToolsView()) {
        Label("RNS Tools", systemImage: "wrench.and.screwdriver.fill")
      }
    }
  }

  private var debugSection: some View {
    Section("Debug") {
      Picker(
        "Log Level",
        selection: Binding(
          get: { logStore.logLevel },
          set: { logStore.setLogLevel($0) }
        )
      ) {
        ForEach(Self.availableLogLevels, id: \.rawValue) { level in
          Text(level.displayName).tag(level)
        }
      }

      NavigationLink(destination: LogsView()) {
        Label("RNS Logs", systemImage: "list.bullet.rectangle")
      }
    }
  }

  private var aboutSection: some View {
    Section("About") {
      // The app's own version first—otherwise "About" showed only the
      // ReticulumSwift library's self-reported constant, which made the
      // app look like it was at that version (and never surfaced RetiOS's
      // real version/build at all).
      LabeledContent("RetiOS") {
        Text(Self.appVersion)
          .foregroundStyle(.secondary)
      }
      LabeledContent("ReticulumSwift") {
        Text(Reticulum.version)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// "0.3.0 (6)"—from the bundle's short version + build number.
  private static var appVersion: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "—"
    let build = info?["CFBundleVersion"] as? String ?? "—"
    return "\(short) (\(build))"
  }
}
