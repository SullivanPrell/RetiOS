//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CoreBluetooth
import Foundation
import ReticulumSwift

// MARK: - CoreBluetoothMeshTransport

/// CoreBluetooth implementation of `BLEMeshTransport`: meshes with nearby devices that speak
/// ble-reticulum's protocol v2.2, such as RetiOS, Columba and Linux nodes.
///
/// Citations name files in <https://github.com/torlando-tech/ble-reticulum>.
///
/// ## Why dual-role
///
/// `BLERNodeTransport` only ever needs the *central* role: the phone connects
/// out to one specific RNode peripheral. A phone-to-phone mesh can't work that
/// way—CoreBluetooth centrals can only discover *peripherals*, never other
/// centrals, so if every phone only scanned, no two phones could ever find
/// each other. Each device must therefore run both roles concurrently:
///
///   - **Peripheral**: advertise the mesh GATT service, so nearby phones can
///     find and connect to *this device*.
///   - **Central**: scan for that same service, and connect out to whatever
///     it finds.
///
/// Whichever side initiates the GATT connection, the link ends up fully
/// bidirectional—exactly like `BLERNodeTransport`'s Nordic UART pattern,
/// just with the roles potentially reversed:
///
///   - When **this device is central** (it dialled the peer): it writes to the
///     *peer's* RX characteristic, and subscribes to notifications on the
///     *peer's* TX characteristic.
///   - When **this device is peripheral** (the peer dialled it): the peer writes
///     to this device's RX characteristic, and is notified on this device's TX
///     characteristic once it subscribes.
///
/// ## GATT layout
///
/// ```
/// Service        37145B00-442D-4A94-917F-8F42C5DA28E3
///   RX char      …28E5  write / write-without-response (central → peripheral)
///   TX char      …28E4  notify                         (peripheral → central)
///   Identity     …28E6  read, the peripheral's 16-byte ID
/// ```
///
/// ## Handshake
///
/// The central reads the peripheral's ID, subscribes to TX, then writes its own ID to RX. The
/// first 16-byte write from a central is its ID (`BLEInterface.py:1198`), and everything after
/// that is packet fragments.
///
/// ## Peer identity
///
/// `BLEMeshPeerID` is the 16-byte ID as hex. CoreBluetooth's own identifiers can't stand in:
/// they differ by role, and change when a peer's Bluetooth address rotates.
final class CoreBluetoothMeshTransport: NSObject {

  // MARK: - GATT UUIDs

  // CBUUID isn't `Sendable`, but nothing mutates one after it's made.
  nonisolated(unsafe) static let meshSvcUUID = CBUUID(
    string: "37145B00-442D-4A94-917F-8F42C5DA28E3")
  /// Write / write-without-response: peer → local, in the GATT peripheral role.
  nonisolated(unsafe) static let meshRxUUID = CBUUID(string: "37145B00-442D-4A94-917F-8F42C5DA28E5")
  /// Notify: local → peer, in the GATT peripheral role.
  nonisolated(unsafe) static let meshTxUUID = CBUUID(string: "37145B00-442D-4A94-917F-8F42C5DA28E4")
  /// Read: the 16-byte ID of the device in the GATT peripheral role.
  nonisolated(unsafe) static let meshIdentityUUID = CBUUID(
    string: "37145B00-442D-4A94-917F-8F42C5DA28E6")

  private static let identityLength = 16

  /// Human-readable `CBManagerState` for diagnostic logging—neither
  /// `CBManagerState` nor `CBPeripheralManagerState`/`CBCentralManagerState`
  /// (it's a single shared enum) conforms to `CustomStringConvertible`.
  private static func describe(_ state: CBManagerState) -> String {
    switch state {
    case .poweredOn: return "poweredOn"
    case .poweredOff: return "poweredOff"
    case .resetting: return "resetting"
    case .unauthorized: return "unauthorized"
    case .unsupported: return "unsupported"
    case .unknown: return "unknown"
    @unknown default: return "unknown(\(state.rawValue))"
    }
  }

  /// First 8 hex characters of a peer or CoreBluetooth ID—enough to distinguish
  /// peers in logs without spamming full UUIDs.
  private static func short(_ id: String) -> Substring { id.prefix(8) }

