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

// MARK: - RootView
//
// iPhone / compact width : TabView (5 tabs: Messages, Calls, NomadNet, RRC, Settings);
//                          Identity opens from each tab's pinned title (IdentityButton)
// iPad / regular width   : NavigationSplitView listing every section, Identity included
//
// Both layouts observe NotificationManager.navigateTo and switch to the correct
// section when the user taps a notification banner or action button.

struct RootView: View {
  @Environment(StackController.self) private var stack
  @Environment(NotificationManager.self) private var notifs
  @Environment(\.horizontalSizeClass) private var sizeClass
  @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
  @State private var showOnboarding = false
  // One selection for both layouts, so a size-class change keeps the section.
  @State private var selectedTab: AppTab = AppTab.launchSelection

  var body: some View {
    layout
      // Menu-bar "Reticulum ▸ Announce Now / Sync" intents. Handled here
      // because RootView is always present and carries the stack.
      .onChange(of: notifs.requestAnnounce) { _, _ in stack.announceLXMFNow() }
      .onChange(of: notifs.requestSync) { _, _ in stack.syncFromPropagationNode() }
      .onChange(of: notifs.navigateTo) { _, tab in
        guard let tab else { return }
        selectedTab = tab
        notifs.navigateTo = nil
      }
      #if os(macOS)
    .frame(minWidth: 820, minHeight: 520)
    .modifier(LaunchWindow())
      #endif
      .onAppear { showOnboarding = !hasCompletedOnboarding }
      // Asked once the user knows the app, not over the welcome screen.
      .task(id: hasCompletedOnboarding) {
        if hasCompletedOnboarding { await notifs.requestPermission() }
      }
      .modifier(
        OnboardingPresenter(isPresented: $showOnboarding) {
          hasCompletedOnboarding = true
          showOnboarding = false
        })
  }

  @ViewBuilder
  private var layout: some View {
    // macOS has no `UserInterfaceSizeClass` concept at all—AppKit-hosted
    // SwiftUI always reports `horizontalSizeClass == nil` there (it's an
    // iOS/iPadOS/Mac-Catalyst/tvOS trait). `nil == .regular` is `false`,
    // so without this branch every Mac window fell through to
    // `TabRootView`—the *phone* layout: a `TabView` with each tab
    // independently wrapping itself in `NavigationStack` and applying
    // `.rnsInlineNavigationTitle()`, which is a
    // no-op on macOS (there's no navigation bar or nav-bar title-display
    // mode in a window toolbar). That's what "Mac styles are wildly
    // inconsistent" was: a touch-first tab-bar UI rendered through
    // AppKit's window chrome, with none of the iOS-only styling that
    // made it cohere—instead of `SidebarRootView`, the
    // `NavigationSplitView` layout literally labelled "iPad / Mac
    // sidebar" below, which that label makes clear was always the
    // intended Mac experience.
    //
    // macOS windows are always effectively "regular" width—there's no
    // compact/phone-sized macOS window—so route unconditionally there.
    #if os(macOS)
    SidebarRootView(selection: $selectedTab)
    #else
    if sizeClass == .regular {
      SidebarRootView(selection: $selectedTab)
    } else {
      TabRootView(selection: $selectedTab)
    }
    #endif
  }
}

#if os(macOS)
/// Opens the window or conversation a DEBUG launch asks for, so `scripts/mac-screens.sh` can
/// photograph it: `-openWindow settings`, `-openWindow logs`, `-openConversation <hash>` or
/// `-openRoom <room>`, a room on the demo hub.
private struct LaunchWindow: ViewModifier {
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  func body(content: Content) -> some View {
    #if DEBUG
    content.onAppear {
      let defaults = UserDefaults.standard
      switch defaults.string(forKey: "openWindow") {
      case "settings": openSettings()
      case let id?: openWindow(id: id)
      case nil: break
      }
      if let hash = defaults.string(forKey: "openConversation") {
        NotificationManager.shared.openConversationHash = hash
      }
      if let room = defaults.string(forKey: "openRoom") {
        NotificationManager.shared.openChannel = ChannelPage(
          channelHash: DemoData.hubHash, destName: RRC.defaultDestName, room: room)
      }
    }
    #else
    content
    #endif
  }
}
#endif

