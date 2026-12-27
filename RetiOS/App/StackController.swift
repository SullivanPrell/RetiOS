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
import LXMF
import Network
import Observation
import ReticulumSwift
import Security
import SwiftData

#if os(iOS)
import BackgroundTasks
#endif

/// Owns the Reticulum stack, LXMF router, and lifecycle for the app.
///
/// Platform strategy:
///   - iOS / iPadOS: always starts an embedded Reticulum instance with AutoInterface.
///   - macOS: probes port 37428 for an existing rnsd; if found, connects via
///     LocalInterface (client mode). If nothing is listening, starts embedded.
///
/// All other controllers receive transport/router after bringUp() completes.
@MainActor
@Observable
final class StackController {

  // MARK: - Saved interface model

  /// The wire-level interface type for a saved entry.
  ///
  /// Defaults to `.tcp` so existing persisted data (pre-multi-kind) decodes unchanged.
  enum SavedInterfaceKind: String, Codable {
    case tcp
    case backbone
    case yggdrasil  // TCP over an IPv6 Yggdrasil address—stored separately for icon/label
  }

  /// A user-added client interface whose config survives app restarts.
  struct SavedInterface: Codable, Identifiable {
    var id: String { name }
    var name: String
    var host: String
    var port: UInt16
    var kind: SavedInterfaceKind = .tcp

    /// IFAC segment credentials, matching a config file's `network_name` and `passphrase`.
    ///
    /// An interface on an IFAC-protected segment without them comes up, reports Up, and passes
    /// nothing: every frame it sends is unflagged and dropped by the peer, and every frame it
    /// receives is flagged and dropped locally. RetiOS builds its interfaces in code rather
    /// than from a config file, so `bugs/015`'s fix in `synthesizeInterfaces` does not reach
    /// them—these carry the same two values to the same entry point.
    var networkName: String?
    var passphrase: String?

    /// The block's `gravity`, `destination_cost` and `pr_cost` (`Reticulum.py:1071-1087`).
    /// `nil` leaves the library default: `default_gravity`, and no per-interface cost.
    var gravity: Int?
    var destinationCost: Double?
    var prCost: Double?

    init(
      name: String, host: String, port: UInt16, kind: SavedInterfaceKind = .tcp,
      networkName: String? = nil, passphrase: String? = nil,
      gravity: Int? = nil, destinationCost: Double? = nil, prCost: Double? = nil
    ) {
      self.name = name
      self.host = host
      self.port = port
      self.kind = kind
      self.networkName = networkName
      self.passphrase = passphrase
      self.gravity = gravity
      self.destinationCost = destinationCost
      self.prCost = prCost
    }

    enum CodingKeys: String, CodingKey {
      case name, host, port, kind, networkName, passphrase, gravity, destinationCost, prCost
    }
    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decode(String.self, forKey: .name)
      host = try c.decode(String.self, forKey: .host)
      port = try c.decode(UInt16.self, forKey: .port)
      kind = try c.decodeIfPresent(SavedInterfaceKind.self, forKey: .kind) ?? .tcp
      // Absent in interfaces saved before this release—decoded as nil, which is "no IFAC".
      networkName = try c.decodeIfPresent(String.self, forKey: .networkName)
      passphrase = try c.decodeIfPresent(String.self, forKey: .passphrase)
      gravity = try c.decodeIfPresent(Int.self, forKey: .gravity)
      destinationCost = try c.decodeIfPresent(Double.self, forKey: .destinationCost)
      prCost = try c.decodeIfPresent(Double.self, forKey: .prCost)
    }