  // MARK: - Connection arbitration
  //
  // Every device here runs both the central and the peripheral role, scanning and
  // advertising continuously, so two devices in range discover each other within
  // milliseconds and both call `central.connect(_:)` at nearly the same instant. That
  // mutual cross-connection deadlocks at least one side's radio: neither `didConnect` nor
  // `didFailToConnect` fires, and the pair sits at 0 packets and 0 peers while both still
  // advertise and scan.
  //
  // CoreBluetooth offers the two sides no symmetric way to recognize each other.
  // `CBPeripheral.identifier` and `CBCentral.identifier` are assigned independently per
  // role (see the "Peer identity" doc comment on the type), and `CBPeripheralManager`
  // exposes no local identifier. Arbitration therefore elects one initiator per pair from
  // advertised data: on mutual discovery one side calls `connect(_:)` and the other waits
  // to be connected to. Both keep advertising and scanning, so the link forms either way,
  // from exactly one direction.
  //
  // The election compares a fixed-length random nonce. Three constraints require that
  // shape:
  //
  //   Advertisement headroom. The legacy 31-byte advertisement holds an 18-byte
  //   128-bit-service-UUID structure and a 3-byte flags structure, leaving about 10
  //   bytes, 2 of which are the name structure's own length and type: a ceiling of 8
  //   characters. Past it, iOS drops `CBAdvertisementDataLocalNameKey` from the broadcast
  //   silently, `didDiscover` falls back to `peripheral.name` (the system-cached
  //   Bluetooth name), and the two sides compare different strings. A fixed length sized
  //   under the ceiling closes that off; a device name cannot.
  //
  //   Interoperability. Nothing about the GATT scheme is Apple-specific, and a WinRT,
  //   Android or BlueZ stack builds and truncates its advertisement differently. Two
  //   independent implementations need not agree on how much name headroom exists, nor
  //   fall back identically once it is exceeded.
  //
  //   Tracking. A hash of the node's permanent Reticulum `Identity` would be a durable
  //   fingerprint broadcast in the clear, correlating an identity's physical presence to
  //   any passive scanner without a connection and defeating BLE MAC randomization. A
  //   fresh random value per `start()` is fixed-length, compares symmetrically and
  //   collides negligibly, which is all a tie-break needs.
  //
  // The nonce rides in the local name because `CBPeripheralManager.startAdvertising` on
  // iOS accepts only `CBAdvertisementDataLocalNameKey` and
  // `CBAdvertisementDataServiceUUIDsKey`, rejecting the Service Data and Manufacturer
  // Data keys that would otherwise carry a compact binary payload. The display name is
  // cosmetic and never transmitted; peers show `peripheral.name` in their logs.
  //
  // Neither side's progress may depend on a CoreBluetooth callback recurring:
  //
  //   `central.connect(_:)` has no timeout, and can call back neither `didConnect` nor
  //   `didFailToConnect`. That latches `connectingPeripheralIDs`, so every later
  //   `didDiscover` for that peer falls out of the `guard !alreadyConnecting`.
  //   `scheduleConnectTimeout` cancels and releases such an attempt after
  //   `connectTimeout`.
  //
  //   `scanForPeripherals` runs with `allowDuplicates: false`, the only sane choice for
  //   an always-on background scan, under which CoreBluetooth does not redeliver
  //   `didDiscover` for a peripheral it already reported. A side that yielded the
  //   election would defer forever if `deferralTimeout` were evaluated only from
  //   `didDiscover`, so `recheckDeferrals` owns that check on a timer instead.
  //
  // Both take an occasional redundant link over a permanent deadlock, the trade-off
  // `deferralTimeout` is already built around.
  // `internal` (not `private`), like the two members below it, so
  // `arbitrationDecision`'s return type is visible to `@testable import`.
  enum ConnectionDecision: Equatable { case connect, `defer` }

  /// Number of random bytes in the arbitration nonce, hex-encoded to
  /// `2 * arbitrationNonceByteCount` characters for advertising.
  ///
  /// Six hex characters matches "RetiOS", a name that advertises intact alongside the
  /// 128-bit service UUID, and leaves margin under the 8-character ceiling.
  private static let arbitrationNonceByteCount = 3

