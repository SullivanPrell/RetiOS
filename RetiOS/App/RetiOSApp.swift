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
import SwiftData
import SwiftUI

#if os(macOS)
import AppKit
#endif

@main
struct RetiOSApp: App {
  // macOS quits by calling exit(), which runs the C++ static destructors of
  // everything linked in—including the embedded i2pd's router singletons,
  // while i2pd's own threads are still running on them. That race is a
  // reproducible SIGSEGV on Quit (i2p::tunnel::Tunnels::Run reading a
  // half-destroyed i2p::transport::transports). SwiftUI offers no termination
  // hook of its own, so the shutdown lives in an NSApplicationDelegate.
  // iOS needs no equivalent: the system SIGKILLs the app, and a killed
  // process runs no destructors.
  #if os(macOS)
  @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
  #endif
  // RNSLogStore is created first so it installs the log handler before bringUp().
  // @Observable model → owned with @State and shared via .environment (NOT
  // @StateObject/.environmentObject, which are the ObservableObject spelling).
  @State private var logStore = RNSLogStore()
  @State private var stack: StackController
  @State private var calls = CallsController()
  @State private var nomadNet = NomadNetController()
  // Owned here (not as a per-view @StateObject in BLEMeshView) so the mesh
  // radio—and the UI state that reflects it—survives navigation. A
  // view-scoped controller would be torn down and recreated every time the
  // user left and returned to the BLE Mesh screen: the radio it started
  // would keep running (registered with `stack.transport`), but the fresh
  // controller would show "Off"/0 peers, and re-toggling would spin up a
  // *second*, conflicting CoreBluetooth stack on top of the first.
  @State private var bleMesh = BLEMeshController()
  // Owned here for the same reason as `bleMesh`, and for a sharper one: a
  // connected RNode registers a live `RNodeInterface` with `Transport`, and
  // `Transport.interfaces` holds it strongly. As a view-scoped `@State` the
  // controller died when the user navigated away from the RNode screen—taking
  // its `CBCentralManager` (and therefore the disconnect callback that
  // calls `teardown()`) with it, while the now-dead interface stayed
  // registered forever. Transport kept selecting it for outbound traffic that
  // silently went nowhere. App-scoped, the controller outlives navigation, so
  // teardown always runs and the interface is always deregistered.
  // Launch creates its `CBCentralManager` only when Bluetooth is already
  // authorized (`restoreCentral()`), so launch raises no permission prompt.
  @State private var rnode: RNodeScannerController
  // The Micron page library. App-scoped rather than owned by PagesContent: it
  // holds a security-scoped resource open when the user has pointed it at a
  // folder outside the container (a live NomadNet node's storage/pages, say),
  // and a view-scoped store would drop that access every time the section
  // switcher rebuilt the view—the same class of bug the two controllers
  // above document.
  //
  // iOS-only, because the Pages section is (Runestone is UIKit-only—see
  // MicronSourceEditor.swift). Not merely unused on the Mac: `init()` calls
  // `reload()`, which calls `ensureRootExists()`, which *creates*
  // Documents/nomadnet/pages. Keeping it cross-platform would mkdir a page
  // library on every Mac launch for a UI that does not exist there. Nothing
  // reachable on macOS reads `MicronPageStore` from the environment, so
  // dropping the injection below cannot trap the way a missing model
  // otherwise would.
  #if os(iOS)
  @State private var pageStore = MicronPageStore()
  #endif
  // NotificationManager is a singleton, injected into the environment so views
  // can observe navigateTo / openConversationHash reactively.
  @State private var notifs = NotificationManager.shared
  @Environment(\.scenePhase) private var scenePhase
  // The window's `.task` runs again whenever the window is recreated (a Mac window
  // reopened from the Dock, an iOS scene the system discarded); the controllers'
  // `setup` must run once, or each rerun registers a second set of destinations.
  @State private var didLaunch = false

  private let store = PersistenceController.makeContainer()
  private var container: ModelContainer { store.container }
  /// Set at launch when the on-disk store failed and the app runs on memory.
  @State private var storeFellBack = false