    /// The saved keys as a config block, so they're applied through the same entry point
    /// `Reticulum.synthesizeInterfaces` uses rather than by a second derivation here.
    var configBlock: ReticulumConfig.InterfaceConfig {
      var parameters: [String: String] = [:]
      if let networkName, !networkName.isEmpty { parameters["network_name"] = networkName }
      if let passphrase, !passphrase.isEmpty { parameters["passphrase"] = passphrase }
      if let gravity { parameters["gravity"] = String(gravity) }
      if let destinationCost { parameters["destination_cost"] = String(destinationCost) }
      if let prCost { parameters["pr_cost"] = String(prCost) }
      return ReticulumConfig.InterfaceConfig(
        name: name,
        type: kind == .backbone
          ? "BackboneInterface"
          : "TCPClientInterface",
        enabled: true,
        parameters: parameters)
    }
  }

  /// Configuration for an I2P interface that survives app restarts.
  /// `Equatable` so `saveI2PConfig(_:)` can tell a real edit from a re-save.
  struct SavedI2PConfig: Codable, Equatable {
    var name: String
    /// The b32 addresses of peers, such as `abc123…xyz.b32.i2p`.
    var peers: [String]
    var connectable: Bool

    init(name: String = "I2P", peers: [String] = [], connectable: Bool = false) {
      self.name = name
      self.peers = peers
      self.connectable = connectable
    }
  }

  /// Editable Yggdrasil node preferences that survive app restarts.
  ///
  /// The node's
  /// private key + full engine config live in the VPN profile (secure, not
  /// UserDefaults); this record only carries the UI-editable settings and the
  /// on/off flag. See `YggdrasilConfig` / `YggdrasilVPNManager`.
  struct SavedYggdrasilConfig: Codable {
    /// Whether the Yggdrasil node (system VPN packet tunnel) should run.
    var enabled: Bool
    /// Peer URIs to dial, for example, "tls://host:port", "quic://host:port".
    var peers: [String]
    /// Optional node name advertised over the mesh.
    var nodeName: String
    /// LAN peer discovery over IPv6 multicast (needs the multicast entitlement).
    var multicastEnabled: Bool

    init(
      enabled: Bool = false, peers: [String] = [],
      nodeName: String = "", multicastEnabled: Bool = false
    ) {
      self.enabled = enabled
      self.peers = peers
      self.nodeName = nodeName
      self.multicastEnabled = multicastEnabled
    }
  }

  /// All user-added interfaces restored on next launch.
  private(set) var savedInterfaces: [SavedInterface] = []
  /// Saved I2P configuration (one I2PInterface, multiple peers).
  private(set) var savedI2PConfig: SavedI2PConfig?
  /// `true` when the saved I2P config no longer matches what is running, and
  /// only a relaunch can reconcile them.
  ///
  /// See `saveI2PConfig(_:)` for why the
  /// interface can't just be restarted in place. Never persisted: a launch
  /// applies whatever is saved, so it is false by construction at startup.
  private(set) var i2pRestartRequired = false
  /// Saved Yggdrasil node preferences (system-VPN packet tunnel).
  private(set) var savedYggdrasilConfig: SavedYggdrasilConfig?
  /// Whether the shared instance runs in the packet tunnel (RI-09).
  ///
  /// It keeps Reticulum running with the app closed. Separate from Yggdrasil: the two share
  /// the one tunnel.
  private(set) var backgroundNodeEnabled = UserDefaults.standard.bool(
    forKey: StackController.backgroundNodeKey)
  /// The tunnel's status as the Yggdrasil node's: a tunnel up only for the background node
  /// isn't a running Yggdrasil node.
  var yggdrasilStatus: YggdrasilVPNManager.Status {
    savedYggdrasilConfig?.enabled == true ? yggdrasilVPN.status : .disconnected
  }
  /// Drives the Yggdrasil packet-tunnel extension and exposes live node status.
  ///
  /// Observe this directly for address / peer updates.
  let yggdrasilVPN = YggdrasilVPNManager()

  /// Bumped whenever `transport.interfaces` is mutated behind SwiftUI's back.
  ///
  /// `Transport` is not observable, so a view listing the live interfaces has
  /// nothing to depend on. Under `ObservableObject` this was a blanket
  /// `objectWillChange.send()`, which worked precisely *because* it was a
  /// firehose—it invalidated every observer regardless of what they read.
  /// `@Observable` has no equivalent: observers are notified only for the
  /// properties they actually touched. So the dependency has to be explicit—`InterfacesView`
  /// reads this counter alongside `transport.interfaces`.
  private(set) var interfacesRevision: Int = 0

  /// Where the saved interface and I2P lists persist; tests substitute a suite.
  var defaults: UserDefaults = .standard

  nonisolated private static let savedInterfacesKey = "savedTCPInterfaces"
  private static let savedI2PConfigKey = "savedI2PConfig"
  private static let savedYggdrasilConfigKey = "savedYggdrasilConfig"
  private static let backgroundNodeKey = "backgroundNodeEnabled"
  private static let propagationNodeKey = "propagationNodeHash"
  nonisolated private static let networkSettingsKey = "networkSettings"
  nonisolated static let rpcKeyService = "dev.sprell.retios.rpckey"

  // MARK: - Network settings

  /// What a Python config file sets in `[reticulum]` (`default_gravity`) and `[stamps]`, and
  /// the LXMF delivery `stamp_value` (`NomadNetworkApp.py:874-877`).
  ///
  /// `nil` and `false` leave the library default. Applied when the stack starts.
  struct NetworkSettings: Codable, Equatable {
    var defaultGravity: Int?
    var destinationCost: Double?
    var destinationValue: Double?
    var prCost: Double?
    var prValue: Double?
    var lrCost: Double?
    var lrStampTimeout: Double?
    var prStampTimeout: Double?
    var deliveryStampValue: Double?
    /// The daemon's `rpc_key`, as typed.
    ///
    /// Only the Mac app has a field for it.
    var rpcKey: String?

    /// `rpcKey` as bytes, or `nil` when it's blank or isn't hex.
    var rpcKeyData: Data? {
      let hex = rpcKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return hex.isEmpty ? nil : Data(hexString: hex)
    }

    /// Applies the settings to `stack` before any interface or destination exists.
    ///
    /// As `Reticulum.py:535-578` reads `[stamps]`: costs clamp to `STAMP_COST_CAP` and `lr_cost`
    /// to `LINK_COST_CAP`, and timeouts are at least 20 ms. `enforce_stamps` and
    /// `always_stamp_lrs` have no setting: RNS 1.6.2 turns both on and they only turn on.
    func apply(to stack: Reticulum) {
      if let defaultGravity { Reticulum.storedDefaultGravity = defaultGravity }
      let cap = Double(Transport.stampCostCap)
      func clamp(_ v: Double?, _ upper: Double) -> Double? { v.map { max(0, min($0, upper)) } }
      var stamps = stack.transport.stamps
      if let v = clamp(destinationCost, cap) { stamps.destinationCost = v }
      if let v = clamp(destinationValue, cap) { stamps.destinationValue = v }
      if let v = clamp(prCost, cap) { stamps.prCost = v }
      if let v = clamp(prValue, cap) { stamps.prValue = v }
      if let v = clamp(lrCost, Double(Transport.linkCostCap)) { stamps.lrCost = v }
      if let v = lrStampTimeout { stamps.linkStampTimeout = max(0.020, v) }
      if let v = prStampTimeout { stamps.prStampTimeout = max(0.020, v) }
      stack.transport.stamps = stamps
      // RetiOS keeps a node directory and joins RRC hubs, so it wants both types as
      // NomadNet's host app does at start (`NomadNetworkApp.py:109-111`).
      for type in ["nomadnetwork.node", "rrc.hub"] { _ = stack.wantsDestinationType(type) }
    }
  }

  /// Saved network settings, applied at the next stack start.
  var networkSettings: NetworkSettings = StackController.loadNetworkSettings(from: .standard) {
    didSet { Self.persistNetworkSettings(networkSettings, to: defaults) }
  }

  nonisolated static func loadNetworkSettings(
    from defaults: UserDefaults, rpcKeyService: String = rpcKeyService
  ) -> NetworkSettings {
    guard let data = defaults.data(forKey: networkSettingsKey),
      var settings = try? JSONDecoder().decode(NetworkSettings.self, from: data)
    else { return NetworkSettings() }
    if settings.rpcKey == nil {
      settings.rpcKey = IfacPassphraseStore.read("rpc_key", service: rpcKeyService)
    }
    return settings
  }

  /// Writes the settings with `rpcKey` in the Keychain, or in the JSON if the Keychain refuses it.
  nonisolated static func persistNetworkSettings(
    _ settings: NetworkSettings, to defaults: UserDefaults, rpcKeyService: String = rpcKeyService
  ) {
    var settings = settings
    if IfacPassphraseStore.write(settings.rpcKey, for: "rpc_key", service: rpcKeyService) {
      settings.rpcKey = nil
    }
    if let data = try? JSONEncoder().encode(settings) {
      defaults.set(data, forKey: networkSettingsKey)
    }
  }

  // MARK: - Stack state

  private(set) var isRunning = false
  /// Guards `bringUp` against re-entry (a second scene/window, or an
  /// interleaving at an `await`) starting a duplicate stack over this one.
  @ObservationIgnored private var isBringingUp = false
  /// Callers of `bringUp` that arrived while another bring-up was in progress.
  @ObservationIgnored private var bringUpWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var identity: Identity?
  private(set) var lxmfRouter: LXMRouter?
  /// True when an external rnsd was joined rather than an embedded stack started.
  private(set) var isClientMode = false
  /// Hex string of the configured LXMF outbound propagation node, if any.
  private(set) var propagationNodeHash: String?
  /// Live state of an inbound propagation-node sync (mirrors the router's
  /// state machine; polled while a sync runs since LXMRouter is not observable).
  private(set) var propagationSyncState: PropagationTransferState = .idle
  /// 0.0–1.0 progress of the current propagation sync.
  private(set) var propagationSyncProgress: Double = 0
  @ObservationIgnored private var syncPollTask: Task<Void, Never>?
  /// 16-byte hash of the local lxmf.delivery destination (available after bringUp).
  private(set) var lxmfDeliveryHash: Data?
  /// Whether the local LXMF delivery address is actively announced to the mesh.
  private(set) var lxmfAnnounceEnabled: Bool = {
    UserDefaults.standard.object(forKey: "lxmfAnnounceEnabled") as? Bool ?? true
  }()
  /// When the LXMF delivery address last went out, kept across launches.
  private(set) var lastLXMFAnnounce: Date? =
    UserDefaults.standard.object(forKey: "lastLXMFAnnounce") as? Date
  {
    didSet { UserDefaults.standard.set(lastLXMFAnnounce, forKey: "lastLXMFAnnounce") }
  }

  private(set) var reticulum: Reticulum?
  private(set) var transport: Transport?

  /// Human-readable name for this node, included in LXMF announces.
  ///
  /// Peers see this name instead of a raw hash in their peer lists.
  private(set) var nodeDisplayName: String = {
    UserDefaults.standard.string(forKey: "nodeDisplayName") ?? ""
  }()

  @ObservationIgnored private var peerAnnounceHandler: LXMFPeerAnnounceHandler?
  /// Coalesces inbound LXMF messages into batched SwiftData writes.
  ///
  /// Held so it
  /// outlives `bringUp`—the router's callback captures it.
  @ObservationIgnored private var messageIngest: LXMFMessageIngest?
  /// Where imports from the background node are written.
  @ObservationIgnored private var modelContainer: ModelContainer?
  /// Whether the Darwin observer for the background node's writes is registered.
  @ObservationIgnored private var messagingObserver: Bool?
  @ObservationIgnored private var notificationManager: NotificationManager?
  private static let lxmfAnnounceKey = "lxmfAnnounceEnabled"
  private static let nodeDisplayNameKey = "nodeDisplayName"

  /// UI-test hook (DEBUG-only, never compiled into Release): bring the stack
  /// up with **no interfaces registered**, so the app renders at full fidelity
  ///—real identity, real router, real screens—while touching nothing on
  /// the network.
  ///
  /// XCUITest relaunches the app for every test method. Without this, each
  /// method re-joined AutoInterface's multicast group, redialled every saved
  /// TCP/Backbone gateway, respawned the i2pd daemon and re-armed the
  /// Yggdrasil VPN profile, then had all of it killed abruptly when the test
  /// ended. That churn is disruptive to a real mesh the developer's machine
  /// is part of, and it makes the tests slow and dependent on the network
  /// being in a particular state. No interfaces means nothing reaches the
  /// wire, which is exactly what a launch/reachability/appearance test wants.
  ///
  /// Set via `app.launchArguments += ["-stackOffline", "YES"]`—the argument
  /// domain outranks persisted defaults, so it needs no test-only UI.
  static var isOfflineUITestRun: Bool {
    #if DEBUG
    return UserDefaults.standard.bool(forKey: "stackOffline")
    #else
    return false
    #endif
  }

  /// Moves the stack directory from `old` to `new` once, returning whichever
  /// holds it afterwards.
  ///
  /// The directory carries the private key, so a failed move keeps using `old`:
  /// starting fresh in `new` would silently give the user a new address.
  nonisolated static func migrateStorage(from old: URL, to new: URL) -> URL {
    let fm = FileManager.default
    guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return new }
    do {
      try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.moveItem(at: old, to: new)
      return new
    } catch {
      Reticulum.log(
        "StackController: could not move \(old.path) to \(new.path), staying put: \(error)",
        level: .error)
      return old
    }
  }

  func bringUp(modelContext: ModelContext, notificationManager: NotificationManager? = nil) async {
    // Idempotent: never start a second stack over a running (or still
    // starting) one. @MainActor makes this check-and-set race-free.
    guard !isRunning else { return }
    // A second caller returns once the first finishes, so it sees `transport` set.
    guard !isBringingUp else {
      return await withCheckedContinuation { bringUpWaiters.append($0) }
    }
    isBringingUp = true
    defer {
      isBringingUp = false
      for waiter in bringUpWaiters { waiter.resume() }
      bringUpWaiters.removeAll()
    }

    self.notificationManager = notificationManager
    let documentsStorage = URL.documentsDirectory.appending(
      path: "reticulum", directoryHint: .isDirectory)
    #if os(macOS)
    // Unsandboxed, Documents is the user's real (often iCloud-synced) folder.
    let storage = Self.migrateStorage(
      from: documentsStorage,
      to: URL.applicationSupportDirectory
        .appending(
          path: Bundle.main.bundleIdentifier ?? "dev.sprell.retios", directoryHint: .isDirectory
        )
        .appending(path: "reticulum", directoryHint: .isDirectory))
    #else
    let storage = documentsStorage
    #endif
    try? FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    storageURL = storage
    Self.applyStagedIdentity(storage: storage)

    // Enable wire-compatible bz2 compression for Resource transfers. Without
    // this, `Resource.compressor` stays `NoCompressor`, whose `decompress`
    // returns nil—so any COMPRESSED resource sent by a Python peer (large
    // NomadNet pages, large LXMF messages, RRC resources—all of which
    // Python bz2-compresses) fails to assemble ("decompression failed"),
    // tearing down the link ("Link closed before the page loaded"). Small
    // single-packet responses are unaffected, which masked this. Set once,
    // before any resource activity; idempotent across bring-up retries.
    Resource.compressor = BZip2Compressor()

    let offline = StackController.isOfflineUITestRun
    #if os(macOS)
    let useDaemon = offline ? false : await StackController.probeLocalDaemon()
    let socketPath: String? = nil
    let rpcKey = networkSettings.rpcKeyData
    #else
    let useDaemon = false
    let socketPath = offline ? nil : await backgroundNodeSocket()
    let rpcKey =
      socketPath == nil
      ? nil : SharedInstance.container.flatMap { try? SharedInstance.rpcKey(in: $0) }
    #endif

    let stack = Self.makeStack(storage: storage, socketPath: socketPath, rpcKey: rpcKey)
    var clientInterface: LocalInterface?
    do {
      if useDaemon || socketPath != nil {
        clientInterface = try StackController.attachToSharedInstance(stack, socketPath: socketPath)
      }
      try stack.start()
      networkSettings.apply(to: stack)

      // Acquire the identity up front—before registering any interfaces
      // or starting the Yggdrasil tunnel. A failure here (for example, a corrupt
      // on-disk identity file) would otherwise jump to `catch` with the
      // AutoInterface / saved gateways / I2P daemon / VPN already running
      // and no handle to stop them, leaving the app wedged at "Starting…".
      let id = try stack.loadOrCreateIdentity()

      if offline {
        Reticulum.log(
          "StackController: offline UI-test run — no interfaces will be registered",
          level: .notice)
      }

      if offline {
        isClientMode = false
      } else if let localIf = clientInterface {
        stack.transport.register(interface: localIf)
        isClientMode = true
        inBackgroundNode = socketPath != nil
        Reticulum.log(
          "StackController: connected to existing rnsd via LocalInterface", level: .notice)
      } else {
        #if canImport(Darwin)
        let autoIf = AutoInterface(name: "AutoInterface")
        stack.transport.register(interface: autoIf)
        try autoIf.start()
        #endif
        isClientMode = false
        Reticulum.log(
          "StackController: started embedded Reticulum with AutoInterface", level: .notice)
      }

      if !offline {
        // Restore user-added client interfaces from previous sessions.
        loadSavedInterfaces()
        #if DEBUG
        // Integration-test hook (DEBUG-only, never compiled into Release):
        // reticulum_integration's `make mobile-verify` launches the app with
        // RETIOS_INTEROP_TCP=host:port so the stack dials a Python RNS
        // TCPServer running on the host, proving Python↔mobile reachability.
        seedInteropInterfaceFromEnvironment()
        #endif
        var restored: [any Interface] = []
        for saved in savedInterfaces where !inBackgroundNode {
          let iface = Self.makeInterface(for: saved)
          stack.transport.register(interface: iface)
          restored.append(iface)
          Reticulum.log("StackController: restored saved interface '\(saved.name)'", level: .notice)
        }
        // Each `start()` waits for its initial dial, up to five seconds for a peer that never
        // answers, so run them together on GCD: blocking the concurrency pool's threads would
        // stall every other task. Awaiting keeps the delivery announce below from going out
        // before the gateways can carry it.
        let gateways = restored
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
          DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.concurrentPerform(iterations: gateways.count) {
              try? gateways[$0].start()
            }
            done.resume()
          }
        }

        // Restore I2P configuration—requires CI2PD.xcframework.
        // After running build_ci2pd_ios.sh the guard below is extended to include iOS.
        loadSavedI2PConfig()
        #if os(macOS) || os(iOS)
        if let i2pConfig = savedI2PConfig, !i2pConfig.peers.isEmpty {
          let daemon = I2PDaemon()
          let dataDir = storage.appending(path: "i2pd", directoryHint: .isDirectory)
          let i2pIface = I2PInterface(
            name: i2pConfig.name,
            daemon: daemon,
            dataDirectory: dataDir,
            connectable: i2pConfig.connectable,
            peers: i2pConfig.peers)
          stack.transport.register(interface: i2pIface)
          // Not `try?`: starting the daemon can now fail for a reason
          // worth reading—i2pd's globals are process-wide and can't be
          // re-initialised once shut down—and a silent failure here
          // looks exactly like a peer that won't connect.
          do {
            try i2pIface.start()
            Reticulum.log(
              "StackController: restored I2P interface '\(i2pConfig.name)' with \(i2pConfig.peers.count) peer(s)",
              level: .notice)
          } catch {
            stack.transport.deregister(interface: i2pIface)
            Reticulum.log(
              "StackController: I2P interface '\(i2pConfig.name)' failed to start: \(error)",
              level: .error)
          }
        }
        #endif

        // Restore the Yggdrasil node (system-VPN packet tunnel). The engine
        // runs in the YggdrasilTunnel extension; this step discovers any existing
        // VPN profile and (re)start it if the user left it enabled. Once the
        // tunnel is up the device carries a real Yggdrasil IPv6, and Reticulum
        // rides over it via ordinary TCP/Backbone interfaces pointed at
        // Yggdrasil addresses (the "Add Yggdrasil Peer" flow)—wire-compatible
        // with Python RNS-over-Yggdrasil nodes.
        #if os(macOS) || os(iOS)
        loadSavedYggdrasilConfig()
        await yggdrasilVPN.refreshManager()
        if !wantsTunnel {
          // The background node was switched off while this app ran through it.
          if yggdrasilVPN.status.isActive { yggdrasilVPN.stopTunnel() }
        } else if !yggdrasilVPN.status.isActive {
          await startTunnel()
          Reticulum.log(
            "StackController: (re)started the tunnel (Yggdrasil "
              + "\(savedYggdrasilConfig?.enabled == true), background node "
              + "\(backgroundNodeEnabled))",
            level: .notice)
        }
        #endif
      }  // !offline

      // In the App Group on iOS, so the background node's router keeps the ratchets peers
      // already hold (RI-09 phase 2).
      let lxmfPath = Self.lxmfStorage(default: storage.appendingPathComponent("lxmf")).path
      try? FileManager.default.createDirectory(atPath: lxmfPath, withIntermediateDirectories: true)
      if let saved = UserDefaults.standard.string(forKey: Self.propagationNodeKey),
        Data(hexString: saved) != nil
      {
        propagationNodeHash = saved
      }

      // Through the background node, its router owns the delivery destination and this app
      // runs none: two can't register one destination.
      let router: LXMRouter? = inBackgroundNode ? nil : LXMRouter(transport: stack.transport)
      if let router {
        router.storagePath = lxmfPath
        router.messagePath = lxmfPath
        let nameForAnnounce = nodeDisplayName.isEmpty ? nil : nodeDisplayName
        if let delivery = try? router.register(
          identity: id, transport: stack.transport,
          displayName: nameForAnnounce, stampValue: networkSettings.deliveryStampValue)
        {
          lxmfDeliveryHash = delivery.hash
          if lxmfAnnounceEnabled, !offline {
            sendLXMFAnnounce(via: router)
          }
        }
        router.setOutboundPropagationNode(propagationNodeHash.flatMap { Data(hexString: $0) })
      } else {
        lxmfDeliveryHash = Destination.hash(identity: id, appName: "lxmf", aspects: ["delivery"])
      }

      // Wire inbound message receipt → coalesced SwiftData insert.
      //
      // The router delivers one callback per message from a transport
      // background thread, and a propagation-node sync replays the whole
      // offline backlog back-to-back. Writing (and saving) per message on
      // the main context re-ran every on-screen @Query per message, which
      // is what hung the UI during the sync that runs on every launch.
      // LXMFMessageIngest buffers off-actor and writes one batch per
      // window, mirroring LXMFPeerAnnounceHandler.
      let myHex = id.hash.hexString
      // The background node posts its own banners for what it receives.
      let ingest = LXMFMessageIngest(
        container: modelContext.container,
        myHash: myHex,
        notificationManager: router == nil ? nil : notificationManager)
      self.messageIngest = ingest
      self.modelContainer = modelContext.container
      router?.onMessageReceived = { message in
        ingest.enqueue(message)
      }

      // Register peer announce handler so the Peers tab fills in.
      // It coalesces announce bursts into a single batched save per second,
      // so heavy mesh traffic can't starve the UI / keyboard.
      let peerHandler = LXMFPeerAnnounceHandler(container: modelContext.container)
      stack.transport.register(announceHandler: peerHandler)
      self.peerAnnounceHandler = peerHandler

      self.identity = id
      self.lxmfRouter = router
      self.transport = stack.transport
      self.reticulum = stack
      self.isRunning = true
      // The background node announces on its own schedule.
      if !offline, router != nil { startAnnounceTimer() }
      if router == nil {
        attachMessaging(identity: id)
      } else {
        // Back on the app's own router: collect what the node received before it stopped, and
        // take the identity copy out of the shared container.
        importFromBackgroundNode()
        if let container = SharedInstance.container {
          try? FileManager.default.removeItem(
            at: BackgroundMessaging.paths(in: container).identity)
        }
      }

      #if DEBUG
      // Interop-test hook: when launched by `make mobile-verify`
      // (RETIOS_INTEROP_TCP set), re-announce LXMF a few times after
      // bring-up so the Python oracle reliably catches an announce once
      // the seeded TCP link finishes connecting—the single startup
      // announce above can race the link coming up. DEBUG-only, env-gated.
      if ProcessInfo.processInfo.environment["RETIOS_INTEROP_TCP"] != nil {
        Task { @MainActor [weak self] in
          for _ in 0..<20 where !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.announceLXMFNow()
          }
        }
      }
      #endif
    } catch {
      Reticulum.log("StackController.bringUp failed: \(error)", level: .error)
      self.isRunning = false
      // Stop anything that started before the failure so interfaces and
      // the RNS instance don't leak, and a later retry can start clean.
      clientInterface?.stop()
      stack.stop()
    }
  }

  /// The app's stack, which calls the shared instance with `rpcKey`.
  ///
  /// The calls go to `socketPath`, or to the TCP port without one. A `nil` key derives one from
  /// the app's own identity.
  nonisolated static func makeStack(storage: URL, socketPath: String?, rpcKey: Data?)
    -> Reticulum
  {
    Reticulum.rpcKey = rpcKey
    var configuration = Reticulum.Configuration(storagePath: storage)
    configuration.localSocketPath = socketPath
    return Reticulum(configuration: configuration)
  }

  /// Connects to a shared instance and takes the client role before `stack.start()`.
  ///
  /// Python decides the role in `__start_local_interface` (`Reticulum.py:399-458`) before
  /// `Transport.start` (`:353`), and `InstanceConnection.attach` does the same, so `start()`
  /// disables transport and skips the table restores. Register the interface after `start()`.
  nonisolated static func attachToSharedInstance(
    _ stack: Reticulum, port: UInt16 = 37428, socketPath: String? = nil
  ) throws -> LocalInterface {
    let localInterface = LocalInterface(port: port, socketPath: socketPath)
    try localInterface.start()
    stack.transport.isConnectedToSharedInstance = true
    return localInterface
  }

  // MARK: - Interface persistence

  /// Persist a user-added client interface so it is restored next launch.
  func saveInterface(
    name: String, host: String, port: UInt16, kind: SavedInterfaceKind = .tcp,
    networkName: String? = nil, passphrase: String? = nil
  ) {
    save(
      SavedInterface(
        name: name, host: host, port: port, kind: kind,
        networkName: networkName, passphrase: passphrase))
  }

  private func save(_ saved: SavedInterface) {
    // Single assignment avoids two separate objectWillChange notifications.
    var updated = savedInterfaces
    updated.removeAll { $0.name == saved.name }
    updated.append(saved)
    savedInterfaces = updated
    persistSavedInterfaces()
  }

  /// Builds a saved interface with its whole config block applied, before it's registered
  /// or started.
  ///
  /// Before the first frame, matching `Reticulum.py:975`: an IFAC key installed later lets this
  /// interface's opening announce go out unprotected, and the peer drops it (`bugs/015`).
  nonisolated static func makeInterface(for saved: SavedInterface) -> any Interface {
    let iface: any Interface
    switch saved.kind {
    case .tcp, .yggdrasil:
      iface = TCPClientInterface(name: saved.name, host: saved.host, port: saved.port)
    case .backbone:
      iface = BackboneInterface(name: saved.name, host: saved.host, port: saved.port)
    }
    Reticulum.applyInterfaceConfiguration(to: iface, from: saved.configBlock)
    return iface
  }

  /// Register and start a client interface of the given kind immediately,
  /// then persist it for restoration on next launch.
  ///
  /// Used by both the
  /// manual "Add TCP Gateway" sheet and the public-directory quick-add.
  func addAndSaveInterface(
    name: String, host: String, port: UInt16, kind: SavedInterfaceKind,
    networkName: String? = nil, passphrase: String? = nil,
    gravity: Int? = nil, destinationCost: Double? = nil, prCost: Double? = nil
  ) throws {
    guard let transport else {
      throw StackError.notRunning
    }
    // Saving replaces by name, and removal finds the first live match, so a
    // second "TCP Gateway" would replace the first one's saved entry.
    guard !transport.interfaces.contains(where: { $0.name == name }),
      !savedInterfaces.contains(where: { $0.name == name })
    else {
      throw StackError.duplicateName(name)
    }
    // Strip square brackets from IPv6 literals (for example, "[2001:db8::1]" → "2001:db8::1").
    let normalizedHost = Self.normalizeHost(host)
    let saved = SavedInterface(
      name: name, host: normalizedHost, port: port, kind: kind,
      networkName: networkName, passphrase: passphrase,
      gravity: gravity, destinationCost: destinationCost, prCost: prCost)
    save(saved)
    startSaved(saved)
  }

  /// Replace the saved interface `name` with `edited`, which may change its type, address,
  /// name or credentials, and restart it when the stack runs.
  ///
  /// A name another interface holds is refused before anything changes.
  func updateInterface(named name: String, to edited: SavedInterface) throws {
    if edited.name != name,
      savedInterfaces.contains(where: { $0.name == edited.name })
        || transport?.interfaces.contains(where: { $0.name == edited.name }) == true
    {
      throw StackError.duplicateName(edited.name)
    }
    removeInterface(named: name)
    var saved = edited
    saved.host = Self.normalizeHost(edited.host)
    save(saved)
    startSaved(saved)
  }

  /// Builds, registers and starts a saved interface on the running stack, if there is one.
  private func startSaved(_ saved: SavedInterface) {
    // The background node runs it, after the tunnel restarts.
    guard let transport, !inBackgroundNode else { return }
    let iface = Self.makeInterface(for: saved)
    transport.register(interface: iface)
    interfacesRevision &+= 1
    // `start()` never throws for these kinds and waits for the initial dial.
    DispatchQueue.global(qos: .userInitiated).async { try? iface.start() }
  }

  /// Strip RFC 2732 square brackets from IPv6 address literals.
  static func normalizeHost(_ host: String) -> String {
    var h = host.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("[") && h.hasSuffix("]") {
      h = String(h.dropFirst().dropLast())
    }
    return h
  }

  // MARK: - I2P interface persistence

  /// Save (or replace) the I2P configuration.
  ///
  /// Takes effect at the next launch.
  ///
  /// The absence of a live restart here is deliberate, not an oversight: i2pd's
  /// router is a set of process-global singletons, and `C_TerminateI2P`—which
  /// stopping the interface has to call—leaves them unusable for the rest of
  /// the process (`I2PDaemon` documents the constraint and now refuses the
  /// re-init outright rather than corrupting them). So a swap in place could
  /// only ever tear the old daemon down and fail to bring a new one up.
  /// `i2pRestartRequired` exists so the UI can say that plainly instead of the
  /// user watching an edit apparently do nothing.
  func saveI2PConfig(_ config: SavedI2PConfig) {
    let changed = config != savedI2PConfig
    savedI2PConfig = config
    if let data = try? JSONEncoder().encode(config) {
      defaults.set(data, forKey: Self.savedI2PConfigKey)
    }
    // Only nag when the edit really is stranded. Before bring-up there is
    // nothing to reconcile—`bringUp()` reads the saved config on its way
    // past—and re-saving identical settings changes nothing either way.
    if changed && isRunning {
      i2pRestartRequired = true
    }
  }

  /// Remove the persisted I2P config and halt the running I2P interface (if any).
  ///
  /// Halting it terminates the embedded i2pd for the lifetime of the process
  /// (see `saveI2PConfig(_:)`), so I2P stays gone until relaunch even if a new
  /// config is added afterwards—`saveI2PConfig(_:)` flags that case.
  func removeI2PConfig() {
    let ifaceName = savedI2PConfig?.name ?? "I2P"
    savedI2PConfig = nil
    defaults.removeObject(forKey: Self.savedI2PConfigKey)
    i2pRestartRequired = false

    // Deliberately not `deregisterLiveInterface(named:)`, which stops the
    // interface inline. Stopping this one shuts down the embedded i2pd—joining
    // its router threads and flushing its netDb—which is far too
    // slow to run while the user is looking at the list. Deregister first so
    // the row disappears and Transport stops routing to it, then let the
    // shutdown finish in the background.
    guard let transport,
      let iface = transport.interfaces.first(where: { $0.name == ifaceName })
    else { return }
    transport.deregister(interface: iface)
    interfacesRevision &+= 1
    DispatchQueue.global(qos: .userInitiated).async { iface.stop() }
  }

  private func loadSavedI2PConfig() {
    guard let data = defaults.data(forKey: Self.savedI2PConfigKey),
      let config = try? JSONDecoder().decode(SavedI2PConfig.self, from: data)
    else { return }
    savedI2PConfig = config
  }

  // MARK: - Yggdrasil node persistence

  /// Save the Yggdrasil node preferences and (re)start or stop the tunnel to
  /// match.
  ///
  /// Starting reuses the node's existing key from the VPN profile if one
  /// exists, so the node keeps its identity/address across edits and restarts.
  func saveYggdrasilConfig(_ config: SavedYggdrasilConfig) async {
    savedYggdrasilConfig = config
    if let data = try? JSONEncoder().encode(config) {
      UserDefaults.standard.set(data, forKey: Self.savedYggdrasilConfigKey)
    }
    await applyTunnel()
  }

  /// Turn the background node on or off, and start, restart or stop the tunnel to match.
  ///
  /// The app switches to or from attaching through the node the next time it opens. Until
  /// then, a node this app runs through keeps running, or the app would lose the network.
  func setBackgroundNode(enabled: Bool) async {
    backgroundNodeEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: Self.backgroundNodeKey)
    if inBackgroundNode && !enabled { return }
    await applyTunnel()
  }

  private var wantsTunnel: Bool { savedYggdrasilConfig?.enabled == true || backgroundNodeEnabled }

  /// Runs the tunnel while Yggdrasil or the background node wants it.
  private func applyTunnel() async {
    if wantsTunnel || inBackgroundNode {
      await startTunnel()
    } else {
      yggdrasilVPN.stopTunnel()
    }
  }

  /// Remove the persisted Yggdrasil preferences and delete the VPN profile
  /// (which also discards the node key).
  func removeYggdrasilConfig() async {
    savedYggdrasilConfig = nil
    UserDefaults.standard.removeObject(forKey: Self.savedYggdrasilConfigKey)
    await yggdrasilVPN.removeTunnel()
    await applyTunnel()
  }

  private func loadSavedYggdrasilConfig() {
    guard let data = UserDefaults.standard.data(forKey: Self.savedYggdrasilConfigKey),
      let config = try? JSONDecoder().decode(SavedYggdrasilConfig.self, from: data)
    else { return }
    savedYggdrasilConfig = config
  }

  /// Build the engine config from the saved preferences (preserving the
  /// existing node key when a profile already exists) and start the tunnel.
  private func startTunnel() async {
    let saved = savedYggdrasilConfig ?? SavedYggdrasilConfig()

    // Make sure NetworkExtension has actually been queried before deciding
    // whether a profile (and thus a persisted node key) already exists.
    if !yggdrasilVPN.didLoadManagers {
      await yggdrasilVPN.refreshManager()
    }

    let config: YggdrasilConfig
    if let existing = yggdrasilVPN.loadSavedConfig() {
      // A profile exists and its config is readable—reuse it so the node
      // keeps its identity / IPv6 address across restarts.
      config = existing
    } else if yggdrasilVPN.didLoadManagers && !yggdrasilVPN.isConfigured {
      // NE answered and there is genuinely no profile: this
      // is a true first run, so mint a fresh key.
      config = YggdrasilConfig(multicastEnabled: saved.multicastEnabled)
    } else {
      // Either NE couldn't be queried, or a profile exists but its config
      // is unreadable. Do NOT generate a new key—that would silently
      // change the node's identity/address and break peers keyed to it.
      // Fail closed and surface the error instead.
      let detail = yggdrasilVPN.lastError.map { " (\($0))" } ?? ""
      Reticulum.log(
        "StackController: Yggdrasil profile unreadable — not regenerating node key\(detail)",
        level: .error)
      return
    }

    config.peers = saved.peers
    config.nodeName = saved.nodeName.isEmpty ? nil : saved.nodeName
    config.setMulticastEnabled(saved.multicastEnabled)
    await yggdrasilVPN.startTunnel(
      with: config, yggdrasil: saved.enabled,
      sharedInstance: backgroundNodeEnabled || inBackgroundNode,
      // A node the app won't attach through runs nothing, so the two never both dial the
      // same gateway.
      interfaces: Self.backgroundNodeCarries(
        savedInterfaces, i2pPeers: savedI2PConfig?.peers.count ?? 0)
        ? Self.backgroundNodeInterfaces(savedInterfaces) : [])
  }

  // MARK: - Background node (RI-09)

  /// Whether this app reaches the network through the background node's socket.
  ///
  /// When it does, the node runs the interfaces this app would. Decided at launch.
  private(set) var inBackgroundNode = false

  /// Restarts the tunnel once after a burst of interface edits, so the node runs the new set.
  @ObservationIgnored private var tunnelRestart: Task<Void, Never>?

  /// What the background node runs: every saved gateway its own sockets can reach.
  ///
  /// shortcut: no AutoInterface, whose beacons iOS drops without the multicast entitlement while
  /// they wake the phone every 1.6 s; add it back when `YggdrasilTunnel.entitlements` has it.
  nonisolated static func backgroundNodeInterfaces(_ saved: [SavedInterface])
    -> [ReticulumConfig.InterfaceConfig]
  {
    saved.filter { $0.kind != .yggdrasil }.map { saved in
      var block = saved.configBlock
      block.parameters["target_host"] = saved.host
      block.parameters["target_port"] = String(saved.port)
      return block
    }
  }

  /// Whether the background node carries every interface the app would run.
  ///
  /// The extension's own sockets bypass its tunnel, so it can't dial a Yggdrasil peer, and
  /// I2P doesn't fit its memory (RI-09, "Limits found").
  nonisolated static func backgroundNodeCarries(_ saved: [SavedInterface], i2pPeers: Int) -> Bool {
    i2pPeers == 0 && !saved.contains { $0.kind == .yggdrasil }
  }

  /// The background node's socket once it answers, when this app should attach through it.
  ///
  /// Starts the tunnel when it isn't running, then waits up to five seconds for the node.
  private func backgroundNodeSocket() async -> String? {
    loadSavedInterfaces()
    loadSavedI2PConfig()
    guard backgroundNodeEnabled, let container = SharedInstance.container,
      Self.backgroundNodeCarries(savedInterfaces, i2pPeers: savedI2PConfig?.peers.count ?? 0)
    else { return nil }
    loadSavedYggdrasilConfig()
    await yggdrasilVPN.refreshManager()
    if !yggdrasilVPN.status.isActive { await startTunnel() }
    let path = SharedInstance.paths(in: container).socketPath
    for _ in 0..<10 {
      if await Task.detached(operation: { SharedInstance.probe(socketPath: path) }).value
        == "connected"
      {
        return path
      }
      try? await Task.sleep(for: .milliseconds(500))
    }
    Reticulum.log(
      "StackController: background node didn't answer; running embedded", level: .warning)
    return nil
  }

  /// One interface's `rnstatus -A` block, from this app's stack or the background node's.
  func statusBlock(named name: String) async -> String? {
    if let block = transport?.rnstatusBlock(named: name) { return block }
    guard inBackgroundNode, let container = SharedInstance.container,
      let rpc = try? SharedInstance.controlClient(in: container)
    else { return nil }
    let stats = await Task.detached { try? rpc.interfaceStats() }.value
    return stats.flatMap { Transport.rnstatusBlock(from: $0, named: name) }
  }

  /// Every known path: the background node's when this app runs through it, else its own.
  ///
  /// The app's own table starts empty at each launch, however long the node has run.
  func pathTable() async -> [RNPathTableEntry] {
    guard let transport else { return [] }
    let node =
      inBackgroundNode
      ? SharedInstance.container.flatMap { try? SharedInstance.controlClient(in: $0) } : nil
    return await Self.pathTable(of: transport, node: node)
  }

  /// `nonisolated` and `async`, so the blocking read runs off the main thread.
  nonisolated static func pathTable(of transport: Transport, node: RPCClient?) async
    -> sending [RNPathTableEntry]
  {
    if let rows = try? node?.pathTable(), let paths = RNPathTableEntry.decodeTable(rows) {
      return paths
    }
    return transport.getPathTable().map { RNPathTableEntry($0, resolvingNamesWith: nil) }
  }

  /// Gives the background node the saved interfaces as they now stand.
  private func backgroundNodeInterfacesChanged() {
    guard wantsTunnel || inBackgroundNode else { return }
    tunnelRestart?.cancel()
    tunnelRestart = Task {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      await applyTunnel()
    }
  }

  enum StackError: LocalizedError {
    case notRunning
    case duplicateName(String)
    var errorDescription: String? {
      switch self {
      case .notRunning: return "Stack is not running yet."
      case .duplicateName(let name):
        return "An interface named “\(name)” already exists. Choose another name."
      }
    }
  }

  /// Remove a user-added interface: fully tears it down for the current session
  /// and removes it from persistence so it is not restored next launch.
  func removeInterface(named name: String) {
    // The I2P row has its own saved record, and an i2pd shutdown too slow for the main thread.
    if name == savedI2PConfig?.name { return removeI2PConfig() }
    savedInterfaces.removeAll { $0.name == name }
    persistSavedInterfaces()
    IfacPassphraseStore.write(nil, for: name)
    deregisterLiveInterface(named: name)
  }

  /// Stop a live interface *and* remove it from `transport.interfaces`.
  ///
  /// This replaced a bare `transport.halt(interfaceName:)`, which—by design,
  /// mirroring Python's `halt_interface`—only stops the interface but leaves
  /// it *registered*. The Interfaces screen lists the live `transport.interfaces`,
  /// so a halted-but-still-registered interface never left the list and its
  /// "Remove" action (gated on `isSaved`, just cleared above) also
  /// vanished: that was the "interface delete does nothing" bug, identical on
  /// iOS and macOS because this is shared code. `Transport` is not an
  /// `ObservableObject`, so mutating `interfaces` won't refresh SwiftUI on its
  /// own—hence the explicit `interfacesRevision` bump.
  private func deregisterLiveInterface(named name: String) {
    guard let transport,
      let iface = transport.interfaces.first(where: { $0.name == name })
    else { return }
    iface.stop()
    transport.deregister(interface: iface)
    interfacesRevision &+= 1
  }

  /// Register a newly built interface with the live transport, keeping the
  /// Interfaces screen in sync.
  ///
  /// Every path that adds to `transport.interfaces`
  /// must go through here (or call `noteInterfacesChanged()`)—see the
  /// property's note on why an implicit refresh no longer exists.
  func registerLiveInterface(_ iface: any Interface) {
    transport?.register(interface: iface)
    interfacesRevision &+= 1
  }

  /// Signal that `transport.interfaces` changed by a route that owns its own
  /// registration (BLE Mesh and RNode each build and register their interface
  /// from their own controller).
  ///
  /// Without this the Interfaces screen keeps
  /// showing a stale Active list until the user navigates away and back:
  /// enabling BLE Mesh adds a live interface the list never shows, and
  /// disabling it leaves a ghost row.
  func noteInterfacesChanged() {
    interfacesRevision &+= 1
  }

  private func loadSavedInterfaces() {
    if let saved = Self.loadSavedInterfaces(from: defaults) { savedInterfaces = saved }
  }

  /// Decodes the saved list and fills each passphrase from the Keychain.
  ///
  /// A passphrase still in the JSON, from an earlier version, is moved there.
  nonisolated static func loadSavedInterfaces(from defaults: UserDefaults) -> [SavedInterface]? {
    guard let data = defaults.data(forKey: savedInterfacesKey),
      var saved = try? JSONDecoder().decode([SavedInterface].self, from: data)
    else { return nil }
    let hadPlaintext = saved.contains { $0.passphrase != nil }
    for i in saved.indices where saved[i].passphrase == nil {
      saved[i].passphrase = IfacPassphraseStore.read(saved[i].name)
    }
    if hadPlaintext { persist(saved, to: defaults) }
    return saved
  }

  #if DEBUG
  /// Integration-test hook: if `RETIOS_INTEROP_TCP` (for example, "127.0.0.1:4242") is
  /// present in the environment, add a transient TCP client interface dialing
  /// that host so `bringUp` connects to a Python RNS TCPServer.
  ///
  /// Not persisted
  /// (kept out of UserDefaults) and DEBUG-only, so it never affects Release
  /// builds or a user's saved interfaces. Host must be IPv4/hostname (the
  /// last ':' separates the port—bracketless IPv6 is intentionally unsupported).
  private func seedInteropInterfaceFromEnvironment() {
    guard let spec = ProcessInfo.processInfo.environment["RETIOS_INTEROP_TCP"],
      let sep = spec.lastIndex(of: ":")
    else { return }
    let host = String(spec[spec.startIndex..<sep])
    guard !host.isEmpty, let port = UInt16(spec[spec.index(after: sep)...]) else { return }
    guard !savedInterfaces.contains(where: { $0.host == host && $0.port == port }) else { return }
    savedInterfaces.append(SavedInterface(name: "Interop TCP", host: host, port: port, kind: .tcp))
    Reticulum.log(
      "StackController: seeded interop TCP interface \(host):\(port) from RETIOS_INTEROP_TCP",
      level: .notice)
  }
  #endif

  private func persistSavedInterfaces() {
    Self.persist(savedInterfaces, to: defaults)
    backgroundNodeInterfacesChanged()
  }

  /// Writes the list with each passphrase in the Keychain.
  ///
  /// A passphrase the Keychain refuses stays in the JSON, so a failed write
  /// can't lose it.
  nonisolated static func persist(_ interfaces: [SavedInterface], to defaults: UserDefaults) {
    let forDisk = interfaces.map { saved -> SavedInterface in
      var saved = saved
      if IfacPassphraseStore.write(saved.passphrase, for: saved.name) { saved.passphrase = nil }
      return saved
    }
    if let data = try? JSONEncoder().encode(forDisk) {
      defaults.set(data, forKey: savedInterfacesKey)
    }
  }

  // MARK: - Announce

  /// Toggle LXMF address announce and persist the choice.
  ///
  /// When turning on, immediately sends an announce so peers learn the address right away.
  func setLXMFAnnounce(_ enabled: Bool) {
    lxmfAnnounceEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: Self.lxmfAnnounceKey)
    pushMessagingConfig()
    if enabled { sendLXMFAnnounce() }
  }

  /// Send an immediate LXMF announce regardless of the persisted toggle state.
  func announceLXMFNow() {
    sendLXMFAnnounce()
    Reticulum.log("StackController: ad-hoc LXMF announce sent", level: .notice)
  }

  /// Sends the LXMF announce and records when. `router` is for bring-up, before `lxmfRouter`
  /// is set.
  private func sendLXMFAnnounce(via router: LXMRouter? = nil) {
    if inBackgroundNode {
      lastLXMFAnnounce = Date()
      Task { _ = await yggdrasilVPN.request(.announce) }
      return
    }
    guard let hash = lxmfDeliveryHash, let router = router ?? lxmfRouter,
      (try? router.announce(destinationHash: hash)) != nil
    else { return }
    lastLXMFAnnounce = Date()
  }

  /// Re-announces LXMF whenever `AnnounceSchedule.interval` has passed, until teardown.
  private func startAnnounceTimer() {
    Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: AnnounceSchedule.tick)
        guard let self, self.isRunning else { return }
        if self.lxmfAnnounceEnabled,
          AnnounceSchedule.isDue(last: self.lastLXMFAnnounce, interval: AnnounceSchedule.interval)
        {
          self.sendLXMFAnnounce()
        }
      }
    }
  }

  /// Update the display name sent in LXMF announces and persist the choice.
  ///
  /// An immediate re-announce is sent so peers see the new name right away.
  func setNodeDisplayName(_ name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    nodeDisplayName = trimmed
    UserDefaults.standard.set(trimmed, forKey: Self.nodeDisplayNameKey)
    pushMessagingConfig()

    // Update the router's cached name so the next announce app data includes it.
    if let hash = lxmfDeliveryHash {
      lxmfRouter?.setDisplayName(
        trimmed.isEmpty ? nil : trimmed,
        forDestinationHash: hash)
      // Re-announce immediately so the mesh reflects the change.
      if lxmfAnnounceEnabled { sendLXMFAnnounce() }
    }
  }

  // MARK: - Identity transfer

  enum IdentityTransferError: LocalizedError {
    case notAnIdentity
    case notRunning

    var errorDescription: String? {
      switch self {
      case .notAnIdentity: "That file isn't a Reticulum identity."
      case .notRunning: "The stack hasn't started yet."
      }
    }
  }

  /// The stack's storage directory, set by `bringUp`.
  private(set) var storageURL: URL?

  /// The identity as Python's identity file holds it: the private key bytes
  /// `Identity.to_file` writes (`Identity.py:1016-1028`).
  static func identityExport(_ identity: Identity) throws -> Data {
    guard let bytes = identity.privateKeyBytes else { throw IdentityTransferError.notAnIdentity }
    return bytes
  }

  /// Keeps an imported identity for the next `bringUp`, and returns its hash.
  ///
  /// Not written over the identity file now: the running stack writes its own identity's
  /// ratchets when it stops.
  @discardableResult
  static func stageIdentityImport(_ bytes: Data, storage: URL) throws -> Data {
    guard let identity = Identity.fromBytes(bytes) else {
      throw IdentityTransferError.notAnIdentity
    }
    try bytes.write(to: stagedIdentityURL(storage: storage), options: .atomic)
    return identity.hash
  }

  /// `stageIdentityImport(_:storage:)` on this stack's storage.
  @discardableResult
  func stageIdentityImport(_ bytes: Data) throws -> Data {
    guard let storageURL else { throw IdentityTransferError.notRunning }
    return try Self.stageIdentityImport(bytes, storage: storageURL)
  }

  /// Moves a staged identity over the identity file, and drops the old identity's ratchets.
  static func applyStagedIdentity(storage: URL) {
    let staged = stagedIdentityURL(storage: storage)
    guard let bytes = try? Data(contentsOf: staged), Identity.fromBytes(bytes) != nil else {
      return
    }
    do {
      try bytes.write(to: StorageInventory.url(.identity, storage: storage), options: .atomic)
      try? FileManager.default.removeItem(
        at: StorageInventory.url(.identityRatchets, storage: storage))
      try FileManager.default.removeItem(at: staged)
      Reticulum.log("StackController: started with the imported identity", level: .notice)
    } catch {
      Reticulum.log(
        "StackController: the imported identity wasn't applied: \(error)", level: .error)
    }
  }

  private static func stagedIdentityURL(storage: URL) -> URL {
    storage.appendingPathComponent("identity.import")
  }

  // MARK: - Lifecycle

  /// Tear the stack down and block until it is down.
  ///
  /// Callers that must not block the main thread want `beginTearDown()`.
  func tearDown() {
    beginTearDown()?()
  }

  /// Begin an orderly shutdown, handing back the blocking half of it.
  ///
  /// Split in two because the two halves belong on different threads.
  /// Flipping the UI state is main-actor work; `Reticulum.stop()` is not—it
  /// stops every registered interface and flushes paths, ratchets, known
  /// destinations and the packet hashlist to disk, and for the embedded i2pd
  /// it also joins i2pd's own router threads and writes out its netDb. That is
  /// comfortably long enough to beachball a Quit, so the returned closure is
  /// meant to run off the main thread while the caller waits asynchronously.
  ///
  /// Returns `nil` when there is nothing to stop, or when a teardown is
  /// already under way—calling it twice must not run the stop twice.
  ///
  /// Skipping this entirely is what produced the macOS quit crash: `exit()`
  /// destroys the embedded i2pd's C++ globals while its worker threads are
  /// still running, and one of them segfaults on the way down.
  @discardableResult
  func beginTearDown() -> (() -> Void)? {
    guard !isTearingDown, let rns = reticulum else { return nil }
    isTearingDown = true
    isRunning = false
    return { rns.stop() }
  }

  /// Guards `beginTearDown()` against a second call (quit → cancel → quit, or
  /// a test calling `tearDown()` after the app delegate already has).
  @ObservationIgnored private var isTearingDown = false

  /// Set or clear the LXMF outbound propagation node.
  ///
  /// Pass a 32-character hex string to configure a node, or `nil` to clear.
  func setPropagationNode(_ hex: String?) {
    guard lxmfRouter != nil || inBackgroundNode else { return }
    if let hex, !hex.isEmpty {
      let clean = String(hex.filter { $0.isHexDigit }.prefix(32))
      guard clean.count == 32, let data = Data(hexString: clean) else { return }
      lxmfRouter?.setOutboundPropagationNode(data)
      propagationNodeHash = clean
      UserDefaults.standard.set(clean, forKey: Self.propagationNodeKey)
    } else {
      lxmfRouter?.setOutboundPropagationNode(nil)
      propagationNodeHash = nil
      UserDefaults.standard.removeObject(forKey: Self.propagationNodeKey)
    }
    pushMessagingConfig()
  }

  // MARK: - Propagation node sync

  /// Request any messages held for this node by the configured propagation node
  /// (store-and-forward "post box" retrieval).
  ///
  /// Safe to call repeatedly;
  /// no-ops if no node is configured or a sync is already running.
  func syncFromPropagationNode() {
    guard
      propagationSyncState == .idle
        || propagationSyncState == .done
        || propagationSyncState == .failed
    else { return }
    if inBackgroundNode {
      guard propagationNodeHash != nil else { return }
      let vpn = yggdrasilVPN
      Task { _ = await vpn.request(.sync) }
      startSyncPolling(
        timeout: Self.syncPollTimeout,
        read: {
          guard let reply = await vpn.request(.syncState),
            let state = reply.syncState.flatMap(PropagationTransferState.init(name:))
          else { return nil }
          return (state, reply.syncProgress ?? 0)
        },
        cancel: { Task { _ = await vpn.request(.cancelSync) } })
      return
    }
    guard let router = lxmfRouter, let identity,
      router.outboundPropagationNode != nil
    else { return }
    router.requestMessagesFromPropagationNode(identity: identity)
    Reticulum.log("StackController: propagation node sync requested", level: .notice)
    startSyncPolling()
  }

  /// Cancel an in-progress propagation sync.
  func cancelPropagationSync() {
    lxmfRouter?.cancelPropagationNodeRequests()
    if inBackgroundNode { Task { _ = await yggdrasilVPN.request(.cancelSync) } }
    syncPollTask?.cancel()
    syncPollTask = nil
    propagationSyncState = .idle
    propagationSyncProgress = 0
  }

  /// App-side deadline for a propagation sync poll.
  ///
  /// Deliberately above the library's own
  /// stall net (`LXMRouter.cleanLinks(syncStallTimeout:)`, 240 s), so the library gets to
  /// report the failure it detects and this deadline only fires when the library's
  /// protections did not (`swift_devel/bugs/020`, design D5: a caller that can only stop
  /// when its callee behaves is the same class of fault, one level up).
  static let syncPollTimeout: TimeInterval = 300

  /// Whether the sync poll task is live.
  ///
  /// For the test target, which must be able to assert
  /// the loop *exited* rather than merely published a state.
  var isSyncPolling: Bool { syncPollTask != nil }

  private func startSyncPolling() {
    guard let router = lxmfRouter else { return }
    startSyncPolling(router: router, timeout: Self.syncPollTimeout)
  }

  /// Mirror the router's (non-observable) transfer state into observable properties twice a
  /// second until the sync reaches a terminal state—or until `timeout`, after which the
  /// underlying request is cancelled and the sync is reported failed.
  ///
  /// The parameters exist so
  /// a test can drive the loop against a router that never terminates without waiting out the
  /// production bound.
  func startSyncPolling(router: LXMRouter, timeout: TimeInterval) {
    startSyncPolling(
      timeout: timeout,
      read: { (router.propagationTransferState, router.propagationTransferProgress) },
      cancel: { router.cancelPropagationNodeRequests() })
  }

  /// The poll behind ``startSyncPolling(router:timeout:)``.
  ///
  /// It reads the state from `read`: the app's own router, or the background node's. A `nil`
  /// read waits for the next one.
  private func startSyncPolling(
    timeout: TimeInterval,
    read: @escaping () async -> (PropagationTransferState, Double)?,
    cancel: @escaping () -> Void
  ) {
    syncPollTask?.cancel()
    let deadline = Date().addingTimeInterval(timeout)
    syncPollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        // Assign only on change: notifies on every assignment,
        // equal or not, so writing both unconditionally invalidated every
        // observing view twice a second for the whole sync.
        if let (state, progress) = await read() {
          if self.propagationSyncState != state { self.propagationSyncState = state }
          if self.propagationSyncProgress != progress { self.propagationSyncProgress = progress }
          if state == .done || state == .failed {
            self.syncPollTask = nil
            return
          }
        }
        if Date() >= deadline {
          // The library never reached a terminal state. Stop its work as a user
          // cancel would, but report the truth: this sync did not complete.
          cancel()
          self.propagationSyncState = .failed
          self.syncPollTask = nil
          return
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
      // Cancelled from outside: whoever cancelled owns `syncPollTask`—a replacement
      // poll may already be in the slot, so this task must not touch it.
    }
  }

  /// Wait while the sync poll runs, for at most `budget` seconds.
  ///
  /// Giving up leaves the sync running; it resumes with the app.
  func waitForSyncPoll(budget: TimeInterval) async {
    let deadline = Date().addingTimeInterval(budget)
    while isSyncPolling, Date() < deadline, !Task.isCancelled {
      try? await Task.sleep(nanoseconds: 250_000_000)
    }
  }

  #if os(iOS)
  // MARK: - Background refresh

  /// The `BGTaskSchedulerPermittedIdentifiers` entry in `project.yml`.
  static let backgroundRefreshTaskID = "dev.sprell.retios.refresh"

  /// Ask iOS for the next background refresh. iOS picks the actual time.
  ///
  /// The background node syncs and posts banners itself, so an app running through it asks for
  /// none.
  func scheduleBackgroundRefresh() {
    guard !inBackgroundNode else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundRefreshTaskID)
      return
    }
    let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshTaskID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      Reticulum.log("StackController: background refresh not scheduled: \(error)", level: .warning)
    }
  }

  /// One background wake: start the stack if this is a cold background launch, then collect
  /// messages waiting at the propagation node.
  ///
  /// iOS lets no App Store app run a daemon continuously; while
  /// RetiOS is suspended, the propagation node holds its mail, and this wake collects it.
  func refreshInBackground(container: ModelContainer, notificationManager: NotificationManager)
    async
  {
    guard !Self.isOfflineUITestRun else { return }
    scheduleBackgroundRefresh()
    await bringUp(modelContext: container.mainContext, notificationManager: notificationManager)
    // A cold launch learns only now that the node is running.
    guard !inBackgroundNode else { return scheduleBackgroundRefresh() }
    syncFromPropagationNode()
    // iOS allows about 30 s per refresh.
    await waitForSyncPoll(budget: 25)
  }
  #endif

  enum SendError: Error, LocalizedError {
    case unknownPeer
    var errorDescription: String? {
      "This peer's keys aren't known yet. They've been requested from the network — try again in a moment."
    }
  }

  // MARK: - Background node messaging (RI-09 phase 2)

  /// The LXMF storage: the App Group's on iOS, moved there once from `old`.
  nonisolated static func lxmfStorage(default old: URL) -> URL {
    #if os(iOS)
    if let container = SharedInstance.container {
      return migrateStorage(from: old, to: BackgroundMessaging.paths(in: container).lxmf)
    }
    #endif
    return old
  }

  /// Hands the background node the identity and settings, and imports what it holds.
  private func attachMessaging(identity: Identity) {
    guard let container = SharedInstance.container else { return }
    let paths = BackgroundMessaging.paths(in: container)
    do {
      try FileManager.default.createDirectory(
        at: paths.identity.deletingLastPathComponent(), withIntermediateDirectories: true)
      try identity.write(toFile: paths.identity)
    } catch {
      Reticulum.log(
        "StackController: identity copy for the background node failed: \(error)", level: .error)
    }
    pushMessagingConfig()
    if messagingObserver == nil {
      let center = CFNotificationCenterGetDarwinNotifyCenter()
      CFNotificationCenterAddObserver(
        center, Unmanaged.passUnretained(self).toOpaque(),
        { _, observer, _, _, _ in
          guard let observer else { return }
          let stack = Unmanaged<StackController>.fromOpaque(observer).takeUnretainedValue()
          Task { @MainActor in stack.importFromBackgroundNode() }
        }, BackgroundMessaging.changed as CFString, nil, .deliverImmediately)
      messagingObserver = true
    }
    importFromBackgroundNode()
  }

  /// Writes the settings the background node's router runs with, and tells it to re-read them.
  private func pushMessagingConfig() {
    Task { await sendMessagingConfig() }
  }

  /// Has the background node take over the RRC rooms the user keeps connected, or let them go.
  func holdChats(_ hold: Bool) async {
    guard inBackgroundNode else { return }
    if hold { await sendMessagingConfig() }
    _ = await yggdrasilVPN.request(.holdChats(hold))
  }

  private func sendMessagingConfig() async {
    guard inBackgroundNode, let container = SharedInstance.container else { return }
    let config = BackgroundMessaging.Config(
      displayName: nodeDisplayName.isEmpty ? nil : nodeDisplayName,
      stampValue: networkSettings.deliveryStampValue, announce: lxmfAnnounceEnabled,
      announceInterval: AnnounceSchedule.interval, propagationNode: propagationNodeHash,
      heldChats: HeldHub.load(),
      chatNickname: UserDefaults.standard.string(forKey: "rrcNickname"))
    try? BackgroundMessaging.write(config, to: BackgroundMessaging.paths(in: container))
    _ = await yggdrasilVPN.request(.reload)
  }

  /// Tells the background node the phone is awake, so gateways it hung up for a sleep redial.
  func wakeBackgroundNode() {
    guard inBackgroundNode else { return }
    let vpn = yggdrasilVPN
    Task { _ = await vpn.request(.wake) }
  }

  /// Imports the messages the background node received and the states of those it sent.
  func importFromBackgroundNode() {
    guard let container = SharedInstance.container, let ingest = messageIngest else { return }
    let paths = BackgroundMessaging.paths(in: container)
    // Off the main thread: unpacking checks each signature, and recalling an unknown sender asks
    // the instance over its RPC socket, synchronously. On main, a tap on a banner froze the app.
    Self.importQueue.async { [weak self] in
      BackgroundMessaging.importInbox(paths) { messages in
        for message in messages { ingest.enqueue(message) }
        ingest.flushNow()
      }
      let states = BackgroundMessaging.takeStates(paths)
      guard !states.isEmpty else { return }
      Task { @MainActor in
        guard let self, let context = self.modelContainer?.mainContext else { return }
        for (hash, state) in states {
          self.updateDeliveryState(messageHash: hash.hexString, state: state, context: context)
        }
      }
    }
  }

  /// Serializes imports, so a launch, a foreground and the node's signal don't read one file
  /// twice.
  private static let importQueue = DispatchQueue(
    label: "dev.sprell.retios.background-import", qos: .userInitiated)

  // MARK: - Send

  /// Enqueue an outbound LXMF message and record it in SwiftData.
  ///
  /// Fails if the peer's identity has not been seen yet (no announce received).
  func send(
    content: String, title: String = "", attachments: MessageAttachments? = nil,
    to peerHash: Data, context: ModelContext
  ) throws {
    // Throw rather than silently return: a bare `return` here made the
    // compose UI report success even though nothing was sent (stack not up).
    if inBackgroundNode {
      try sendThroughBackgroundNode(
        content: content, title: title, attachments: attachments, to: peerHash, context: context)
      return
    }
    guard let router = lxmfRouter, let identity = identity else {
      throw StackError.notRunning
    }

    // Recall peer identity from the Transport announce store. If it isn't
    // known yet, request a path so the identity can be resolved from the
    // network (a shared-instance rnsd answers with a path response),
    // then fail this attempt—a retry after the response arrives succeeds.
    // Mirrors NomadNet's Conversation.send(), which now calls
    // RNS.Transport.request_path(...) on an unknown destination instead of
    // silently giving up.
    guard let peerIdentity = Identity.recall(destinationHash: peerHash) else {
      try? transport?.requestPath(for: peerHash)
      throw SendError.unknownPeer
    }
    let source = try Destination(
      identity: identity, direction: .in,
      kind: .single, appName: "lxmf", aspects: ["delivery"])
    let dest = try Destination(
      identity: peerIdentity, direction: .in,
      kind: .single, appName: "lxmf", aspects: ["delivery"])
    let msg = LXMessage(
      destination: dest, source: source,
      content: content, title: title, fields: attachments?.fields ?? [:])

    // Every transition, not just the terminal one.
    //
    // Delivery is proof-gated as of ReticulumSwift 1.8.0 / `bugs/014`: a message dwells in
    // `.sending` for as long as the network actually takes, and drops back to `.outbound`
    // when a proof does not come back, to be retried. Wired only to `onDelivery`, the UI
    // showed a clock that never changed and a retry that was invisible—the message simply
    // stopped moving with no explanation.
    //
    // Previously `onDelivery` fired synchronously from `send()`, so the checkmark appeared
    // instantly and always, whether or not anyone received the message. That is the
    // behaviour change users notice, and it is the point (R3).
    // `ModelContext` isn't `Sendable`; the caller's is the container's main context.
    let container = context.container
    msg.onStateChange = { [weak self] message in
      guard let hash = message.hash else { return }
      let messageHash = hash.hexString
      Task { @MainActor [weak self] in
        self?.updateDeliveryState(
          messageHash: messageHash,
          state: message.state,
          context: container.mainContext)
      }
    }

    // `send` adds any ticket field, then packs, which sets `hash` and `timestamp`. The entity is
    // saved before an `onStateChange` task runs: both run on the main actor.
    try router.send(msg)

    let myHex = identity.hash.hexString
    let peerHex = peerHash.hexString
    let msgHashStr = msg.hash?.hexString ?? UUID().uuidString
    let entity = MessageEntity(
      messageHash: msgHashStr,
      conversationHash: peerHex,
      senderHash: myHex,
      recipientHash: peerHex,
      title: title,
      content: content,
      timestamp: Date(timeIntervalSince1970: msg.timestamp ?? Date().timeIntervalSince1970),
      isOutbound: true,
      deliveryState: Int16(LXMessage.State.outbound.rawValue)
    )
    if attachments != nil {
      entity.hasAttachments = true
      entity.packedMessage = msg.packed
    }
    context.insert(entity)
    try? context.save()
  }

  /// Sends an undelivered message again after forgetting the peer's path and asking for a new
  /// one, as LXMF does itself on a path that stopped working (`LXMRouter.py:3124-3135`).
  ///
  /// Cancels the original if it's still queued. The failed bubble is replaced only once the
  /// new message is queued, so a resend that can't go out keeps the text.
  func resendWithFreshPath(_ message: MessageEntity, context: ModelContext) async throws {
    guard let peer = Data(hexString: message.recipientHash) else { return }
    // A provisional `pending-…` hash names no queued message.
    let cancelling = Data(hexString: message.messageHash)
    if inBackgroundNode {
      _ = await yggdrasilVPN.request(.dropPath(destination: peer, cancelling: cancelling))
    } else {
      if let cancelling { lxmfRouter?.cancelOutbound(messageID: cancelling) }
      // shortcut: attached to a macOS rnsd this drops only the local path, as `Reticulum.dropPath`
      // has no RPC route yet; route it through the instance once it does, as Python does.
      transport?.dropPath(for: peer)
      try? transport?.requestPath(for: peer)
    }
    let attachments = message.packedMessage.flatMap(MessageAttachments.decode(from:))
    try send(
      content: message.content, title: message.title, attachments: attachments, to: peer,
      context: context)
    context.delete(message)
    try? context.save()
  }

  /// The bubble for a message the background node has yet to send, under a provisional hash.
  static func pendingMessage(
    content: String, title: String, attachments: MessageAttachments?, from identity: Identity,
    to peer: Identity
  ) throws -> MessageEntity {
    let source = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let destination = try Destination(
      identity: peer, direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
    let entity = MessageEntity(
      messageHash: "pending-\(UUID().uuidString)", conversationHash: destination.hash.hexString,
      senderHash: identity.hash.hexString, recipientHash: destination.hash.hexString, title: title,
      content: content, timestamp: Date(), isOutbound: true,
      deliveryState: Int16(LXMessage.State.outbound.rawValue))
    // Stored now: when the node fails or never answers, a resend has only these.
    if let attachments {
      let message = LXMessage(
        destination: destination, source: source, content: content, title: title,
        fields: attachments.fields)
      try message.pack()
      entity.hasAttachments = true
      entity.packedMessage = message.packed
    }
    return entity
  }

  /// The background node sends; the bubble appears now and takes the message's hash when the
  /// node answers, so its state updates find it.
  private func sendThroughBackgroundNode(
    content: String, title: String, attachments: MessageAttachments?, to peerHash: Data,
    context: ModelContext
  ) throws {
    guard let identity else { throw StackError.notRunning }
    // Checked here too, so the compose UI still says why, before the node is asked.
    guard let peer = Identity.recall(destinationHash: peerHash) else {
      try? transport?.requestPath(for: peerHash)
      throw SendError.unknownPeer
    }
    let pending = try Self.pendingMessage(
      content: content, title: title, attachments: attachments, from: identity, to: peer)
    let provisional = pending.messageHash
    context.insert(pending)
    try? context.save()
    let container = context.container
    let vpn = yggdrasilVPN
    Task { @MainActor in
      let reply = await vpn.request(
        .send(destination: peerHash, title: title, content: content, attachments: attachments))
      let context = container.mainContext
      let descriptor = FetchDescriptor<MessageEntity>(
        predicate: #Predicate { $0.messageHash == provisional })
      guard let entity = try? context.fetch(descriptor).first else { return }
      if let hash = reply?.messageHash {
        entity.messageHash = hash.hexString
      } else {
        entity.deliveryState = Int16(LXMessage.State.failed.rawValue)
      }
      try? context.save()
    }
  }

  // MARK: - Private helpers

  private func updateDeliveryState(
    messageHash: String, state: LXMessage.State, context: ModelContext
  ) {
    let descriptor = FetchDescriptor<MessageEntity>(
      predicate: #Predicate { $0.messageHash == messageHash }
    )
    guard let entity = try? context.fetch(descriptor).first else { return }
    entity.deliveryState = Int16(state.rawValue)
    try? context.save()
  }

  // Inbound message persistence moved to `LXMFMessageIngest`, which coalesces
  // a burst (for example, a propagation-node backlog replay) into one batched write
  // instead of one fetch + insert + save—and therefore one full @Query
  // re-run—per message.

  // MARK: - macOS daemon probe

  #if os(macOS)
  private static func probeLocalDaemon(port: UInt16 = 37428) async -> Bool {
    await withCheckedContinuation { continuation in
      let endpoint = NWEndpoint.hostPort(
        host: "127.0.0.1",
        port: NWEndpoint.Port(rawValue: port) ?? .any
      )
      let conn = NWConnection(to: endpoint, using: .tcp)
      let q = DispatchQueue(label: "RetiOS.daemonProbe")
      // Read and written only on `q`, which runs both handlers.
      nonisolated(unsafe) var resolved = false

      conn.stateUpdateHandler = { state in
        guard !resolved else { return }
        switch state {
        case .ready:
          resolved = true
          conn.cancel()
          continuation.resume(returning: true)
        case .failed, .cancelled:
          resolved = true
          continuation.resume(returning: false)
        default:
          break
        }
      }
      q.asyncAfter(deadline: .now() + 1.0) {
        guard !resolved else { return }
        resolved = true
        conn.cancel()
        continuation.resume(returning: false)
      }
      conn.start(queue: q)
    }
  }
  #endif
}

// MARK: - IfacPassphraseStore

/// IFAC passphrases in the Keychain, keyed by interface name, and the RPC key in its own service.
///
/// UserDefaults is in unencrypted backups, and on a Mac any process running as
/// the user can read it. `ThisDeviceOnly` keeps the secret out of backups too.
enum IfacPassphraseStore {
  static let service = "dev.sprell.retios.ifac"

  private static func query(_ name: String, _ service: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: name,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  static func read(_ name: String, service: String = service) -> String? {
    var query = query(name, service)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Stores `passphrase` for `name`, or deletes it when nil.
  ///
  /// Returns whether the Keychain now holds exactly that value.
  @discardableResult
  static func write(_ passphrase: String?, for name: String, service: String = service) -> Bool {
    SecItemDelete(query(name, service) as CFDictionary)
    guard let passphrase else { return true }
    var query = query(name, service)
    query[kSecValueData as String] = Data(passphrase.utf8)
    query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
  }
}

extension MessageEntity {
  /// Whether "Resend with fresh path" applies: an outbound message no proof came back for.
  ///
  /// `.sent` is opportunistic and can't be proved, so it's done.
  var canResendWithFreshPath: Bool {
    guard isOutbound, let raw = UInt8(exactly: deliveryState),
      let state = LXMessage.State(rawValue: raw)
    else { return false }
    return ![.delivered, .sent].contains(state)
  }
}
