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

  // Cached stats: refreshed on appear and every 5 s rather than computed in
  // body. Reading the path table inline blocks the main thread for O(n) work on
  // every re-render, causing visible hitches when typing in forms.
  @State private var cachedPathCount: Int = 0

  #if os(macOS)
  @Environment(\.openWindow) private var openWindow
  /// Stored, because HIG ▸ Settings asks the window to reopen on the pane it last showed.
  @AppStorage("settingsPane") private var pane = "general"
  @State private var isChoosingDaemonFolder = false
  @State private var daemonFolderHasNoKey = false
  #endif

  // Not wrapped in its own `NavigationStack`. `TabRootView` wraps it at the call site, and
  // `NavigationSplitView` already manages the detail column's stack for `SidebarRootView`. A second
  // stack there shows two back buttons.
  #if os(macOS)
  /// Toolbar panes with nothing pushed, as HIG ▸ Settings asks of a Mac.
  ///
  /// The iOS list in a `NavigationStack` put its back button alone in the middle of the window.
  /// Identity, Interfaces and Tools are in the main window's sidebar, and the logs have their own
  /// window.
  var body: some View {
    TabView(selection: $pane) {
      Tab("General", systemImage: "gearshape", value: "general") {
        rnsSettingsContainer {
          nodeSection
          daemonSection
          debugSection
          aboutSection
        }
        .task { await pollStats() }
      }
      Tab("Propagation Node", systemImage: "tray.and.arrow.down", value: "propagation") {
        PropagationNodeView()
      }
      Tab("Background Node", systemImage: "moon.circle", value: "background") {
        BackgroundNodeView()
      }
      Tab("Stamps & Gravity", systemImage: "seal", value: "stamps") {
        StampSettingsView()
      }
    }
    .frame(width: 580, height: 540)
  }
  #else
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
      // Flush pinned title (no large-title dead space). Matches the other tabs.
      // Replaces `.navigationTitle`.
      // Settings lists Identity & Addresses itself.
      .rnsPinnedTitle("Settings", identityButton: false)
      .task { await pollStats() }
  }
  #endif

  /// Loads the stats, then refreshes them every 5 s.
  private func pollStats() async {
    while !Task.isCancelled {
      await refreshCachedStats()
      try? await Task.sleep(nanoseconds: 5_000_000_000)
    }
  }

  private func refreshCachedStats() async {
    // Assign only on change: writing @State unconditionally re-rendered the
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

      #if os(macOS)
      knownPathsRow
      #else
      NavigationLink(destination: IdentityView()) {
        Label("Identity & Addresses", systemImage: "person.crop.circle")
      }
      #endif
    }
  }

  private var knownPathsRow: some View {
    LabeledContent("Known paths") {
      Text(stack.isRunning ? "\(cachedPathCount)" : "—")
        .foregroundStyle(.secondary)
    }
  }

  #if os(iOS)
  /// How this device reaches the network.
  private var connectivitySection: some View {
    Section("Connectivity") {
      NavigationLink(destination: InterfacesView()) {
        Label("Interfaces", systemImage: "antenna.radiowaves.left.and.right")
      }

      NavigationLink(destination: BackgroundNodeView()) {
        LabeledContent {
          Text(stack.backgroundNodeEnabled ? "On" : "Off")
            .foregroundStyle(.secondary)
        } label: {
          Label("Background Node", systemImage: "moon.circle")
        }
      }

      NavigationLink(destination: ShellView()) {
        Label("Remote Shell", systemImage: "terminal")
      }

      knownPathsRow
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

      // Lives here (rather than its own tab bar item) so the iPhone tab bar
      // stays at 5 tabs; see `TabRootView`'s comment for why a sixth tab
      // silently breaks navigation chrome via iOS's automatic "More" tab
      // folding.
      NavigationLink(destination: ToolsView()) {
        Label("RNS Tools", systemImage: "wrench.and.screwdriver.fill")
      }
    }
  }
  #endif

  #if os(macOS)
  /// The key of the local `rnsd`, whose own files the sandbox hides.
  private var daemonSection: some View {
    let key = stack.networkSettings.rpcKey ?? ""
    return Section {
      SecureField(
        "RPC key",
        text: Binding(get: { key }, set: { stack.networkSettings.rpcKey = $0 }),
        prompt: Text("none"))
      if !key.isEmpty, stack.networkSettings.rpcKeyData == nil {
        Label("Enter an even number of hex digits.", systemImage: "exclamationmark.triangle")
          .foregroundStyle(Color.rnsError)
      }
      Button("Choose rnsd Folder…") { isChoosingDaemonFolder = true }
        .fileImporter(isPresented: $isChoosingDaemonFolder, allowedContentTypes: [.folder]) {
          readDaemonKey(from: $0)
        }
        .fileDialogDefaultDirectory(Self.daemonFolder)
        .fileDialogBrowserOptions(.includeHiddenFiles)
      if daemonFolderHasNoKey {
        Label(
          "That folder has no rnsd key. Choose the folder with rnsd's config file.",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(Color.rnsError)
      }
    } header: {
      Text("Local Daemon")
    } footer: {
      Text(
        "RetiOS needs this key to read paths and signal levels from the rnsd on this Mac. Choose "
          + "rnsd's folder, usually .reticulum in your home folder, to fill it in. A change takes "
          + "effect the next time RetiOS opens.")
    }
  }

  /// The default folder of `rnsd`, from the user record: the sandbox's home APIs give the container.
  private static let daemonFolder = getpwuid(getuid()).map {
    URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)).appendingPathComponent(".reticulum")
  }

  /// Copies the key, so the app keeps no access to the daemon's private identity.
  private func readDaemonKey(from result: Result<URL, any Error>) {
    guard case .success(let folder) = result else { return }
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    let key = try? SharedInstance.rpcKey(configDirectory: folder)
    if let key { stack.networkSettings.rpcKey = key.hexString }
    daemonFolderHasNoKey = key == nil
  }
  #endif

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

      #if os(macOS)
      LabeledContent("RNS Logs") {
        Button("Show Logs") { openWindow(id: RetiOSApp.logsWindowID) }
      }
      #else
      NavigationLink(destination: LogsView()) {
        Label("RNS Logs", systemImage: "list.bullet.rectangle")
      }
      #endif
    }
  }

  private var aboutSection: some View {
    Section("About") {
      // The app's own version comes first, so nobody mistakes the ReticulumSwift version for it.
      LabeledContent("RetiOS") {
        Text(Self.appVersion)
          .foregroundStyle(.secondary)
      }
      LabeledContent("ReticulumSwift") {
        Text(Reticulum.version)
          .foregroundStyle(.secondary)
      }
      #if os(macOS)
      LabeledContent("Licenses") {
        Button("Show Licenses") { openWindow(id: RetiOSApp.licensesWindowID) }
      }
      #else
      NavigationLink(destination: LicensesView()) {
        Label("Licenses", systemImage: "doc.text")
      }
      #endif
    }
  }

  /// "0.3.0 (6)": from the bundle's short version + build number.
  private static var appVersion: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "—"
    let build = info?["CFBundleVersion"] as? String ?? "—"
    return "\(short) (\(build))"
  }
}