  init() {
    let stack = StackController()
    let rnode = RNodeScannerController()
    _stack = State(initialValue: stack)
    _rnode = State(initialValue: rnode)
    #if os(iOS)
    // CoreBluetooth delivers restored state only to a central created with the same
    // identifier, and a background relaunch may connect no scene to run the `.task` below.
    guard !StackController.isOfflineUITestRun else { return }
    let container = store.container
    rnode.onRestore = { [weak stack, weak rnode] in
      guard let stack, let rnode else { return }
      await stack.bringUp(modelContext: container.mainContext, notificationManager: .shared)
      guard let transport = stack.transport else { return }
      rnode.onInterfacesChanged = { [weak stack] in stack?.noteInterfacesChanged() }
      rnode.setup(transport: transport)
    }
    rnode.restoreCentral()
    #endif
  }

  /// Injects every app-owned model plus the shared container and theme.
  ///
  /// Applied to BOTH scenes deliberately. The macOS Settings (⌘,) scene used
  /// to inject only three of the six models—safe at the time, because no
  /// view reachable from it read the others, but `@Environment(T.self)` is
  /// non-optional and *traps* when the type is absent. One future line under
  /// RNS Tools or Identity reading `nomadNet` would have become a crash that
  /// compiles clean, passes tests, and reproduces only in the Preferences
  /// window. Injecting a model no view reads is free (it creates no
  /// observation dependency), so there is no reason to keep the scenes apart.
  ///
  /// The split below is by PLATFORM, not by scene, and it is the only kind of
  /// omission that is safe here: `MicronPageStore` does not exist on macOS at
  /// all, so no macOS view can read it and the trap above is unreachable. Both
  /// scenes still get identical environments on whichever platform they run.
  private func appEnvironment<C: View>(_ content: C) -> some View {
    let shared =
      content
      .environment(logStore)
      .environment(stack)
      .environment(calls)
      .environment(nomadNet)
      .environment(bleMesh)
      .environment(rnode)
      .environment(notifs)
    #if os(iOS)
    return
      shared
      .environment(pageStore)
      .modelContainer(container)
    #else
    return
      shared
      .modelContainer(container)
    #endif
  }