  /// Generates this device's arbitration nonce for one meshing session.
  ///
  /// `internal` rather than `private` so it is directly unit-testable without live
  /// CoreBluetooth.
  static func makeArbitrationNonce() -> String {
    (0..<arbitrationNonceByteCount)
      .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }
      .joined()
  }

  /// Pure comparison, no CoreBluetooth involved—directly unit-testable.
  /// `ourNonce`/`peerNonce` are fixed-length lowercase-hex strings from
  /// `makeArbitrationNonce()`.
  ///
  /// Other ble-reticulum implementations advertise no nonce. An empty one sorts lowest, so
  /// the local side defers, and `recheckDeferrals` dials if the peer hasn't.
  static func arbitrationDecision(ourNonce: String, peerNonce: String) -> ConnectionDecision {
    ourNonce < peerNonce ? .connect : .defer
  }

  /// How long a deferring side waits for the winning peer to complete the
  /// connection before giving up and connecting itself anyway.
  ///
  /// Guards
  /// against a stuck mesh in the (rare) event the winning side's attempt
  /// silently fails, both sides tie (identical nonces—vanishingly
  /// unlikely at `arbitrationNonceByteCount` bytes, but the one case
  /// comparison can't break), or only one side understands arbitration—better
  /// an occasional redundant link, which the handshake detects, than two devices
  /// deadlocked forever each waiting on the other.
  private static let deferralTimeout: TimeInterval = 8

  /// How often `recheckDeferrals` re-evaluates `deferredPeripherals` against
  /// `deferralTimeout`.
  ///
  /// It cannot ride on `didDiscover` recurring.
  private static let deferralRecheckInterval: TimeInterval = 2

  /// How long to wait for `didConnect`/`didFailToConnect` to fire after
  /// calling `central.connect(_:)` before cancelling the attempt
  /// ourselves and giving the next `didDiscover` a clean slate to retry. `connect` has
  /// no timeout of its own and can go silent indefinitely.
  private static let connectTimeout: TimeInterval = 12

  /// A peer that won the election (its nonce sorted lower)—recorded
  /// so `recheckDeferrals` can self-heal if it never finishes
  /// connecting within `deferralTimeout`.
  ///
  /// Carries the `CBPeripheral`
  /// (not just its identifier) because healing means dialing out
  /// ourselves, which needs the live object—and `displayName` purely so
  /// the eventual "connecting ourselves instead" log line can name them.
  private struct DeferredPeer {
    let peripheral: CBPeripheral
    let displayName: String
    let since: Date
    /// Set when the handshake found this peer already linked.
    ///
    /// There's nothing to heal until that link closes.
    var linkedPeer: BLEMeshPeerID?
  }

  // MARK: - BLEMeshTransport requirements

  var peerConnected: (@Sendable (BLEMeshPeerID) -> Void)?
  var peerDisconnected: (@Sendable (BLEMeshPeerID) -> Void)?
  var peerDataHandler: (@Sendable (BLEMeshPeerID, Data) -> Void)?

  var connectedPeers: [BLEMeshPeerID] { lock.withLock { peerLinks.peers } }

  /// Fired whenever the device's Bluetooth radio state changes.
  ///
  /// This is
  /// deliberately NOT part of `BLEMeshTransport`—it's a CoreBluetooth-only
  /// concept the protocol's mock conformances (and `BLEMeshInterface`,
  /// which only ever speaks in peer IDs and bytes) have no reason to model.
  /// `BLEMeshController` observes it purely to drive "Bluetooth unavailable"
  /// UI state, the same job `RNodeScannerController` does for RNode.
  var radioStateHandler: ((CBManagerState) -> Void)?

  // MARK: - Shared mutable state
  //
  // CoreBluetooth delivers every delegate callback (central AND peripheral
  // role—both managers share `queue`) serially on `queue`, but `send`,
  // `connectedPeers`, and `stop` can be called from any thread (Transport's
  // calling thread, the controller's main-actor thread, …). `lock` is the
  // single source of truth guarding all of it—exactly the role
  // `BLEMeshInterface.peersLock` plays for the interface's own peer table.

  private struct CentralLink {
    let peripheral: CBPeripheral
    let rxChar: CBCharacteristic
    let txChar: CBCharacteristic
    /// ID read from the peer, or `nil` until then.
    var peer: BLEMeshPeerID?
  }

  private let lock = NSLock()

  /// Links that have finished the handshake.
  private var peerLinks = MeshPeerLinks()
  /// IDs written by centrals that dialled in, keyed by `central.identifier.uuidString`.
  private var handshakes: [String: BLEMeshPeerID] = [:]
  /// Links dialled from here (GATT central role), keyed by `peripheral.identifier.uuidString`.
  private var centralLinks: [String: CentralLink] = [:]
  /// Centrals subscribed to the local TX characteristic (GATT peripheral role),
  /// keyed by `central.identifier.uuidString`.
  ///
  /// `updateValue` only reaches a central once it has subscribed.
  private var subscriptions: [String: CBCentral] = [:]
  /// Outbound notification fragments awaiting `CBPeripheralManager.updateValue`
  /// admission, drained opportunistically and from
  /// `peripheralManagerIsReady(toUpdateSubscribers:)`.
  private var pendingNotifications: [String: [Data]] = [:]
  /// Outbound write-without-response fragments awaiting room in CoreBluetooth's
  /// transmit buffer (GATT central role)—the central-role mirror of
  /// `pendingNotifications`, drained opportunistically and from
  /// `peripheralIsReady(toSendWriteWithoutResponse:)`.
  ///
  /// See
  /// `drainCentralWrites` for why this queue is required at all (it's the
  /// actual fix for "sending doesn't work").
  private var pendingCentralWrites: [String: [Data]] = [:]
  /// Peripherals already issued a `connect(_:)` but not yet finished GATT
  /// setup on—guards against duplicate connection attempts across the
  /// repeated `didDiscover` callbacks CoreBluetooth delivers while a
  /// peripheral remains in range.
  private var connectingPeripheralIDs: Set<UUID> = []
  /// Peripherals the connection was yielded to, their nonce having sorted
  /// lower and so won the election.
  ///
  /// See `connectionDecision`, `recheckDeferrals`, and the doc comment of
  /// `DeferredPeer`.
  private var deferredPeripherals: [UUID: DeferredPeer] = [:]
  private var txCharacteristic: CBMutableCharacteristic?
  private var serviceAdded = false

  // MARK: - CoreBluetooth managers

  private var central: CBCentralManager?
  private var peripheralManager: CBPeripheralManager?
  private let queue = DispatchQueue(label: "CoreBluetoothMeshTransport")
  /// Cosmetic only, shown in this device's own log lines.
  ///
  /// Never transmitted: the advertised local name carries the arbitration nonce.
  private let displayName: String
  /// This session's arbitration key.
  ///
  /// Generated
  /// once per `init` (that is, fresh every time `BLEMeshController.enable`
  /// creates a new transport) and advertised verbatim as the local name.
  private let arbitrationNonce: String = CoreBluetoothMeshTransport.makeArbitrationNonce()

  /// ID this device sends in the handshake.
  ///
  /// Any nearby device can read it, so it's random for each session rather than the node's
  /// Reticulum identity. Peers only use it to recognize a second connection.
  private let localIdentity = Data(
    (0..<CoreBluetoothMeshTransport.identityLength).map { _ in UInt8.random(in: .min ... .max) })

  /// Periodic, `didDiscover`-independent liveness check for `deferredPeripherals`.
  ///
  /// See `recheckDeferrals`.
  private var deferralCheckTimer: DispatchSourceTimer?

  // MARK: - Init

  /// - Parameter localName: this device's cosmetic display name, used only
  ///   in its own log lines (for example, "starting dual-role CoreBluetooth..."). No
  ///   longer transmitted or used for arbitration; peers instead see `peripheral.name`,
  ///   the system-cached Bluetooth device name, in their own logs.
  init(localName: String) {
    self.displayName = localName
    super.init()
  }
}

// MARK: - BLEMeshTransport

extension CoreBluetoothMeshTransport: BLEMeshTransport {

  func start() throws {
    Reticulum.log(
      "[BLEMesh] starting dual-role CoreBluetooth (display name \"\(displayName)\", arbitration nonce \(arbitrationNonce))",
      level: .info)
    central = CBCentralManager(delegate: self, queue: queue)
    peripheralManager = CBPeripheralManager(delegate: self, queue: queue)

    // `didDiscover` is not a reliable heartbeat for re-evaluating deferrals:
    // CoreBluetooth does not redeliver it for an already-seen peripheral under
    // `allowDuplicates: false`. `recheckDeferrals` needs its own clock, independent of
    // any delegate callback recurring.
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(
      deadline: .now() + Self.deferralRecheckInterval, repeating: Self.deferralRecheckInterval)
    timer.setEventHandler { [weak self] in self?.recheckDeferrals() }
    timer.resume()
    deferralCheckTimer = timer
  }

