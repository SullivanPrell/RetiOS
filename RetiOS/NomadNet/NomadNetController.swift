//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation
import NomadNet
import Observation
import ReticulumSwift
import SwiftData

#if os(iOS)
import UIKit
#endif

// MARK: - NomadNetAppAdapter

/// Thin adapter satisfying NomadNetworkAppProtocol for use by RRCManager.
///
/// Holds strong references to the production Reticulum + Identity so that
/// RRCHub.connectWorker() can reach the transport. RRCManager holds this
/// via a `weak var app` so there is no retain cycle.
private final class NomadNetAppAdapter: NomadNetworkAppProtocol {
  let reticulum: Reticulum
  let identity: Identity
  let storagePath: URL?
  var peerDisplayName: String? { UserDefaults.standard.string(forKey: "rrcNickname") }

  init(reticulum: Reticulum, identity: Identity, storagePath: URL?) {
    self.reticulum = reticulum
    self.identity = identity
    self.storagePath = storagePath
  }
}

// MARK: - NomadNetController

/// Owns the browser and the `RRCManager`, and publishes their state to the NomadNet and
/// Channels screens.
@MainActor
@Observable
final class NomadNetController {

  // MARK: Browser state

  /// The page on screen, with its anchors, folds, glyphs and `#!fg=`/`#!bg=` colors.
  private(set) var currentPage: NomadNet.MicronPage?
  var currentNodes: [MicronNode] { currentPage?.nodes ?? [] }
  /// The last file a `/file/` link saved.
  private(set) var downloadedFile: URL?
  private(set) var currentURL: NomadNetURL? {
    // Set here, so the button is right while the page loads and when it fails to.
    didSet {
      identifyToNode =
        currentURL.map {
          UserDefaults.standard.bool(forKey: Self.identifyKey(for: $0.destinationHash))
        } ?? false
    }
  }
  private(set) var isLoading = false
  private(set) var errorMessage: String?
  private(set) var canGoBack = false
  private(set) var canGoForward = false

  /// Whether the app identifies ("log in") to the node in the URL bar.
  ///
  /// Reflects
  /// the persisted per-node toggle and drives the URL-bar identify control.
  /// Mirrors Python NomadNet's per-node `should_identify_on_connect`.
  private(set) var identifyToNode = false

  // MARK: RRC state

  /// Live hub manager: non-nil after setup().
  private(set) var rrcManager: RRCManager?

  /// Bumped whenever `RRCManager` reports a change to its hub/room state.
  ///
  /// `RRCManager` is a plain library type with no observation support, so views
  /// showing hub state have nothing to depend on. `@Observable` notifies
  /// per-property, so the dependency must be explicit: hub views read this
  /// counter.
  private(set) var rrcRevision: Int = 0

  /// The rooms the user keeps connected, by hub.
  private(set) var heldChats: [HeldHub]

  /// Hubs heard on `rrc.hub` announces, newest first, kept across launches.
  private(set) var discoveredHubs: [DiscoveredHub] = []

  /// How many discovered hubs are kept.
  static let maxDiscoveredHubs = 100
  static let discoveredHubsKey = "rrcDiscoveredHubs"
  @ObservationIgnored private let defaults: UserDefaults

  init(
    defaults: UserDefaults = .standard, rrcManager: RRCManager? = nil,
    modelContext: ModelContext? = nil
  ) {
    self.defaults = defaults
    self.rrcManager = rrcManager
    self.modelContext = modelContext
    heldChats = HeldHub.load(from: defaults)
    discoveredHubs =
      defaults.data(forKey: Self.discoveredHubsKey)
      .flatMap { try? JSONDecoder().decode([DiscoveredHub].self, from: $0) } ?? []
  }

  // MARK: Page serving

  /// UserDefaults key for Pages ▸ Serve These Pages; off by default.
  static let servePagesKey = "servePages"

  /// The `nomadnetwork.node` address while the Pages folder is served.
  private(set) var pageServerHash: Data?
  @ObservationIgnored private var pageServer: NomadNodeServer?
  @ObservationIgnored private var pageServerAnnouncer: Task<Void, Never>?
  @ObservationIgnored private var nodeName = ""
  @ObservationIgnored private var transport: Transport?
  @ObservationIgnored private var identity: Identity?