  var body: some Scene {
    WindowGroup {
      appEnvironment(RootView())
        .alert("History Isn't Being Saved", isPresented: $storeFellBack) {
          Button("OK", role: .cancel) {}
        } message: {
          Text(
            "RetiOS couldn't open its message store, so earlier messages, peers and channels "
              + "aren't shown, and nothing from this session is kept. Your saved history "
              + "isn't deleted. Quit and reopen RetiOS to try again, and update it if this "
              + "keeps happening.")
        }
        .task {
          guard !didLaunch else { return }
          didLaunch = true
          storeFellBack = store.fellBack
          #if os(macOS)
          // Before anything else: give the delegate the controller it
          // has to stop at Quit. Quitting earlier than this is safe—nothing
          // is running yet—and quitting *during* bringUp is
          // caught by I2PDaemon's own atexit backstop.
          appDelegate.stack = stack
          #endif

          // Wire the notification manager to CallsController before
          // bringing up the stack so no incoming calls are missed.
          notifs.callsController = calls

          // DEBUG-only fixture rows for screenshot review; no-op
          // unless `-seedDemoData YES` and the store is empty.
          DemoData.seedIfNeeded(container.mainContext)

          await stack.bringUp(
            modelContext: container.mainContext,
            notificationManager: notifs
          )
          if let transport = stack.transport,
            let rns = stack.reticulum,
            let identity = stack.identity
          {
            calls.setup(
              transport: transport, identity: identity, modelContext: container.mainContext)
            nomadNet.setup(
              transport: transport,
              reticulum: rns,
              identity: identity,
              modelContext: container.mainContext)
            nomadNet.takeBackHeldChats(from: stack)
            #if os(iOS)
            nomadNet.syncPageServer(pages: pageStore.pages, name: stack.nodeDisplayName)
            #endif
            bleMesh.onInterfacesChanged = { [weak stack] in
              stack?.noteInterfacesChanged()
            }
            bleMesh.setup(transport: transport)
            rnode.onInterfacesChanged = { [weak stack] in
              stack?.noteInterfacesChanged()
            }
            rnode.setup(transport: transport)

            // An offline UI-test run must stay off the air and off
            // the radios: enabling BLE mesh here would raise the
            // system Bluetooth dialog on the developer's own Mac,
            // which an unattended test must never do.
            if !StackController.isOfflineUITestRun {
              if bleMesh.enableOnStart {
                let name = stack.nodeDisplayName.isEmpty ? "RetiOS" : stack.nodeDisplayName
                bleMesh.enable(localName: name)
              }
              // Pick up messages parked at the propagation node while
              // the app was offline. No-op when no node is configured;
              // if no path is known yet the router downloads as soon
              // as one arrives (wantsDownloadOnPathAvailableFrom).
              stack.syncFromPropagationNode()
            }
          }
        }
        // iOS tears down idle TCP links while the app is backgrounded,
        // leaving RRC hubs in .disconnected/.failed when the user
        // comes back. Reconnect them the moment the scene is active.
        .onChange(of: scenePhase) { _, phase in
          guard !StackController.isOfflineUITestRun else { return }
          #if os(iOS)
          if phase == .background {
            stack.scheduleBackgroundRefresh()
            nomadNet.handOverHeldChats(to: stack)
          }
          #endif
          guard phase == .active else { return }
          nomadNet.takeBackHeldChats(from: stack)
          nomadNet.reconnectHubs()
          stack.wakeBackgroundNode()
          stack.importFromBackgroundNode()
        }
    }
    #if os(iOS)
    .backgroundTask(.appRefresh(StackController.backgroundRefreshTaskID)) {
      [stack, notifs, container] in
      await stack.refreshInBackground(container: container, notificationManager: notifs)
    }
    #endif
    #if os(macOS)
    // Native Mac window sizing—a sensible default, and a floor so the
    // three-column split view can't be crushed into uselessness.
    .defaultSize(width: 1100, height: 720)
    .windowResizability(.contentMinSize)
    #endif
    .commands { appCommands }

    // macOS Preferences window (⌘,). On iOS, Settings is reached via the
    // tab bar / sidebar; the `Settings` scene type is macOS-only.
    #if os(macOS)
    // Its own window, so the log stays open beside the app. The Window menu lists it.
    Window("RNS Logs", id: Self.logsWindowID) {
      appEnvironment(LogsView())
        .frame(minWidth: 560, minHeight: 320)
    }
    .defaultSize(width: 900, height: 600)

    // Its own window for the back button, which a settings pane has no place for.
    Window("Licenses", id: Self.licensesWindowID) {
      NavigationStack { LicensesView() }
        .frame(minWidth: 480, minHeight: 320)
    }
    .defaultSize(width: 640, height: 600)

    Settings { appEnvironment(SettingsView()) }
    #endif
  }

  #if os(macOS)
  static let logsWindowID = "logs"
  static let licensesWindowID = "licenses"
  #endif

  // MARK: - Menu-bar commands
  //
  // Routed through `NotificationManager.shared` (not the app-owned
  // controllers) because SwiftUI does not propagate the environment into the
  // `.commands` builder. Views observe the published intents and act; RootView
  // handles Announce / Sync since it always has the stack in its environment.