// MARK: - Phone / compact tab bar

#if os(iOS)
private struct TabRootView: View {
  @Binding var selection: AppTab

  var body: some View {
    // `.tools`, `.interfaces` and `.identity` have no phone tabs. Show them as
    // Settings, which carries NavigationLinks to all three.
    TabView(
      selection: Binding(
        get: { [.tools, .interfaces, .identity].contains(selection) ? .settings : selection },
        set: { selection = $0 })
    ) {
      Group {
        ConversationsView()
          .tag(AppTab.messages)
          .tabItem { Label("Messages", systemImage: "message.fill") }

        CallsView()
          .tag(AppTab.calls)
          .tabItem { Label("Calls", systemImage: "phone.fill") }

        NomadNetContainerView()
          .tag(AppTab.nomadNet)
          .tabItem { Label("NomadNet", systemImage: "globe.americas.fill") }

        ChannelsView()
          .tag(AppTab.rrc)
          .tabItem { Label("RRC", systemImage: "bubble.left.and.bubble.right.fill") }

        // NOTE: deliberately no more than 5 tabs here—this is all five. Identity,
        // the obvious sixth, is the `IdentityButton` in each tab's pinned title.
        //
        // `UITabBarController`—which backs SwiftUI's `TabView` on
        // iPhone / compact width—only displays 5 tabs directly; a sixth
        // gets silently folded into an automatic "More" tab managed by
        // `UIMoreNavigationController`. That controller fights with each
        // tab's own `NavigationStack` for ownership of the navigation
        // chrome, producing a duplicated/stacked back button AND
        // intermittent toolbar corruption (observed firsthand as
        // `[Assert] UIScrollView does not support multiple observers...
        // removing old observer <UIMoreNavigationController>` in the
        // console—which is what made the "download logs" share button
        // vanish on tap).
        //
        // "Tools" is reachable instead via a NavigationLink from
        // `SettingsView` (see its `interfacesSection`/`networkSection`),
        // keeping the tab bar at the safe 5-tab limit. `AppTab.tools`
        // still exists for the iPad/Mac sidebar (`SidebarRootView`),
        // which has no such limit.

        // `SettingsView` no longer wraps itself in a `NavigationStack`
        // (see its body comment)—`TabView` provides no navigation
        // context of its own, so this is the one place that must supply
        // it. `SidebarRootView.detailView` deliberately does NOT, since
        // `NavigationSplitView` already manages the detail column's stack.
        NavigationStack { SettingsView() }
          .tag(AppTab.settings)
          .tabItem { Label("Settings", systemImage: "gear") }
      }
      .modifier(TabBarHiding())
    }
    .suppressTabBarMinimize()
  }
}

/// Hides the tab bar behind an open conversation or room, and behind the keyboard, which is
/// translucent on iOS 26.
///
/// One modifier for both: a `.toolbar` here overrides one set inside the tab. Each tab has its
/// own, so a room left open in one tab doesn't hide the bar in another.
private struct TabBarHiding: ViewModifier {
  @State private var chatOpen = false
  @State private var keyboardUp = false

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(HidesTabBarKey.self) { [$chatOpen] in $chatOpen.wrappedValue = $0 }
      .onReceive(
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
      ) { _ in keyboardUp = true }
      .onReceive(
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
      ) { _ in keyboardUp = false }
      .toolbar(chatOpen || keyboardUp ? .hidden : .automatic, for: .tabBar)
  }
}

extension View {
  @ViewBuilder
  fileprivate func suppressTabBarMinimize() -> some View {
    if #available(iOS 26.0, *) {
      self.tabBarMinimizeBehavior(.never)
    } else {
      self
    }
  }
}
#endif