  /// Starts, refreshes or stops the page server to match the setting and `pages`.
  ///
  /// Announces 6 s after starting, as Python's `Node` does (`Node.py:50-57`), then on the app's
  /// announce interval.
  func syncPageServer(pages: [MicronPage], name: String) {
    nodeName = name
    guard UserDefaults.standard.bool(forKey: Self.servePagesKey), let transport, let identity
    else {
      pageServerAnnouncer?.cancel()
      pageServer?.stop()
      pageServer = nil
      pageServerHash = nil
      return
    }
    if pageServer == nil {
      guard let server = try? NomadNodeServer(identity: identity, transport: transport) else {
        return
      }
      pageServer = server
      pageServerHash = server.destination.hash
      if !StackController.isOfflineUITestRun { startPageServerAnnouncer() }
    }
    pageServer?.serve(pages: pages)
  }

  private func startPageServerAnnouncer() {
    pageServerAnnouncer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(NNNode.startAnnounceDelay))
      var last: Date?
      while !Task.isCancelled {
        guard let self, let server = self.pageServer else { return }
        if AnnounceSchedule.isDue(last: last, interval: AnnounceSchedule.interval) {
          server.announce(name: self.nodeName)
          last = Date()
        }
        try? await Task.sleep(for: AnnounceSchedule.tick)
      }
    }
  }

  // MARK: Private

  @ObservationIgnored private var browser: ReticulumNomadNetBrowser?
  /// Page images by node and path, bounded as Python bounds its image cache
  /// (`IMAGE_CACHE_MAX_BYTES`, Browser.py:1079).
  @ObservationIgnored private let imageCache: NSCache<NSString, NSData> = {
    let cache = NSCache<NSString, NSData>()
    cache.totalCostLimit = 192 * 1024 * 1024
    return cache
  }()
  @ObservationIgnored private var modelContext: ModelContext?
  // keeps adapter alive (RRCManager holds weak ref)
  @ObservationIgnored private var appAdapter: NomadNetAppAdapter?
  @ObservationIgnored private var nodeAnnounceHandler: NomadNetNodeAnnounceHandler?
  @ObservationIgnored private var hubAnnounceHandler: RRCHubAnnounceHandler?
  @ObservationIgnored private var redialTask: Task<Void, Never>?
  /// The background node taking the held rooms over, or giving them back.
  @ObservationIgnored private var handover: Task<Void, Never>?

  // MARK: - Setup

  func setup(
    transport: Transport,
    reticulum: Reticulum,
    identity: Identity,
    modelContext: ModelContext
  ) {
    self.modelContext = modelContext
    self.transport = transport
    self.identity = identity

    // Adapter feeds RRCHub with Reticulum transport + Identity.
    let storagePath = (DemoData.isEnabled ? URL.temporaryDirectory : .documentsDirectory)
      .appending(path: "nomadnet", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: storagePath, withIntermediateDirectories: true)
    let adapter = NomadNetAppAdapter(
      reticulum: reticulum, identity: identity,
      storagePath: storagePath)
    appAdapter = adapter

    // Create RRCManager and wire message / change callbacks.
    let manager = RRCManager(app: adapter)
    manager.onMessageCallback = { [weak self] hub, msg in
      Task { @MainActor [weak self] in
        self?.handleRRCMessage(hub: hub, msg: msg)
      }
    }
    manager.onChangeCallback = { [weak self] hub in
      Task { @MainActor [weak self] in
        self?.rrcRevision &+= 1
        self?.syncHubName(hub)
      }
    }
    rrcManager = manager

    // Restore hubs persisted by RRCManager (rooms, nick overrides,
    // auto-reconnect flags, message history). Without this, every joined
    // channel comes back dead after a relaunch: the ChannelEntity rows
    // still render in ChannelsView, but findHub() returns nil so the
    // room view can never reconnect or send.
    manager.load()
    #if DEBUG
    DemoData.addHub(to: manager)
    #endif
    // Room discovery and member lists come from the hub's /list and /who replies.
    for hub in manager.hubs {
      hub.setAutoList(true, save: false)
      hub.setAutoWho(true, save: false)
    }
    // Restoring hub *state* is what makes joined channels usable again;
    // redialling their links is not, and an offline UI-test run must not.
    if !StackController.isOfflineUITestRun {
      reconnectHubs()
      redialTask?.cancel()
      redialTask = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(60))
          self?.redialHeldHubs()
        }
      }
    }

    // Register nomadnetwork.node announce handler to populate the Peers tab
    // with actual NomadNet nodes (separate from the LXMF peer list).
    let nodeHandler = NomadNetNodeAnnounceHandler(container: modelContext.container)
    transport.register(announceHandler: nodeHandler)
    nodeAnnounceHandler = nodeHandler

    let hubHandler = RRCHubAnnounceHandler { [weak self] hash, name in
      Task { @MainActor [weak self] in self?.noteDiscoveredHub(hash: hash, name: name) }
    }
    transport.register(announceHandler: hubHandler)
    hubAnnounceHandler = hubHandler

    // Browser. Pass the identity so the browser can identify to nodes on the
    // link (parity with Python's Browser, which lets nodes gate / personalise
    // pages).
    let b = ReticulumNomadNetBrowser(transport: transport, identity: identity)
    // Per-node identify predicate (parity with Python's
    // `directory.should_identify_on_connect`). Reads the persisted per-node
    // toggle directly from UserDefaults so it's correct for whichever node is
    // being contacted, with no MainActor hop, pushed state or race.
    b.shouldIdentify = { hash in
      UserDefaults.standard.bool(forKey: NomadNetController.identifyKey(for: hash))
    }
    b.onPageParsed = { [weak self] page, url in
      Task { @MainActor [weak self] in
        self?.currentPage = page
        self?.currentURL = url
        self?.isLoading = false
        self?.errorMessage = nil
        self?.updateHistory()
      }
    }
    b.onError = { [weak self] reason, _ in
      Task { @MainActor [weak self] in
        self?.isLoading = false
        self?.errorMessage = reason
        // Refresh Back/Forward enablement too: a failed navigation can still
        // have moved the history cursor, leaving the buttons stale.
        self?.updateHistory()
      }
    }
    browser = b
  }

  // MARK: - Browser navigation

  /// A page image's bytes, from the cache or its node's `/media` handler (Browser.py:953-996).
  ///
  /// - Returns: `nil` when the URL doesn't resolve or the fetch fails.
  func imageData(for image: MicronImage) async -> Data? {
    guard let target = MicronMedia.target(image.url, current: currentURL), let browser else {
      return nil
    }
    let key = (target.hash.hexString + ":" + target.path) as NSString
    if let cached = imageCache.object(forKey: key) { return cached as Data }
    guard let data = await browser.fetchMedia(hash: target.hash, path: target.path) else {
      return nil
    }
    imageCache.setObject(data as NSData, forKey: key, cost: data.count)
    return data
  }

  func navigate(to urlString: String, fields: [String: String] = [:]) {
    guard let url = NomadNetURL.parse(urlString) else {
      errorMessage = "Invalid NomadNet URL"
      return
    }
    navigate(to: url, fields: fields)
  }

  /// Show why a tapped link didn't load, over the current page.
  func showLinkError(_ message: String) { errorMessage = message }

  /// Navigate to a page, optionally carrying form-field values. `fields` are
  /// sent to the node as `field_<name>` (widget/form inputs), distinct from the
  /// URL's `var_<name>` variables, matching Python's NomadNet Browser.
  ///
  /// Passing
  /// them here (rather than flattening them into the URL string) is what keeps
  /// a submitted form field from being mis-sent as a URL variable.
  func navigate(to url: NomadNetURL, fields: [String: String] = [:]) {
    if url.path.hasPrefix("/file/") { return download(url, fields: fields) }
    downloadedFile = nil
    isLoading = true
    errorMessage = nil
    currentURL = url  // populate URL bar immediately, not just on success
    browser?.navigate(to: url, fields: fields)
  }

  /// Toggle whether the app identifies ("log in") to the current node, persist the
  /// choice per-node, and reload so it takes effect immediately.
  ///
  /// Turning it on re-requests the page with the identity revealed (so the node
  /// can serve logged-in content); turning it off re-requests anonymously.
  ///
  /// Mirrors Python
  /// NomadNet's per-node "Identify when connecting" setting, surfaced in the URL
  /// bar. No-op when no page is loaded (nothing to identify to).
  func setIdentify(_ on: Bool) {
    guard let url = currentURL else { return }
    UserDefaults.standard.set(on, forKey: Self.identifyKey(for: url.destinationHash))
    identifyToNode = on
    // The page link identifies once, when it establishes (Browser.py:2030-2035).
    browser?.closePageLink()
    reload()
  }

  /// Downloads a `/file/` path from the node the page came from, as `Browser.retrieve_url`
  /// allows (Browser.py:1505-1515), into Caches/Downloads.
  private func download(_ url: NomadNetURL, fields: [String: String]) {
    guard url.destinationHash == currentURL?.destinationHash else {
      errorMessage = "Can't download a file from a node other than the one loaded"
      return
    }
    isLoading = true
    errorMessage = nil
    browser?.download(url, fields: fields) { [weak self] result in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isLoading = false
        switch result {
        case .failure(let error):
          self.errorMessage = error.reason
        case .success(let response):
          guard let file = NomadNetFile.file(in: response.data, metadata: response.metadata) else {
            // Plain bytes are a page (Browser.py:2213-2215).
            self.browser?.handleResponse(response.data, url: url)
            return
          }
          do {
            self.downloadedFile = try NomadNetFile.save(
              file.data, name: file.name,
              in: URL.cachesDirectory.appending(path: "Downloads", directoryHint: .isDirectory))
          } catch {
            self.errorMessage = "Could not save \(file.name): \(error.localizedDescription)"
          }
        }
      }
    }
  }

  /// Loads a partial and parses it, or a line saying why it failed (Browser.py:1245-1290).
  func loadPartial(_ partial: MicronPartial, fields: [String: String]) async -> [MicronNode] {
    let failed = { (reason: String) -> [MicronNode] in
      [
        .line(
          [.text("Could not load partial \(partial.url): \(reason)", style: .default)], depth: 0,
          alignment: .left)
      ]
    }
    guard let url = MicronLinkAction.partialURL(partial, current: currentURL) else {
      return failed("Malformed URL")
    }
    guard let browser else { return failed("Transport unavailable") }
    let result = await withCheckedContinuation { continuation in
      browser.loadPartial(url, fields: fields) { continuation.resume(returning: $0) }
    }
    switch result {
    case .failure(let error):
      return failed(error.reason)
    case .success(let response):
      guard let markup = String(data: response.data, encoding: .utf8) else {
        return failed("Response is not text")
      }
      let trimmed = String(markup.reversed().drop(while: \.isWhitespace).reversed())
      return MicronParser.parsePage(
        NomadNetUtil.stripModifiers(trimmed) ?? "",
        inheritingColorsFrom: currentPage ?? NomadNet.MicronPage(nodes: [])
      ).nodes
    }
  }

  /// Whether an RRC link's hub is already joined.
  func hasHub(_ link: MicronLinkAction.RRCLink) -> Bool {
    rrcManager?.findHub(hash: link.hub, destName: link.destName) != nil
  }

  /// Opens an RRC link's hub, and its room, then shows the RRC tab (Browser.py:613-632,
  /// Channels.py:1722-1734).
  ///
  /// A room joins now when the hub is connected, or on the hub's welcome otherwise.
  /// Joins the hub and room a link names, and opens the room in the RRC tab.
  func openRRC(_ link: MicronLinkAction.RRCLink) {
    let destName = link.destName ?? RRC.defaultDestName
    guard
      let hub = rrcManager?.findHub(hash: link.hub, destName: destName)
        ?? joinChannel(hubHash: link.hub, destName: destName)
    else { return }
    if hub.status == .disconnected || hub.status == .failed { hub.connect() }
    if let room = link.room, !hub.rooms.contains(room) {
      if hub.status == .connected { try? hub.joinRoom(room) } else { hub.addRoom(room) }
    }
    NotificationManager.shared.openChannel = ChannelPage(link)
    NotificationManager.shared.navigateTo = .rrc
  }

  /// UserDefaults key for a node's persisted "identify on connect" toggle.
  ///
  /// Static so the browser's `shouldIdentify` predicate can read it without a
  /// MainActor hop.
  static func identifyKey(for destinationHash: Data) -> String {
    "nnIdentify." + destinationHash.hexString
  }

  func goBack() {
    isLoading = true
    errorMessage = nil
    browser?.goBack()
    updateHistory()
  }

  func goForward() {
    isLoading = true
    errorMessage = nil
    browser?.goForward()
    updateHistory()
  }

  func reload() {
    // With no page loaded there is nothing to reload, and the browser fires
    // neither onPageLoaded nor onError, so setting isLoading would leave the
    // spinner spinning forever. No-op instead.
    guard currentURL != nil else { return }
    isLoading = true
    errorMessage = nil
    browser?.reload()
  }

  // MARK: - RRC channel management

  /// Join an RRC hub and start receiving messages.
  ///
  /// Returns the hub (existing one if already joined; new one otherwise).
  @discardableResult
  func joinChannel(
    hubHash: Data,
    destName: String = RRC.defaultDestName,
    name: String? = nil
  ) -> RRCHub? {
    guard let manager = rrcManager else { return nil }
    let hub = manager.addHub(hash: hubHash, destName: destName, name: name)
    // Joined channels should come back automatically after a relaunch or
    // when the app returns to the foreground (see reconnectHubs()).
    hub.setAutoReconnect(true)
    hub.setAutoList(true)
    hub.setAutoWho(true)
    hub.connect()
    // Upsert ChannelEntity so it appears in ChannelsView immediately.
    if let ctx = modelContext {
      let hexHash = hubHash.hexString
      let desc = FetchDescriptor<ChannelEntity>(
        predicate: #Predicate { $0.channelHash == hexHash }
      )
      if (try? ctx.fetch(desc))?.first == nil {
        ctx.insert(
          ChannelEntity(
            channelHash: hexHash,
            name: name ?? hub.name,
            destName: destName))
        try? ctx.save()
      }
    }
    return hub
  }

  /// Reconnect any auto-reconnect hubs that have dropped their link.
  ///
  /// Called after setup (restoring persisted hubs) and whenever the app returns
  /// to the foreground, because iOS tears down idle network connections while
  /// backgrounded, so open hubs are usually dead on resume.
  func reconnectHubs() {
    guard let manager = rrcManager else { return }
    for hub in manager.hubs where hub.autoReconnect {
      if hub.status == .disconnected || hub.status == .failed {
        hub.connect()
      }
    }
  }

  // MARK: - Rooms kept connected

  func isHeld(_ room: String, on hub: RRCHub) -> Bool {
    heldChats.contains { $0.matches(hub) && $0.rooms.contains(room) }
  }

  func setHeld(_ held: Bool, room: String, on hub: RRCHub) {
    var rooms = Set(heldChats.first { $0.matches(hub) }?.rooms ?? [])
    if held { rooms.insert(room) } else { rooms.remove(room) }
    setHeldRooms(rooms, on: hub)
  }

  private func setHeldRooms(_ rooms: Set<String>, on hub: RRCHub) {
    heldChats.removeAll { $0.matches(hub) }
    if !rooms.isEmpty {
      heldChats.append(
        HeldHub(hash: hub.hubHash, destName: hub.destName, rooms: rooms.sorted()))
    }
    HeldHub.save(heldChats, to: defaults)
  }

  func leaveRoom(_ room: String, on hub: RRCHub) {
    setHeld(false, room: room, on: hub)
    hub.partRoom(room)
    hub.removeRoom(room)
  }

  /// Deletes a room's messages from this device.
  func clearRoom(_ room: String, on hub: RRCHub) {
    hub.clearMessages(room)
    guard let modelContext else { return }
    let (channelHash, room) = (hub.hubHash.hexString, Optional(room))
    Self.delete(
      #Predicate { $0.channelHash == channelHash && $0.room == room }, in: modelContext)
  }

  private var heldHubs: [RRCHub] {
    (rrcManager?.hubs ?? []).filter { hub in heldChats.contains { $0.matches(hub) } }
  }

  /// Dials the held hubs that couldn't be reached: `RRCHub` retries a lost link, not a failed
  /// dial.
  private func redialHeldHubs() {
    for hub in heldHubs where hub.status == .failed { hub.connect() }
  }

  #if os(iOS)
  /// Has the background node join the held rooms before iOS suspends the app, then leaves them.
  func handOverHeldChats(to stack: StackController) {
    guard stack.inBackgroundNode else { return }
    handover?.cancel()
    let assertion = UIApplication.shared.beginBackgroundTask()
    handover = Task {
      await stack.holdChats(true)
      // Both stay in the rooms while the node connects, so nothing falls between them.
      try? await Task.sleep(for: .seconds(10))
      if !Task.isCancelled { for hub in heldHubs { hub.disconnect() } }
      UIApplication.shared.endBackgroundTask(assertion)
    }
  }
  #endif

  /// Imports what the background node heard, and has it leave the rooms once the app is in them.
  func takeBackHeldChats(from stack: StackController) {
    guard stack.inBackgroundNode else { return }
    handover?.cancel()
    handover = Task {
      importHeldChats()
      await stack.holdChats(false)
      // Again once the node has let go, for what it heard while the app reconnected.
      try? await Task.sleep(for: .seconds(20))
      if !Task.isCancelled { importHeldChats() }
    }
  }

  private func importHeldChats() {
    guard let group = SharedInstance.container, let container = modelContext?.container,
      let own = identity?.hash
    else { return }
    let directory = BackgroundMessaging.paths(in: group).chats
    Self.heldImportQueue.async {
      Self.importHeld(from: directory, into: ModelContext(container), own: own)
    }
  }

  private static let heldImportQueue = DispatchQueue(
    label: "dev.sprell.retios.held-chats-import", qos: .userInitiated)

  /// Stores the room messages in `directory`, then removes their files.
  nonisolated static func importHeld(from directory: URL, into ctx: ModelContext, own: Data) {
    let urls = BackgroundMessaging.pending(in: directory)
    guard !urls.isEmpty else { return }
    let held = urls.compactMap { url in
      (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(HeldMessage.self, from: $0) }
    }
    // Stored messages already matched, so a sender's quick repeat isn't taken for a copy.
    var matched: Set<String> = []
    for (hub, messages) in Dictionary(grouping: held, by: \.hub) {
      let hubHex = hub.hexString
      // No channel: the user left this hub.
      guard
        let channel = try? ctx.fetch(
          FetchDescriptor<ChannelEntity>(predicate: #Predicate { $0.channelHash == hubHex })
        ).first
      else { continue }
      for message in messages {
        let (sender, room, text) = (message.sender.hexString, Optional(message.room), message.text)
        let heard = Date(timeIntervalSince1970: Double(message.ts) / 1000)
        // During a handover the app hears it too, and each connection stamps its own arrival.
        let (from, to) = (heard.addingTimeInterval(-5), heard.addingTimeInterval(5))
        let copies = FetchDescriptor<ChannelMessageEntity>(
          predicate: #Predicate {
            $0.channelHash == hubHex && $0.room == room && $0.senderHash == sender
              && $0.content == text && $0.timestamp >= from && $0.timestamp <= to
          })
        if let copy = try? ctx.fetch(copies).first(where: { !matched.contains($0.messageID) }) {
          matched.insert(copy.messageID)
          continue
        }
        let id = "\(hubHex):\(message.room):\(message.ts):\(sender)"
        matched.insert(id)
        ctx.insert(
          ChannelMessageEntity(
            channelHash: hubHex, messageID: id,
            senderHash: sender, senderNick: message.nick, room: message.room, content: text,
            timestamp: heard))
        channel.lastActivity = max(channel.lastActivity, heard)
        if message.sender != own { channel.unreadCount += 1 }
      }
    }
    // The files are the only copy until the store has them.
    guard (try? ctx.save()) != nil else { return }
    for url in urls { try? FileManager.default.removeItem(at: url) }
  }

  /// The live hub behind a `ChannelEntity`, if the manager has it.
  func hub(channelHash: String, destName: String) -> RRCHub? {
    guard let hash = Data(hexString: channelHash) else { return nil }
    return rrcManager?.findHub(hash: hash, destName: destName)
  }

  /// Records a hub heard on an `rrc.hub` announce.
  func noteDiscoveredHub(hash: Data, name: String?, at date: Date = Date()) {
    let previous = discoveredHubs.first { $0.hash == hash }
    discoveredHubs.removeAll { $0.hash == hash }
    discoveredHubs.insert(
      DiscoveredHub(hash: hash, name: name ?? previous?.name, lastHeard: date), at: 0)
    discoveredHubs = Array(discoveredHubs.prefix(Self.maxDiscoveredHubs))
    defaults.set(try? JSONEncoder().encode(discoveredHubs), forKey: Self.discoveredHubsKey)
  }

  /// Clears a channel's unread badge.
  func clearUnread(channelHash: String) {
    guard let ctx = modelContext else { return }
    let desc = FetchDescriptor<ChannelEntity>(
      predicate: #Predicate { $0.channelHash == channelHash })
    if let channel = (try? ctx.fetch(desc))?.first, channel.unreadCount > 0 {
      channel.unreadCount = 0
      try? ctx.save()
    }
  }

  /// Deletes a room's hub events, which the room view shows only while it is open.
  func discardRoomEvents(channelHash: String, room: String) {
    guard let modelContext else { return }
    Self.discardRoomEvents(in: modelContext, channelHash: channelHash, room: room)
  }

  static func discardRoomEvents(in ctx: ModelContext, channelHash: String, room: String) {
    let r: String? = room
    delete(
      #Predicate { $0.channelHash == channelHash && $0.room == r && $0.senderHash == "" }, in: ctx)
  }

  private static func delete(_ messages: Predicate<ChannelMessageEntity>, in ctx: ModelContext) {
    let found = (try? ctx.fetch(FetchDescriptor(predicate: messages))) ?? []
    guard !found.isEmpty else { return }
    for message in found { ctx.delete(message) }
    try? ctx.save()
  }

  /// Disconnect and remove an RRC hub.
  func leaveChannel(channelHash: String) {
    guard let manager = rrcManager,
      let hashData = Data(hexString: channelHash)
    else { return }
    // Look up the stored destName to find the right hub even with custom dest names.
    var destName: String = RRC.defaultDestName
    if let ctx = modelContext {
      let chanDesc = FetchDescriptor<ChannelEntity>(
        predicate: #Predicate { $0.channelHash == channelHash }
      )
      destName = (try? ctx.fetch(chanDesc))?.first?.destName ?? RRC.defaultDestName
    }
    if let hub = manager.findHub(hash: hashData, destName: destName) {
      setHeldRooms([], on: hub)
      manager.removeHub(hub)
    }
    // Remove the persisted ChannelEntity + its messages.
    if let ctx = modelContext {
      let chanDesc = FetchDescriptor<ChannelEntity>(
        predicate: #Predicate { $0.channelHash == channelHash }
      )
      if let entity = (try? ctx.fetch(chanDesc))?.first {
        ctx.delete(entity)
      }
      let msgDesc = FetchDescriptor<ChannelMessageEntity>(
        predicate: #Predicate { $0.channelHash == channelHash }
      )
      for message in (try? ctx.fetch(msgDesc)) ?? [] { ctx.delete(message) }
      try? ctx.save()
    }
  }

  // MARK: - Private helpers

  private func updateHistory() {
    canGoBack = browser?.history.canGoBack ?? false
    canGoForward = browser?.history.canGoForward ?? false
  }

  /// Names a channel joined by hash after the hub's WELCOME, unless the user named it.
  private func syncHubName(_ hub: RRCHub?) {
    guard let hub, let name = hub.hubName, !name.isEmpty, let ctx = modelContext else { return }
    let hex = hub.hubHash.hexString
    let desc = FetchDescriptor<ChannelEntity>(predicate: #Predicate { $0.channelHash == hex })
    guard let channel = (try? ctx.fetch(desc))?.first, channel.isUnnamed else { return }
    channel.name = name
    try? ctx.save()
  }

  /// Deterministic dedup ID: hub + room + timestamp + sender, plus the text for room events,
  /// which have no sender and can share a millisecond.
  nonisolated static func messageID(hubHex: String, msg: RRCMessage, senderHex: String) -> String {
    let id = "\(hubHex):\(msg.room ?? ""):\(msg.ts):\(senderHex)"
    return msg.isChat ? id : id + ":" + msg.text
  }

  /// Persist an inbound RRC message to SwiftData and bump the channel unread count.
  ///
  /// The rest (joins, parts, notices, errors) is a room event, stored without a sender. One for
  /// no room has nowhere to show.
  func handleRRCMessage(hub: RRCHub, msg: RRCMessage) {
    guard msg.isChat || msg.room != nil,
      let ctx = modelContext,
      // A message queued before the user left this hub must not bring its channel back.
      rrcManager?.findHub(hash: hub.hubHash, destName: hub.destName) === hub
    else { return }

    let hubHex = hub.hubHash.hexString
    let senderHex = msg.isChat ? msg.src?.hexString ?? "" : ""
    let ts =
      msg.ts > 0
      ? Date(timeIntervalSince1970: Double(msg.ts) / 1000.0)
      : Date()
    let msgID = Self.messageID(hubHex: hubHex, msg: msg, senderHex: senderHex)

    // Dedup.
    let dedup = FetchDescriptor<ChannelMessageEntity>(
      predicate: #Predicate { $0.messageID == msgID }
    )
    guard (try? ctx.fetch(dedup))?.isEmpty != false else { return }

    // Upsert ChannelEntity.
    let chanDesc = FetchDescriptor<ChannelEntity>(
      predicate: #Predicate { $0.channelHash == hubHex }
    )
    let channel: ChannelEntity
    if let existing = (try? ctx.fetch(chanDesc))?.first {
      channel = existing
    } else {
      channel = ChannelEntity(
        channelHash: hubHex,
        name: hub.name,
        destName: hub.destName)
      ctx.insert(channel)
    }
    // Locally sent messages are echoed back by the hub. They must not inflate
    // the channel's unread badge (ownSrc == rrcManager.identity.hash).
    let ownHex = rrcManager?.identity?.hash.hexString
    if msg.isChat {
      channel.lastActivity = ts
      if ownHex != senderHex { channel.unreadCount += 1 }
    }

    // Insert message.
    ctx.insert(
      ChannelMessageEntity(
        channelHash: hubHex,
        messageID: msgID,
        senderHash: senderHex,
        senderNick: msg.nick,
        room: msg.room,
        content: msg.storedText,
        timestamp: ts
      ))
    try? ctx.save()
  }
}

// MARK: - Hub discovery

/// A hub heard on an `rrc.hub` announce.
struct DiscoveredHub: Identifiable, Equatable, Codable {
  let hash: Data
  /// The announce's app data as text; gorrcd announces none.
  var name: String?
  var lastHeard: Date
  var id: Data { hash }
}

/// Feeds `rrc.hub` announces to `NomadNetController.noteDiscoveredHub`.
final class RRCHubAnnounceHandler: AnnounceHandler {
  var aspectFilter: String? { RRC.defaultDestName }
  private let onHub: @Sendable (Data, String?) -> Void

  init(onHub: @escaping @Sendable (Data, String?) -> Void) { self.onHub = onHub }

  func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?,
    announcePacketHash: Data, isPathResponse: Bool
  ) {
    onHub(destinationHash, NomadNetNodeAnnounceHandler.parseName(from: appData))
  }
}
