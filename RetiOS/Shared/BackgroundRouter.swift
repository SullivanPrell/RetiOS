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
import ReticulumSwift

/// The background node's LXMF router (RI-09 phase 2, D5): the only one while the app attaches
/// through the node, so the user's delivery destination has one owner.
///
/// It writes what it receives to the App Group inbox and each outbound state change to
/// `states`, and the app imports both. `@unchecked Sendable`: the router calls back from
/// ReticulumSwift's threads, and every mutable field is read and written under `lock`.
final class BackgroundRouter: @unchecked Sendable {
  /// Work the schedule says is due.
  enum Work: Equatable { case announce, sync }

  /// How often the node syncs from the propagation node while the app is closed.
  static let syncInterval: TimeInterval = 3_600

  private let transport: Transport
  private let paths: BackgroundMessaging.Paths
  private let recall: @Sendable (Data) -> Identity?
  private let lock = NSLock()

  private var storedRouter: LXMRouter?
  private var storedIdentity: Identity?
  private var storedDeliveryHash: Data?
  private var config = BackgroundMessaging.Config()
  private var lastAnnounce: Date?
  private var lastSync: Date?
  private var lastOnline: Set<String> = []
  private var unannounced: [(sender: String, preview: String, peerHash: String)] = []
  private var flushScheduled = false

  /// Posts a message banner: sender name, preview, sender's delivery hash in hex.
  var notify: ((String, String, String) -> Void)? {
    get { lock.withLock { storedNotify } }
    set { lock.withLock { storedNotify = newValue } }
  }
  private var storedNotify: ((String, String, String) -> Void)?

  var router: LXMRouter? { lock.withLock { storedRouter } }
  var deliveryHash: Data? { lock.withLock { storedDeliveryHash } }

  init(
    transport: Transport, paths: BackgroundMessaging.Paths,
    recall: (@Sendable (Data) -> Identity?)? = nil
  ) {
    self.transport = transport
    self.paths = paths
    self.recall = recall ?? { [weak transport] in transport?.recall(identity: $0) }
  }

  /// Reads the config, and registers the delivery destination once the identity copy exists.
  ///
  /// - Returns: Whether the router runs.
  @discardableResult
  func reload() -> Bool {
    let config = BackgroundMessaging.readConfig(paths)
    lock.withLock { self.config = config }
    if let router, let hash = deliveryHash {
      router.setDisplayName(config.displayName, forDestinationHash: hash)
      router.setOutboundPropagationNode(
        config.propagationNode.flatMap { RNIDEncoding.hexDecode($0) })
      return true
    }
    guard let identity = try? Identity.read(fromFile: paths.identity) else { return false }

    let router = LXMRouter(transport: transport)
    try? FileManager.default.createDirectory(at: paths.lxmf, withIntermediateDirectories: true)
    router.storagePath = paths.lxmf.path
    router.messagePath = paths.lxmf.path
    guard
      let delivery = try? router.register(
        identity: identity, transport: transport, displayName: config.displayName,
        stampValue: config.stampValue)
    else { return false }
    router.setOutboundPropagationNode(config.propagationNode.flatMap { RNIDEncoding.hexDecode($0) })
    router.onMessageReceived = { [weak self] in self?.received($0) }
    lock.withLock {
      storedRouter = router
      storedIdentity = identity
      storedDeliveryHash = delivery.hash
    }
    return true
  }

  // MARK: - Requests

  func handle(_ request: BackgroundMessaging.Request) -> BackgroundMessaging.Reply {
    if request == .reload { return reload() ? .init() : .notRunning }
    guard let router, let hash = deliveryHash, let identity = lock.withLock({ storedIdentity })
    else {
      return .notRunning
    }
    switch request {
    case .send(let destination, let title, let content):
      return send(to: destination, title: title, content: content, from: identity, via: router)
    case .announce:
      try? router.announce(destinationHash: hash)
      lock.withLock { lastAnnounce = Date() }
    case .sync:
      router.requestMessagesFromPropagationNode(identity: identity)
      lock.withLock { lastSync = Date() }
    case .cancelSync:
      router.cancelPropagationNodeRequests()
    case .syncState:
      return .init(
        syncState: "\(router.propagationTransferState)",
        syncProgress: router.propagationTransferProgress)
    case .reload:
      break
    }
    return .init()
  }