  func stop() {
    Reticulum.log("[BLEMesh] stopping CoreBluetooth mesh transport", level: .info)
    central?.stopScan()
    peripheralManager?.stopAdvertising()
    peripheralManager?.removeAllServices()

    deferralCheckTimer?.cancel()
    deferralCheckTimer = nil

    lock.lock()
    let links = Array(centralLinks.values)
    peerLinks = MeshPeerLinks()
    handshakes.removeAll()
    centralLinks.removeAll()
    subscriptions.removeAll()
    pendingNotifications.removeAll()
    pendingCentralWrites.removeAll()
    connectingPeripheralIDs.removeAll()
    deferredPeripherals.removeAll()
    txCharacteristic = nil
    serviceAdded = false
    lock.unlock()

    for link in links {
      central?.cancelPeripheralConnection(link.peripheral)
    }

    central = nil
    peripheralManager = nil
  }

  /// Where a peer's fragments go: its RX characteristic, or a notification to it.
  private enum Route {
    case write(CentralLink)
    case notify(CBCentral)
  }

  private func route(to peer: BLEMeshPeerID) -> Route? {
    lock.withLock {
      switch peerLinks.link(to: peer) {
      case .central(let linkID): return centralLinks[linkID].map(Route.write)
      case .peripheral(let linkID): return subscriptions[linkID].map(Route.notify)
      case nil: return nil
      }
    }
  }

  func maximumPayloadLength(for peer: BLEMeshPeerID) -> Int {
    let length: Int
    switch route(to: peer) {
    case .write(let link):
      length = link.peripheral.maximumWriteValueLength(for: .withoutResponse)
    case .notify(let central): length = central.maximumUpdateValueLength
    case nil: length = 0
    }
    return min(length, 512)  // the longest GATT attribute value, whatever the MTU
  }

  /// Queues one fragment on the peer's oldest link.
  ///
  /// A disconnect can race the call, and Transport treats the throw as a lost packet.
  func send(_ data: Data, to peer: BLEMeshPeerID) throws {
    switch route(to: peer) {
    case .write(let link): try writeAsCentral(data, link: link)
    case .notify(let central): notifyAsPeripheral(data, central: central)
    case nil: throw CoreBluetoothMeshError.unknownPeer
    }
  }

  // MARK: - Handshake results

  private func linkUp(_ link: MeshLink, peer: BLEMeshPeerID) {
    let isFirst = lock.withLock { peerLinks.add(link, to: peer) }
    guard isFirst else { return }
    Reticulum.log("[BLEMesh] mesh link UP with peer \(Self.short(peer))…", level: .notice)
    peerConnected?(peer)
  }

  private func linkDown(_ link: MeshLink) {
    guard let peer = lock.withLock({ peerLinks.remove(link) }) else { return }
    Reticulum.log("[BLEMesh] mesh link DOWN with peer \(Self.short(peer))…", level: .notice)
    peerDisconnected?(peer)
  }
}

// MARK: - Outbound: per-role delivery

extension CoreBluetoothMeshTransport {

  /// GATT central role for this peer: write to its RX characteristic
  /// without response.
  ///
  /// Queues the fragment and kicks off draining. See `drainCentralWrites` for why a blind
  /// write loop drops data here.
  private func writeAsCentral(_ data: Data, link: CentralLink) throws {
    guard link.peripheral.state == .connected else {
      throw CoreBluetoothMeshError.notConnected
    }
    let linkID = link.peripheral.identifier.uuidString
    lock.withLock { pendingCentralWrites[linkID, default: []].append(data) }

    // Serialize draining onto the CoreBluetooth `queue`. The delegate resume
    // callback (peripheralIsReady) already drains there, so dispatching the
    // send-path drain onto the same serial queue guarantees only one drain
    // runs at a time. Otherwise the two could interleave: each peeks the same
    // `first` chunk (writing it twice) and each `removeFirst`s (dropping the
    // next), corrupting the fragment stream.
    queue.async { [weak self] in self?.drainCentralWrites(for: linkID, link: link) }
  }

  /// Pushes queued fragments for `linkID` through
  /// `writeValue(_:for:type: .withoutResponse)` until either the queue
  /// empties or CoreBluetooth's outbound transmit buffer fills up.
  ///
  /// **This is the fix for "receiving works, sending doesn't":** unlike
  /// `CBPeripheralManager.updateValue`—which *tells you* the buffer is
  /// full by returning `false`, exactly what `drainNotifications` already
  /// checks for—`CBPeripheral.writeValue(type: .withoutResponse)` returns
  /// `Void` and, per Apple's own documentation, **silently drops** the
  /// write if the transmit buffer has no room: no error, no thrown
  /// exception, no delegate callback, nothing observable at all. The
  /// previous code wrote every chunk in a tight blind loop, so anything
  /// past whatever fit in CoreBluetooth's internal queue (in practice,
  /// often just the first chunk of the first packet after connecting)
  /// vanished without a trace—invisible on the sending side (the call
  /// "succeeded") and invisible on the receiving side (nothing ever
  /// arrived to log). Receiving was never affected because it's purely
  /// passive—driven by `didUpdateValueFor`/`didReceiveWrite` callbacks
  /// the *remote* side's send triggers, with no local transmit buffer
  /// in the loop.
  ///
  /// The fix is to do for central-role writes exactly what
  /// `drainNotifications` already correctly does for peripheral-role
  /// notifications: check `canSendWriteWithoutResponse` before every
  /// write, stop the instant it goes `false`, and resume from
  /// `peripheralIsReady(toSendWriteWithoutResponse:)`—the delegate
  /// callback CoreBluetooth fires exactly when buffer space frees up.
  private func drainCentralWrites(for linkID: String, link: CentralLink) {
    while true {
      guard link.peripheral.state == .connected else {
        lock.lock()
        pendingCentralWrites.removeValue(forKey: linkID)
        lock.unlock()
        return
      }
      guard link.peripheral.canSendWriteWithoutResponse else { return }

      lock.lock()
      let next = pendingCentralWrites[linkID]?.first
      lock.unlock()

      guard let next else { return }
      link.peripheral.writeValue(next, for: link.rxChar, type: .withoutResponse)

      lock.lock()
      if pendingCentralWrites[linkID]?.isEmpty == false {
        pendingCentralWrites[linkID]?.removeFirst()
      }
      lock.unlock()
    }
  }

