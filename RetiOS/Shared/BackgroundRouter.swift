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

  /// The least time between syncs when the phone keeps waking: each one opens a stamped link.
  static let wakeSyncInterval: TimeInterval = 300

  private let transport: Transport
  private let paths: BackgroundMessaging.Paths
  private let recall: @Sendable (Data) -> Identity?
  private let answered: @Sendable (Data) -> Bool
  /// The RRC rooms the user keeps connected.
  let chats: ChatHolder?
  private let lock = NSLock()

  private var storedRouter: LXMRouter?
  private var storedIdentity: Identity?
  private var storedDelivery: Destination?
  private var telephonyHash: Data?
  private var lastMissedCall: Date?
  private var config = BackgroundMessaging.Config()
  private var lastAnnounce: Date?
  private var lastSync: Date?
  private var lastOnline: Set<String> = []
  private var syncOnWake = false
  private var asleep = false
  private var storedSleeps = 0
  private var unannounced: [(sender: String, preview: String, peerHash: String)] = []
  private var flushScheduled = false

  /// Posts a message banner: sender name, preview, sender's delivery hash in hex.
  var notify: ((String, String, String) -> Void)? {
    get { lock.withLock { storedNotify } }
    set { lock.withLock { storedNotify = newValue } }
  }
  private var storedNotify: ((String, String, String) -> Void)?

  /// Posts a missed-call notice.
  ///
  /// The caller is unknown: LXST names it only on a link the app answers.
  var missedCall: (() -> Void)? {
    get { lock.withLock { storedMissedCall } }
    set { lock.withLock { storedMissedCall = newValue } }
  }
  private var storedMissedCall: (() -> Void)?

  /// How long the app has to answer a call before the node reports it missed.
  ///
  /// An unanswered link request leaves the link table after its proof timeout, about 6 s for a
  /// local client.
  var answerWindow: TimeInterval = 15

  var router: LXMRouter? { lock.withLock { storedRouter } }
  var deliveryHash: Data? { lock.withLock { storedDelivery?.hash } }

  init(
    transport: Transport, paths: BackgroundMessaging.Paths,
    recall: (@Sendable (Data) -> Identity?)? = nil,
    answered: (@Sendable (Data) -> Bool)? = nil,
    chats: ChatHolder? = nil
  ) {
    self.transport = transport
    self.chats = chats
    self.paths = paths
    self.recall = recall ?? { [weak transport] in transport?.recall(identity: $0) }
    // A link the app proved stays in the link table, validated, until it goes stale.
    self.answered =
      answered ?? { [weak transport] in
        transport?.linkRoute(for: $0)?.validated == true
      }
  }

  /// Reads the config, and registers the delivery destination once the identity copy exists.
  ///
  /// An identity imported in the app changes the copy while this runs, which starts a new router.
  ///
  /// - Returns: Whether the router runs.
  @discardableResult
  func reload() -> Bool {
    let config = BackgroundMessaging.readConfig(paths)
    lock.withLock { self.config = config }
    let identity = try? Identity.read(fromFile: paths.identity)
    if let identity {
      chats?.update(
        hubs: config.heldChats ?? [], nickname: config.chatNickname, identity: identity)
    }
    let replaced = lock.withLock { () -> Destination? in
      guard let identity, let storedIdentity, storedIdentity.hash != identity.hash else {
        return nil
      }
      defer { (storedRouter, storedDelivery, lastAnnounce) = (nil, nil, nil) }
      return storedDelivery
    }
    if let replaced { transport.deregister(destination: replaced) }
    if let router, let hash = deliveryHash {
      router.setDisplayName(config.displayName, forDestinationHash: hash)
      router.setOutboundPropagationNode(
        config.propagationNode.flatMap { RNIDEncoding.hexDecode($0) })
      return true
    }
    guard let identity else { return false }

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
      storedDelivery = delivery
      // LXST's `lxst.telephony`, which the app registers for calls.
      telephonyHash = Destination.hash(identity: identity, appName: "lxst", aspects: ["telephony"])
    }
    transport.onLinkRequest = { [weak self] in self?.linkRequested(to: $0, linkID: $1) }
    return true
  }

  // MARK: - Calls

  /// Reports the call missed when the app hasn't proved the link by the end of the window:
  /// suspended or closed, it can't.
  private func linkRequested(to destination: Data, linkID: Data) {
    guard destination == lock.withLock({ telephonyHash }) else { return }
    DispatchQueue.global().asyncAfter(deadline: .now() + answerWindow) { [weak self] in
      guard let self, !self.answered(linkID) else { return }
      let post = self.lock.withLock { () -> (() -> Void)? in
        // A caller's retries are one call.
        if let last = self.lastMissedCall, Date().timeIntervalSince(last) < 60 { return nil }
        self.lastMissedCall = Date()
        return self.storedMissedCall
      }
      post?()
    }
  }

  // MARK: - Requests

  func handle(_ request: BackgroundMessaging.Request) -> BackgroundMessaging.Reply {
    if request == .reload { return reload() ? .init() : .notRunning }
    if case .holdChats(let hold) = request {
      chats?.hold(hold)
      return .init()
    }
    guard let router, let hash = deliveryHash, let identity = lock.withLock({ storedIdentity })
    else {
      return .notRunning
    }
    switch request {
    case .send(let destination, let title, let content, let attachments):
      return send(
        to: destination, title: title, content: content, attachments: attachments,
        from: identity, via: router)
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
    case .dropPath(let destination, let cancelling):
      if let cancelling { router.cancelOutbound(messageID: cancelling) }
      transport.dropPath(for: destination)
      try? transport.requestPath(for: destination)
    case .reload, .wake, .holdChats:
      // `.wake` waits for dials, so the extension runs it on its gateway queue.
      break
    }
    return .init()
  }

  private func send(
    to destinationHash: Data, title: String, content: String,
    attachments: MessageAttachments?, from identity: Identity, via router: LXMRouter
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
        destination: destination, source: source, content: content, title: title,
        fields: attachments?.fields ?? [:])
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

  // MARK: - Sleep

  /// How many times the node has slept, for the debug row.
  var sleeps: Int { lock.withLock { storedSleeps } }

  /// The interfaces the node dials: not the app's socket or the app's own connection.
  private var gateways: [any Interface] {
    transport.interfaces.filter {
      !($0 is PosixTCPServer) && !transport.isLocalClientInterface($0)
    }
  }

  /// The gateways that are connected now.
  var onlineGateways: Set<String> { Set(gateways.filter(\.isOnline).map(\.name)) }

  /// Hangs up the gateways, whose traffic would wake the phone again.
  ///
  /// They stay registered, so the paths learned through them survive. They stay connected while
  /// the user keeps an RRC room connected: its hub stores nothing for a member who hangs up.
  func sleep() {
    guard lock.withLock({ config.heldChats ?? [] }).isEmpty else { return }
    for gateway in gateways { gateway.stop() }
    lock.withLock {
      lastOnline = []
      syncOnWake = true
      asleep = true
      storedSleeps += 1
    }
  }

  /// Redials the gateways after a sleep, waiting for each first dial to connect or fail.
  ///
  /// - Returns: Whether it redialed: a start on a connected gateway would replace its connection.
  @discardableResult
  func wake() -> Bool {
    let slept = lock.withLock {
      defer { asleep = false }
      return asleep
    }
    guard slept else { return false }
    let gateways = gateways
    DispatchQueue.concurrentPerform(iterations: gateways.count) { try? gateways[$0].start() }
    return true
  }

  // MARK: - Schedule

  /// What's due, given the names of the interfaces online now; records it as done.
  ///
  /// It announces once an interface is up to carry the announce, again whenever one comes
  /// back (a backbone forgets paths through a connection that dropped), and on the interval.
  /// It syncs on `syncInterval` when a propagation node is set, and after a sleep once
  /// `wakeSyncInterval` has passed.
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
      let interval = syncOnWake ? Self.wakeSyncInterval : Self.syncInterval
      let syncDue = lastSync.map { now.timeIntervalSince($0) >= interval }
      if config.propagationNode != nil, !online.isEmpty, syncDue ?? true {
        work.append(.sync)
        lastSync = now
        syncOnWake = false
      }
      return work
    }
  }
}