  private func send(
    to destinationHash: Data, title: String, content: String, from identity: Identity,
    via router: LXMRouter
  ) -> BackgroundMessaging.Reply {
    // As the app's own send: ask for the peer's path and fail this attempt.
    guard let peer = recall(destinationHash) else {
      try? transport.requestPath(for: destinationHash)
      return .unknownPeer
    }
    do {
      let source = try Destination(
        identity: identity, direction: .in, kind: .single, appName: "lxmf",
        aspects: ["delivery"])
      let destination = try Destination(
        identity: peer, direction: .in, kind: .single, appName: "lxmf", aspects: ["delivery"])
      let message = LXMessage(
        destination: destination, source: source, content: content, title: title)
      let states = paths.states
      message.onStateChange = { message in
        guard let hash = message.hash else { return }
        try? BackgroundMessaging.drop(
          Data([message.state.rawValue]), at: states.appendingPathComponent(hash.hexString))
        BackgroundMessaging.postChanged()
      }
      try router.send(message)
      return .init(messageHash: message.hash)
    } catch {
      return .init(error: "\(error)")
    }
  }

  // MARK: - Inbound

  private func received(_ message: LXMessage) {
    guard let hash = message.hash, let packed = message.packed else { return }
    try? BackgroundMessaging.drop(
      packed, at: paths.inbox.appendingPathComponent(hash.hexString + ".lxm"))
    BackgroundMessaging.postChanged()

    let peerHash = message.sourceHash.hexString
    let name =
      displayNameFromAppData(transport.recallAppData(forDestination: message.sourceHash))
      ?? "\(peerHash.prefix(8))…"
    let schedule = lock.withLock {
      unannounced.append((name, message.contentAsString ?? "", peerHash))
      defer { flushScheduled = true }
      return !flushScheduled
    }
    if schedule {
      DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
        self?.flushNotifications()
      }
    }
  }

  /// Posts what arrived since the last flush: one banner each, or one summary for a burst
  /// such as a propagation sync, as the app's own ingest does.
  func flushNotifications() {
    let (batch, notify) = lock.withLock {
      defer {
        unannounced.removeAll()
        flushScheduled = false
      }
      return (unannounced, storedNotify)
    }
    guard let notify, !batch.isEmpty else { return }
    if batch.count > 3 {
      let senders = Set(batch.map(\.sender))
      let who = senders.count == 1 ? senders.first ?? "" : "\(senders.count) contacts"
      notify(who, "\(batch.count) new messages", batch.last?.peerHash ?? "")
    } else {
      for item in batch { notify(item.sender, item.preview, item.peerHash) }
    }
  }

  // MARK: - Schedule

  /// What's due, given the names of the interfaces online now; records it as done.
  ///
  /// It announces once an interface is up to carry the announce, again whenever one comes
  /// back (a backbone forgets paths through a connection that dropped), and on the interval.
  /// It syncs on `syncInterval` when a propagation node is set.
  func due(online: Set<String>, now: Date) -> [Work] {
    lock.withLock {
      guard storedRouter != nil else { return [] }
      var work: [Work] = []
      let cameOnline = !online.subtracting(lastOnline).isEmpty
      lastOnline = online
      let announceDue = lastAnnounce.map { now.timeIntervalSince($0) >= config.announceInterval }
      if config.announce, !online.isEmpty, cameOnline || announceDue ?? true {
        work.append(.announce)
        lastAnnounce = now
      }
      let syncDue = lastSync.map { now.timeIntervalSince($0) >= Self.syncInterval }
      if config.propagationNode != nil, !online.isEmpty, syncDue ?? true {
        work.append(.sync)
        lastSync = now
      }
      return work
    }
  }
}