  /// GATT peripheral role for this peer: notify it on the local TX
  /// characteristic.
  ///
  /// Queues the fragment and kicks off draining—see
  /// `drainNotifications`.
  private func notifyAsPeripheral(_ data: Data, central: CBCentral) {
    let linkID = central.identifier.uuidString
    lock.withLock { pendingNotifications[linkID, default: []].append(data) }

    // Same serialization as writeAsCentral: drainNotifications also runs from
    // peripheralManagerIsReady on `queue`, so dispatch here too—otherwise a
    // concurrent send-path drain and delegate-resume drain duplicate/drop
    // notification fragments.
    queue.async { [weak self] in self?.drainNotifications(for: linkID, to: central) }
  }

  /// Pushes queued fragments for `linkID` through `updateValue` until either the
  /// queue empties or CoreBluetooth's transmit buffer fills up.
  /// `updateValue` returning `false` means "try again later", so draining stops
  /// and waits for `peripheralManagerIsReady(toUpdateSubscribers:)` to resume,
  /// rather than busy-spinning or dropping data.
  private func drainNotifications(for linkID: String, to central: CBCentral) {
    guard let pm = peripheralManager else { return }
    while true {
      lock.lock()
      let next = pendingNotifications[linkID]?.first
      let txChar = txCharacteristic
      lock.unlock()

      guard let next, let txChar else { return }
      guard pm.updateValue(next, for: txChar, onSubscribedCentrals: [central]) else { return }

      lock.lock()
      if pendingNotifications[linkID]?.isEmpty == false {
        pendingNotifications[linkID]?.removeFirst()
      }
      lock.unlock()
    }
  }
}

// MARK: - CBCentralManagerDelegate (central role: find + link to mesh peripherals)