// MARK: - iPad / Mac sidebar
//
// Every section, including the ones the phone reaches through Settings or the
// pinned-title Identity button.

private struct SidebarRootView: View {
  @Environment(StackController.self) private var stack
  @Binding var selection: AppTab
  @State private var columns: NavigationSplitViewVisibility = .all

  // On macOS, Settings lives in its own ⌘, Preferences window (see RetiOSApp),
  // so it's dropped from the sidebar. iPad keeps it (no Settings scene there).
  private var sidebarTabs: [AppTab] {
    #if os(macOS)
    AppTab.allCases.filter { $0 != .settings }
    #else
    AppTab.allCases
    #endif
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns) {
      List(
        sidebarTabs, id: \.self,
        selection: Binding(get: { selection }, set: { if let tab = $0 { selection = tab } })
      ) { tab in
        Label(tab.displayName, systemImage: tab.icon)
          .tag(tab)
      }
      .listStyle(.sidebar)
      .navigationTitle("RetiOS")
      // iOS only—see `sidebarToolbar`.
      #if os(iOS)
      .toolbar { sidebarToolbar }
      #endif
      .rnsBottomBar { stackStatusBar }
    } detail: {
      detailView(for: selection)
    }
  }

  // MARK: Stack status bar (sidebar footer)

  /// One-line status footer pinned to the bottom of the sidebar.
  ///
  /// Laid out with `ViewThatFits` rather than truncation. The Mac sidebar is
  /// far narrower (~200 pt) than any iPhone this was originally sized for, so
  /// the hash is treated as optional—shown whole when it fits, dropped when it
  /// doesn't, and always available via the tooltip. Announce controls live on
  /// the Identity screen.
  ///
  /// No material of its own: the sidebar is already glass, and a second, square sheet of it cut off
  /// the sidebar's rounded bottom corners.
  private var stackStatusBar: some View {
    ViewThatFits(in: .horizontal) {
      statusRow(includeHash: true)
      statusRow(includeHash: false)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .help(stack.identity.map { "Identity \($0.hexHash)" } ?? "Reticulum stack")
  }

  private func statusRow(includeHash: Bool) -> some View {
    HStack(spacing: 6) {
      Circle()
        .fill(stack.isRunning ? Color.rnsSuccess : Color.rnsWarning)
        // A bare Circle in an HStack is happily squeezed to a
        // sliver when the row is tight; pin it.
        .frame(width: 7, height: 7)
        .fixedSize()
      Text(stack.isRunning ? "Stack running" : "Starting…")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
      Spacer(minLength: 4)
      if includeHash, let id = stack.identity {
        Text(id.hexHash.truncatedHash)
          .font(.caption2.monospaced())
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .fixedSize()  // whole or not at all—never a lone "…"
      }
    }
  }

  // MARK: Toolbar

  /// iOS only. A `NavigationSplitView` on macOS merges the sidebar's toolbar
  /// into the single window toolbar, where this competed for the same
  /// primary-action slot as the detail screen's own actions—so the logo was
  /// what the "»" overflow was hiding. Mac apps don't badge their window
  /// toolbar with the app icon anyway; the Dock and the menu bar already say
  /// which app this is.
  #if os(iOS)
  @ToolbarContentBuilder
  private var sidebarToolbar: some ToolbarContent {
    ToolbarItem(placement: .rnsTrailing) {
      RNSLogoView(size: 28)
    }
  }
  #endif

  // MARK: Detail view—mirrors the tab bar exactly

  @ViewBuilder
  private func detailView(for tab: AppTab) -> some View {
    switch tab {
    case .messages: ConversationsView()
    case .calls: CallsView()
    case .nomadNet: NomadNetContainerView()
    case .rrc: ChannelsView()
    case .identity: NavigationStack { IdentityView() }
    case .interfaces: NavigationStack { InterfacesView() }
    case .tools: NavigationStack { ToolsView() }
    case .settings: SettingsView()
    }
  }
}

// MARK: - AppTab display helpers