  @CommandsBuilder
  private var appCommands: some Commands {
    // File ▸ New Message / New Call (replaces the inert default "New").
    CommandGroup(replacing: .newItem) {
      Button("New Message") {
        let n = NotificationManager.shared
        n.navigateTo = .messages
        n.requestCompose += 1
      }
      .keyboardShortcut("n", modifiers: .command)

      Button("New Call") {
        let n = NotificationManager.shared
        n.navigateTo = .calls
        n.requestNewCall += 1
      }
      .keyboardShortcut("n", modifiers: [.command, .shift])

      // The Add-Contact-by-hash sheet is otherwise reachable only from the
      // Messages toolbar; a menu command is required since the toolbar can
      // be hidden/customized on macOS.
      Button("New Contact") {
        let n = NotificationManager.shared
        n.navigateTo = .messages
        n.requestAddContact += 1
      }
      .keyboardShortcut("n", modifiers: [.command, .control])
    }

    CommandMenu("Reticulum") {
      Button("Announce Now") { NotificationManager.shared.requestAnnounce += 1 }
        .keyboardShortcut("r", modifiers: .command)
      Button("Sync Propagation Node") { NotificationManager.shared.requestSync += 1 }
        .keyboardShortcut("s", modifiers: [.command, .shift])
    }

    CommandMenu("Go") {
      goButton("Messages", .messages, "1")
      goButton("Calls", .calls, "2")
      goButton("NomadNet", .nomadNet, "3")
      goButton("Interfaces", .interfaces, "4")
      goButton("Tools", .tools, "5")
      goButton("RRC", .rrc, "6")
      goButton("Identity", .identity, "7")
    }
  }

  private func goButton(_ title: String, _ tab: AppTab, _ key: KeyEquivalent) -> some View {
    Button(title) { NotificationManager.shared.navigateTo = tab }
      .keyboardShortcut(key, modifiers: .command)
  }
}

// MARK: - macOS application delegate

#if os(macOS)
/// Keeps the Reticulum stack running without a window, and stops it before
/// the process exits.
///
/// `-[NSApplication terminate:]` ends in `exit()`, which runs every static
/// destructor in the image. The embedded i2pd keeps its router (netDb,
/// transports, tunnels) in dylib-scope C++ singletons served by a dozen of its
/// own threads, so an exit that hasn't stopped i2pd first destroys those
/// singletons *underneath* live threads—a use-after-destruction that shows up
/// as a SIGSEGV in `i2p::tunnel::Tunnels::Run` on the way out. Stopping the
/// stack first (`Reticulum.stop()` → `I2PInterface.stop()` → `C_StopI2P`) joins
/// those threads while they're still healthy, and also lets i2pd flush its netDb
/// and drop its leaseSets instead of leaving them stale on the I2P network.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {

  /// Wired up by `RetiOSApp` when the scene appears.
  ///
  /// Weak: the controller is
  /// owned by the `App`, and a delegate outliving it should not keep the whole
  /// stack alive.
  weak var stack: StackController?

  /// How long a graceful stop gets before the process leaves anyway.
  ///
  /// The stop is bounded work (join i2pd's threads, write netDb, flush the
  /// path table), but "bounded" is not "quick" on a cold disk, and no amount
  /// of it justifies an app that won't quit.
  private static let teardownDeadline: DispatchTimeInterval = .seconds(8)

  /// Held for the process lifetime.
  ///
  /// App Nap would otherwise throttle the stack's timers (announces,
  /// keepalives, path expiry) whenever no window is visible.
  private var activity: NSObjectProtocol?

  func applicationDidFinishLaunching(_ notification: Notification) {
    activity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep, reason: "Running the Reticulum transport")
  }

  /// Closing the window leaves the stack running; the app stops only when the user quits it.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let work = stack?.beginTearDown() else { return .terminateNow }

    // The deadline runs on its own queue and calls `_exit` directly, rather
    // than being a main-queue timer that asks AppKit nicely: the case it
    // exists for is precisely the one where the graceful path is wedged.
    // `_exit` skips atexit handlers and static destructors, so the crash
    // this whole delegate is here to prevent is unreachable from it too.
    let deadline = DispatchWorkItem {
      Reticulum.log(
        "MacAppDelegate: stack shutdown exceeded its deadline — exiting anyway", level: .error)
      _exit(0)
    }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(
      deadline: .now() + Self.teardownDeadline,
      execute: deadline)

    DispatchQueue.global(qos: .userInitiated).async {
      work()
      deadline.cancel()
      DispatchQueue.main.async {
        NSApp.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }
}
#endif