extension CoreBluetoothMeshTransport: CBCentralManagerDelegate {

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    Reticulum.log("[BLEMesh] central radio: \(Self.describe(central.state))", level: .info)
    radioStateHandler?(central.state)
    guard central.state == .poweredOn else {
      dropCentralLinks()
      return
    }
    Reticulum.log(
      "[BLEMesh] scanning for nearby mesh peers (service \(Self.meshSvcUUID.uuidString.prefix(8))…)",
      level: .info)
    central.scanForPeripherals(
      withServices: [Self.meshSvcUUID],
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
    )
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi: NSNumber
  ) {
    let linkID = peripheral.identifier.uuidString
    // The advertised local name is a RetiOS peer's arbitration nonce, never a human-readable
    // name. For logging,
    // `peripheral.name` (the system-cached Bluetooth device name) is the
    // only identity left to show; "unnamed" only as a last resort.
    let peerNonce = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
    let peerDisplayName = peripheral.name ?? "unnamed"

    let decision: ConnectionDecision? = lock.withLock {
      guard centralLinks[linkID] == nil,
        !connectingPeripheralIDs.contains(peripheral.identifier),
        !isLinkedElsewhere(deferredPeripherals[peripheral.identifier])
      else { return nil }
      let decision = connectionDecision(
        for: peripheral, peerNonce: peerNonce, peerDisplayName: peerDisplayName)
      if decision == .connect { connectingPeripheralIDs.insert(peripheral.identifier) }
      return decision
    }

    switch decision {
    case .connect:
      Reticulum.log(
        "[BLEMesh] discovered peer \(Self.short(linkID))… (\"\(peerDisplayName)\", RSSI \(rssi)) — connecting",
        level: .info)
      peripheral.delegate = self
      central.connect(peripheral, options: nil)
      scheduleConnectTimeout(for: peripheral)
    case .defer:
      // Their nonce sorted lower and won the election for this pair—they'll
      // dial in (this device is advertising and the peer is scanning
      // too). Logged at .info since this is the expected steady-state
      // for roughly half of all pairings, not an anomaly.
      Reticulum.log(
        "[BLEMesh] discovered peer \(Self.short(linkID))… (\"\(peerDisplayName)\", RSSI \(rssi)) — yielding the connection to them (nonce sorts higher)",
        level: .info)
    case nil: break
    }
  }

  /// Whether the handshake found this peer on another link that's still up.
  ///
  /// Must be called with `lock` held.
  private func isLinkedElsewhere(_ deferred: DeferredPeer?) -> Bool {
    deferred?.linkedPeer.map { peerLinks.link(to: $0) != nil } ?? false
  }

  /// Decides whether this device should dial out to a newly discovered peer or
  /// wait to be dialed.
  ///
  /// Must be called with `lock` held; mutates `deferredPeripherals`.
  ///
  /// The self-heal belongs to `recheckDeferrals`' timer, not here. Self-healing inline
  /// runs only when `didDiscover` fires again, which CoreBluetooth routinely never does
  /// once a peripheral has been reported under `allowDuplicates: false`, so a deferral
  /// recorded here is revisited on a clock instead.
  private func connectionDecision(
    for peripheral: CBPeripheral, peerNonce: String, peerDisplayName: String
  ) -> ConnectionDecision {
    let id = peripheral.identifier
    let decision = Self.arbitrationDecision(ourNonce: arbitrationNonce, peerNonce: peerNonce)

    switch decision {
    case .connect:
      // Deliberately asymmetric with the tie case: exactly one side of
      // any pair with distinct nonces gets `.connect` here, and a tie
      // must make *both* sides defer—see `deferralTimeout`'s doc
      // comment for why "both connect" would be the one outcome to
      // avoid.
      deferredPeripherals.removeValue(forKey: id)
    case .defer:
      if deferredPeripherals[id] == nil {
        deferredPeripherals[id] = DeferredPeer(
          peripheral: peripheral, displayName: peerDisplayName, since: Date())
      }
    }
    return decision
  }

  /// Watchdog for a single `central.connect(_:)` attempt.
  ///
  /// CoreBluetooth needs one imposed from outside: it has none of its own and can go
  /// silent indefinitely, calling neither `didConnect` nor `didFailToConnect`. See the
  /// doc comment of `connectTimeout`.
  ///
  /// Runs on `queue`—the same serial queue every delegate callback lands
  /// on—so there's no race with a legitimate `didConnect`/
  /// `didFailToConnect` arriving right around the deadline. Checks
  /// `peripheral.state` in addition to `connectingPeripheralIDs`
  /// deliberately: `didConnect` doesn't clear that set itself (GATT
  /// service/characteristic discovery does, on success or
  /// `abandonCentralLink`), so without the state check this watchdog could
  /// misfire mid-handshake and cancel a connection that's actually
  /// progressing just fine.
  private func scheduleConnectTimeout(for peripheral: CBPeripheral) {
    let id = peripheral.identifier
    queue.asyncAfter(deadline: .now() + Self.connectTimeout) { [weak self] in
      guard let self else { return }

      lock.lock()
      let stillPending = connectingPeripheralIDs.contains(id) && peripheral.state != .connected
      if stillPending {
        connectingPeripheralIDs.remove(id)
        deferredPeripherals.removeValue(forKey: id)
      }
      lock.unlock()

      guard stillPending else { return }
      Reticulum.log(
        "[BLEMesh] connection attempt to \(Self.short(id.uuidString))… produced neither success nor failure within \(Int(Self.connectTimeout))s — CoreBluetooth's `connect` has no timeout of its own, so cancelling it ourselves; will retry on rediscovery",
        level: .warning)
      central?.cancelPeripheralConnection(peripheral)
    }
  }

  /// Periodic, `didDiscover`-independent self-heal for `deferredPeripherals`.
  ///
  /// It cannot live inside `connectionDecision`, which runs only from `didDiscover`.
  ///
  /// Runs every `deferralRecheckInterval` on `queue`;
  /// promotes any peer that's been waiting past `deferralTimeout` to
  /// "connect ourselves", on the theory that the side that should have
  /// dialed in by now (the election's actual winner) is stuck—most
  /// likely on exactly the silent-`connect`-hang `scheduleConnectTimeout`
  /// guards against on *their* end.
  private func recheckDeferrals() {
    lock.lock()
    let now = Date()
    var promoted: [DeferredPeer] = []
    for (id, deferred) in deferredPeripherals
    where now.timeIntervalSince(deferred.since) >= Self.deferralTimeout
      && !isLinkedElsewhere(deferred)
    {
      guard centralLinks[id.uuidString] == nil, !connectingPeripheralIDs.contains(id) else {
        // A link formed (or is forming) some other way in the
        // meantime—for example, the peer dialled in as planned, or a
        // prior `recheckDeferrals` tick already promoted this one.
        // Nothing left to heal.
        deferredPeripherals.removeValue(forKey: id)
        continue
      }
      deferredPeripherals.removeValue(forKey: id)
      connectingPeripheralIDs.insert(id)
      promoted.append(deferred)
    }
    lock.unlock()

    for deferred in promoted {
      Reticulum.log(
        "[BLEMesh] peer \(Self.short(deferred.peripheral.identifier.uuidString))… (\"\(deferred.displayName)\") hasn't connected to us within \(Int(Self.deferralTimeout))s of yielding to them — connecting ourselves instead",
        level: .info)
      deferred.peripheral.delegate = self
      central?.connect(deferred.peripheral, options: nil)
      scheduleConnectTimeout(for: deferred.peripheral)
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    Reticulum.log(
      "[BLEMesh] GATT-connected to \(Self.short(peripheral.identifier.uuidString))… — discovering mesh service",
      level: .info)
    peripheral.discoverServices([Self.meshSvcUUID])
  }

  func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    Reticulum.log(
      "[BLEMesh] failed to connect to \(Self.short(peripheral.identifier.uuidString))…: \(error?.localizedDescription ?? "no error reported")",
      level: .warning)
    lock.lock()
    connectingPeripheralIDs.remove(peripheral.identifier)
    deferredPeripherals.removeValue(forKey: peripheral.identifier)
    lock.unlock()
    // CoreBluetooth keeps scanning (it is never stopped); if the peer is
    // still advertising it'll surface again via `didDiscover`, and
    // `connectionDecision` re-runs the election from scratch.
  }

  /// Forgets every central-role link.
  ///
  /// Below .poweredOn every `CBPeripheral` becomes invalid without a disconnect
  /// callback. A link left in the table would make a returning peer look
  /// already linked, so it would never reconnect.
  private func dropCentralLinks() {
    lock.lock()
    let dropped = Array(centralLinks.keys)
    centralLinks.removeAll()
    pendingCentralWrites.removeAll()
    connectingPeripheralIDs.removeAll()
    deferredPeripherals.removeAll()
    lock.unlock()
    for linkID in dropped { linkDown(.central(linkID)) }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    let linkID = peripheral.identifier.uuidString
    Reticulum.log(
      "[BLEMesh] GATT link to \(Self.short(linkID))… dropped\(error.map { ": \($0.localizedDescription)" } ?? "")",
      level: .notice)

    // `deferredPeripherals` stays: a duplicate link dropped by `didReadIdentity` waits there.
    lock.lock()
    connectingPeripheralIDs.remove(peripheral.identifier)
    centralLinks.removeValue(forKey: linkID)
    pendingCentralWrites.removeValue(forKey: linkID)
    lock.unlock()

    linkDown(.central(linkID))
    // No explicit reconnect loop: scanning never stops, so a peer that
    // wanders back into range is rediscovered and relinked automatically
    //—the same passive-recovery model AutoInterface relies on for its
    // UDP peer table.
  }
}