extension AppTab {
  fileprivate var displayName: String {
    switch self {
    case .messages: return "Messages"
    case .calls: return "Calls"
    case .nomadNet: return "NomadNet"
    case .rrc: return "RRC"
    case .identity: return "Identity"
    case .interfaces: return "Interfaces"
    case .tools: return "Tools"
    case .settings: return "Settings"
    }
  }

  fileprivate var icon: String {
    switch self {
    case .messages: return "message.fill"
    case .calls: return "phone.fill"
    case .nomadNet: return "globe.americas.fill"
    case .rrc: return "bubble.left.and.bubble.right.fill"
    case .identity: return "person.crop.circle"
    case .interfaces: return "antenna.radiowaves.left.and.right"
    case .tools: return "wrench.and.screwdriver.fill"
    case .settings: return "gear"
    }
  }
}

// MARK: - First-run onboarding
//
// Presented once (gated on the `hasCompletedOnboarding` AppStorage flag) over
// the whole app. Full-screen on iOS, a sized sheet on macOS. Composes existing
// building blocks—`stack.setNodeDisplayName`, the shared `rnsQRImage`, and
// `InterfaceDirectory` quick-add—into a 3-step welcome.

private struct OnboardingPresenter: ViewModifier {
  @Environment(StackController.self) private var stack
  @Binding var isPresented: Bool
  let onFinish: () -> Void

  func body(content: Content) -> some View {
    #if os(iOS)
    content.fullScreenCover(isPresented: $isPresented) {
      OnboardingView(onFinish: onFinish).environment(stack)
    }
    #else
    content.sheet(isPresented: $isPresented) {
      OnboardingView(onFinish: onFinish)
        .environment(stack)
        .frame(minWidth: 540, minHeight: 620)
    }
    #endif
  }
}

private struct OnboardingView: View {
  @Environment(StackController.self) private var stack
  let onFinish: () -> Void

  @State private var step = 0
  @State private var draftName = ""
  /// Rendered once, off the main thread.
  ///
  /// Calling `rnsQRImage` inline in `body`
  /// re-rendered the whole QR (including a fresh CIContext) on *every* body
  /// evaluation—on the very first screen a new user ever sees.
  @State private var qrImage: Image?

  private let lastStep = 2

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Spacer()
        Button("Skip") { finish() }
          .padding()
      }

      Group {
        switch step {
        case 0: welcomeStep
        case 1: addressStep
        default: OnboardingConnectStep()
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(.horizontal)

      // Progress dots
      HStack(spacing: 8) {
        ForEach(0...lastStep, id: \.self) { i in
          Circle()
            .fill(i == step ? Color.rnsAccent : Color.rnsBorder)
            .frame(width: 8, height: 8)
        }
      }
      .padding(.vertical, 12)
      .accessibilityHidden(true)

      HStack {
        if step > 0 {
          Button("Back") { withAnimation { step -= 1 } }
            .buttonStyle(.bordered)
        }
        Spacer()
        Button(step == lastStep ? "Get Started" : "Next") {
          if step == lastStep { finish() } else { withAnimation { step += 1 } }
        }
        .buttonStyle(.borderedProminent)
        .tint(.rnsAccentFill)
        .keyboardShortcut(.defaultAction)
      }
      .padding()
    }
    .rnsCanvasBackground()
    .interactiveDismissDisabled()
    .onAppear { draftName = stack.nodeDisplayName }
  }

  private func finish() {
    let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { stack.setNodeDisplayName(trimmed) }
    onFinish()
  }

  private var welcomeStep: some View {
    VStack(spacing: 18) {
      Spacer()
      RNSLogoView(size: 88)
      Text("Welcome to RetiOS")
        .font(.largeTitle.bold())
        .multilineTextAlignment(.center)
      Text(
        "A complete client for the Reticulum mesh — messaging, calls, and pages, with no servers or accounts."
      )
      .font(.body)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      VStack(alignment: .leading, spacing: 6) {
        Text("Choose a display name")
          .font(.headline)
        TextField("Your name (shown to peers)", text: $draftName)
          .textFieldStyle(.roundedBorder)
          .autocorrectionDisabled()
        Text(
          "Included in your announces so peers see a name instead of a raw address. You can change it anytime in Settings."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
      .padding(.top, 8)
      Spacer()
    }
  }

  private var addressStep: some View {
    VStack(spacing: 16) {
      Spacer()
      Text("Your address")
        .font(.title.bold())
      Text(
        "Your identity hash is your address on the network. Share it — or its QR code — so others can message or call you."
      )
      .font(.body)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      if let hex = stack.identity?.hexHash {
        if let qr = qrImage {
          qr
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: 200, height: 200)
            .padding(10)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
        }
        Text(hex)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .multilineTextAlignment(.center)
          .padding(.horizontal)
      } else {
        ProgressView("Generating your identity…")
          .padding()
      }
      Spacer()
    }
    .task(id: stack.identity?.hexHash) {
      guard let hex = stack.identity?.hexHash else {
        qrImage = nil
        return
      }
      qrImage = await rnsQRImageAsync(hex)
    }
  }
}