// MARK: - CBPeripheralDelegate (GATT setup + inbound bytes for central-role links)

extension CoreBluetoothMeshTransport: CBPeripheralDelegate {

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    let linkID = peripheral.identifier.uuidString
    guard error == nil,
      let service = peripheral.services?.first(where: { $0.uuid == Self.meshSvcUUID })
    else {
      Reticulum.log(
        "[BLEMesh] \(Self.short(linkID))… has no mesh service — abandoning link\(error.map { ": \($0.localizedDescription)" } ?? "")",
        level: .warning)
      abandonCentralLink(to: peripheral)
      return
    }
    peripheral.discoverCharacteristics(
      [Self.meshRxUUID, Self.meshTxUUID, Self.meshIdentityUUID], for: service)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    let characteristics = service.characteristics ?? []
    let linkID = peripheral.identifier.uuidString
    guard error == nil,
      let rx = characteristics.first(where: { $0.uuid == Self.meshRxUUID }),
      let tx = characteristics.first(where: { $0.uuid == Self.meshTxUUID }),
      let identity = characteristics.first(where: { $0.uuid == Self.meshIdentityUUID })
    else {
      Reticulum.log(
        "[BLEMesh] \(Self.short(linkID))… missing mesh characteristics — abandoning link\(error.map { ": \($0.localizedDescription)" } ?? "")",
        level: .warning)
      abandonCentralLink(to: peripheral)
      return
    }

    lock.lock()
    connectingPeripheralIDs.remove(peripheral.identifier)
    centralLinks[linkID] = CentralLink(peripheral: peripheral, rxChar: rx, txChar: tx)
    lock.unlock()
    peripheral.readValue(for: identity)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let linkID = peripheral.identifier.uuidString
    if characteristic.uuid == Self.meshIdentityUUID {
      didReadIdentity(error == nil ? characteristic.value : nil, from: peripheral)
    } else if characteristic.uuid == Self.meshTxUUID, error == nil,
      let data = characteristic.value,
      let peer = lock.withLock({ peerLinks.peer(on: .central(linkID)) })
    {
      peerDataHandler?(peer, data)
    }
  }

  /// Drops a link to a peer that already has one, as ble-reticulum does
  /// (`BLEInterface.py:1023`), and otherwise subscribes to it.
  private func didReadIdentity(_ identity: Data?, from peripheral: CBPeripheral) {
    let linkID = peripheral.identifier.uuidString
    guard let identity, identity.count == Self.identityLength else {
      Reticulum.log(
        "[BLEMesh] \(Self.short(linkID))… sent no valid mesh identity — abandoning link",
        level: .warning)
      abandonCentralLink(to: peripheral)
      return
    }
    let peer = identity.hexString

    lock.lock()
    let isDuplicate = peerLinks.link(to: peer) != nil
    if isDuplicate {
      // Each address rotation makes the peer a new peripheral, so keep only the latest.
      deferredPeripherals = deferredPeripherals.filter { $0.value.linkedPeer != peer }
      deferredPeripherals[peripheral.identifier] = DeferredPeer(
        peripheral: peripheral, displayName: peripheral.name ?? "unnamed", since: Date(),
        linkedPeer: peer)
    } else {
      centralLinks[linkID]?.peer = peer
    }
    let link = centralLinks[linkID]
    lock.unlock()

    if isDuplicate {
      Reticulum.log(
        "[BLEMesh] \(Self.short(linkID))… is peer \(Self.short(peer))…, already linked — dropping the duplicate",
        level: .info)
      abandonCentralLink(to: peripheral)
    } else if let link {
      peripheral.setNotifyValue(true, for: link.txChar)
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let link = lock.withLock { centralLinks[peripheral.identifier.uuidString] }
    guard error == nil, characteristic.isNotifying, let link else {
      Reticulum.log(
        "[BLEMesh] notify enable failed\(error.map { ": \($0)" } ?? "") — abandoning link",
        level: .error)
      abandonCentralLink(to: peripheral)
      return
    }
    peripheral.writeValue(localIdentity, for: link.rxChar, type: .withResponse)
  }

  /// The handshake is the only write sent with a response.
  func peripheral(
    _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
  ) {
    let linkID = peripheral.identifier.uuidString
    guard error == nil, let peer = lock.withLock({ centralLinks[linkID]?.peer }) else {
      Reticulum.log(
        "[BLEMesh] \(Self.short(linkID))… refused the handshake\(error.map { ": \($0.localizedDescription)" } ?? "") — abandoning link",
        level: .warning)
      abandonCentralLink(to: peripheral)
      return
    }
    linkUp(.central(linkID), peer: peer)
  }

  /// CoreBluetooth's transmit buffer has drained enough to accept more
  /// write-without-response data—the central-role mirror of
  /// `peripheralManagerIsReady(toUpdateSubscribers:)`, and the other half
  /// of the `drainCentralWrites` fix (see its doc comment for the full
  /// story of why this callback existing—and previously going
  /// unimplemented—*is* the "sending doesn't work" bug).
  func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
    let linkID = peripheral.identifier.uuidString
    guard let link = lock.withLock({ centralLinks[linkID] }) else { return }
    drainCentralWrites(for: linkID, link: link)
  }

  /// GATT setup didn't complete—drop the half-formed link bookkeeping and
  /// let CoreBluetooth tear the connection down.
  ///
  /// No `peerConnected` was
  /// ever fired for it, so no `peerDisconnected` is owed either.
  private func abandonCentralLink(to peripheral: CBPeripheral) {
    lock.lock()
    connectingPeripheralIDs.remove(peripheral.identifier)
    lock.unlock()
    central?.cancelPeripheralConnection(peripheral)
  }
}