// Separate view so the directory fetch lives only while step 3 is on screen.
private struct OnboardingConnectStep: View {
  @Environment(StackController.self) private var stack
  @State private var entries: [InterfaceDirectory.Entry] = []
  @State private var loadFailed = false
  @State private var added: Set<String> = []
  @State private var addError: String?

  private var quickAddable: [InterfaceDirectory.Entry] {
    Array(entries.filter(\.isQuickAddable).prefix(8))
  }

  var body: some View {
    VStack(spacing: 14) {
      Text("Connect to the mesh")
        .font(.title.bold())
      Text(
        "Add a community gateway to reach the wider network over the internet. Optional — you can mesh locally or add interfaces later in Settings."
      )
      .font(.body)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)

      if entries.isEmpty && !loadFailed {
        ProgressView("Finding gateways…")
          .padding()
      } else if quickAddable.isEmpty {
        Label(
          "No gateways available right now. You can add one later in Settings ▸ Interfaces.",
          systemImage: "wifi.exclamationmark"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding()
      } else {
        List(quickAddable) { entry in
          gatewayRow(entry)
        }
        .rnsContentListStyle()
        .frame(maxHeight: 300)
      }
      Spacer(minLength: 0)
    }
    .task {
      guard entries.isEmpty else { return }
      do { entries = try await InterfaceDirectory.fetchOnline() } catch { loadFailed = true }
    }
    .alert(
      "Couldn't Add Gateway",
      isPresented: Binding(
        get: { addError != nil },
        set: { if !$0 { addError = nil } }
      )
    ) {
      Button("OK", role: .cancel) { addError = nil }
    } message: {
      Text(addError ?? "")
    }
  }

  @ViewBuilder
  private func gatewayRow(_ entry: InterfaceDirectory.Entry) -> some View {
    let isAdded =
      added.contains(entry.name) || stack.savedInterfaces.contains { $0.name == entry.name }
    HStack(spacing: 12) {
      Image(systemName: "network")
        .foregroundStyle(Color.rnsAccent)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.name).font(.body).lineLimit(1)
        Text(entry.hostPort)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      if isAdded {
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(Color.rnsSuccess)
          .accessibilityLabel("Added")
      } else {
        Button("Add") { add(entry) }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(!stack.isRunning)
          .accessibilityLabel("Add \(entry.name)")
      }
    }
    .padding(.vertical, 2)
  }

  private func add(_ entry: InterfaceDirectory.Entry) {
    guard let kind = entry.savedKind,
      let port = entry.port,
      let portNum = UInt16(exactly: port)
    else { return }
    do {
      try stack.addAndSaveInterface(name: entry.name, host: entry.host, port: portNum, kind: kind)
      added.insert(entry.name)
    } catch {
      addError = error.localizedDescription
    }
  }
}