// MARK: - CBPeripheralManagerDelegate (peripheral role: advertise, accept writes, manage subscribers)

extension CoreBluetoothMeshTransport: CBPeripheralManagerDelegate {

  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
    Reticulum.log("[BLEMesh] peripheral radio: \(Self.describe(peripheral.state))", level: .info)

    // Below .poweredOn CoreBluetooth clears the published service and its
    // subscribers without an unsubscribe callback, so both are rebuilt here.
    lock.lock()
    let alreadyAdded = serviceAdded
    serviceAdded = peripheral.state == .poweredOn
    var dropped: [String] = []
    if peripheral.state != .poweredOn {
      dropped = Array(subscriptions.keys)
      subscriptions.removeAll()
      handshakes.removeAll()
      pendingNotifications.removeAll()
      txCharacteristic = nil
    }
    lock.unlock()
    for linkID in dropped { linkDown(.peripheral(linkID)) }

    radioStateHandler?(peripheral.state)
    guard peripheral.state == .poweredOn, !alreadyAdded else { return }

    Reticulum.log(
      "[BLEMesh] publishing mesh GATT service \(Self.meshSvcUUID.uuidString.prefix(8))…",
      level: .info)

    let rx = CBMutableCharacteristic(
      type: Self.meshRxUUID,
      properties: [.write, .writeWithoutResponse],
      value: nil,
      permissions: [.writeable]
    )
    let tx = CBMutableCharacteristic(
      type: Self.meshTxUUID,
      properties: [.notify],
      value: nil,
      permissions: []
    )
    let identity = CBMutableCharacteristic(
      type: Self.meshIdentityUUID,
      properties: [.read],
      value: localIdentity,
      permissions: [.readable]
    )

    lock.lock()
    txCharacteristic = tx
    lock.unlock()

    let service = CBMutableService(type: Self.meshSvcUUID, primary: true)
    service.characteristics = [rx, tx, identity]
    peripheral.add(service)
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?
  ) {
    if let error {
      Reticulum.log("[BLEMesh] failed to publish mesh service: \(error)", level: .error)
      return
    }
    Reticulum.log(
      "[BLEMesh] mesh service published — advertising as \"\(displayName)\" (nonce \(arbitrationNonce))",
      level: .info)
    peripheral.startAdvertising([
      CBAdvertisementDataServiceUUIDsKey: [Self.meshSvcUUID],
      CBAdvertisementDataLocalNameKey: arbitrationNonce,
    ])
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didStartAdvertising error: Error?) {
    if let error {
      Reticulum.log(
        "[BLEMesh] failed to start advertising: \(error.localizedDescription)", level: .error)
    } else {
      Reticulum.log("[BLEMesh] advertising mesh service to nearby peers", level: .info)
    }
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]
  ) {
    for request in requests where request.characteristic.uuid == Self.meshRxUUID {
      guard let value = request.value else { continue }
      let linkID = request.central.identifier.uuidString
      if let peer = lock.withLock({ peerLinks.peer(on: .peripheral(linkID)) }) {
        peerDataHandler?(peer, value)
      } else if value.count == Self.identityLength {
        lock.withLock { handshakes[linkID] = value.hexString }
        peripheralLinkMayBeUp(linkID)
      }
    }
    // ATT requires every batched request to be acknowledged exactly once;
    // since all well-formed writes are accepted uniformly, responding to the
    // first with `.success` satisfies the whole batch (per
    // `CBPeripheralManagerDelegate.peripheralManager(_:didReceiveWrite:)`).
    if let first = requests.first {
      peripheral.respond(to: first, withResult: .success)
    }
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    central: CBCentral,
    didSubscribeTo characteristic: CBCharacteristic
  ) {
    guard characteristic.uuid == Self.meshTxUUID else { return }
    let linkID = central.identifier.uuidString
    lock.withLock { subscriptions[linkID] = central }
    peripheralLinkMayBeUp(linkID)
  }

  /// A central is linked once it has both subscribed and sent its ID, in either order.
  private func peripheralLinkMayBeUp(_ linkID: String) {
    let peer = lock.withLock { subscriptions[linkID] == nil ? nil : handshakes[linkID] }
    if let peer { linkUp(.peripheral(linkID), peer: peer) }
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    central: CBCentral,
    didUnsubscribeFrom characteristic: CBCharacteristic
  ) {
    guard characteristic.uuid == Self.meshTxUUID else { return }
    let linkID = central.identifier.uuidString

    lock.lock()
    subscriptions.removeValue(forKey: linkID)
    handshakes.removeValue(forKey: linkID)
    pendingNotifications.removeValue(forKey: linkID)
    lock.unlock()

    linkDown(.peripheral(linkID))
  }

  func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
    lock.lock()
    let snapshot = subscriptions
    lock.unlock()

    for (linkID, central) in snapshot {
      drainNotifications(for: linkID, to: central)
    }
  }
}

// MARK: - Errors

enum CoreBluetoothMeshError: Error, LocalizedError {
  case unknownPeer
  case notConnected

  var errorDescription: String? {
    switch self {
    case .unknownPeer: return "Unknown mesh peer"
    case .notConnected: return "Mesh peer link is not connected"
    }
  }
}
