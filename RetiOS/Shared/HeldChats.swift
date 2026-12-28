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
import ReticulumSwift

/// The rooms of one RRC hub the user keeps connected.
struct HeldHub: Codable, Equatable {
  let hash: Data
  let destName: String
  var rooms: [String]

  static let key = "rrcHeldChats"

  static func load(from defaults: UserDefaults = .standard) -> [HeldHub] {
    defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([HeldHub].self, from: $0) }
      ?? []
  }

  static func save(_ hubs: [HeldHub], to defaults: UserDefaults) {
    defaults.set(try? JSONEncoder().encode(hubs), forKey: key)
  }

  func matches(_ hub: RRCHub) -> Bool { hash == hub.hubHash && destName == hub.destName }
}

/// A room message the background node heard, in a file the app imports.
struct HeldMessage: Codable {
  let hub: Data
  let room: String
  let sender: Data
  let nick: String?
  let text: String
  /// When it arrived, in milliseconds.
  let ts: Int64
}

extension RRCMessage {
  /// Whether a member said this; notices, errors and system lines come from the hub or the app.
  var isChat: Bool { kind == "msg" || kind == "action" }

  /// The text to store, which says what the kind would: a stored message has none.
  var storedText: String {
    switch kind {
    case "action": return "* \(nick ?? src.map { String($0.hexString.prefix(8)) } ?? "?") \(text)"
    case "notice": return NomadNetUtil.stripMicron(text)
    case "error": return "Error: " + text
    default: return text
    }
  }
}

/// Keeps the chosen rooms connected from the background node while the app is away.
///
/// A hub stores nothing for a member who isn't connected, so a message it relays while iOS has
/// the app suspended is otherwise lost. `@unchecked Sendable`: the hubs call back from
/// ReticulumSwift's threads, and every mutable field is read and written under `lock`.
final class ChatHolder: @unchecked Sendable {
  private final class Host: NomadNetworkAppProtocol {
    let reticulum: Reticulum
    let identity: Identity
    let peerDisplayName: String?
    // The app keeps the hub list and the history.
    let storagePath: URL? = nil
    let rrcHistoryPerRoomCap: Int? = 1

    init(reticulum: Reticulum, identity: Identity, nickname: String?) {
      self.reticulum = reticulum
      self.identity = identity
      self.peerDisplayName = nickname
    }
  }

  /// How long the node stays in the rooms once the app is back, while the app reconnects.
  var releaseDelay: TimeInterval = 15

  private let reticulum: Reticulum
  private let directory: URL
  private let lock = NSLock()
  private var hubs: [HeldHub] = []
  private var nickname: String?
  private var identity: Identity?
  /// `RRCManager` holds its host weakly.
  private var host: Host?
  private var storedManager: RRCManager?
  /// Starts `true`: iOS starts the node after a reboot with the app closed.
  private var wanted = true

  var manager: RRCManager? { lock.withLock { storedManager } }

  init(reticulum: Reticulum, directory: URL) {
    self.reticulum = reticulum
    self.directory = directory
  }

  /// Takes the app's choice, and reconnects if it changed.
  func update(hubs: [HeldHub], nickname: String?, identity: Identity) {
    let changed = lock.withLock {
      defer { (self.hubs, self.nickname, self.identity) = (hubs, nickname, identity) }
      return self.hubs != hubs || self.nickname != nickname
        || self.identity?.hash != identity.hash
    }
    guard changed else { return }
    disconnect()
    connect()
  }

  /// Connects to the rooms, or lets go of them once the app has had time to reconnect.
  func hold(_ on: Bool) {
    lock.withLock { wanted = on }
    guard !on else { return connect() }
    DispatchQueue.global().asyncAfter(deadline: .now() + releaseDelay) { [weak self] in
      guard let self, !self.lock.withLock({ self.wanted }) else { return }
      self.disconnect()
    }
  }

  /// Dials the hubs that couldn't be reached: `RRCHub` retries a lost link, not a failed dial.
  func redial() {
    for hub in manager?.hubs ?? [] where hub.status == .failed { hub.connect() }
  }

  private func connect() {
    let started = lock.withLock { () -> (RRCManager, [HeldHub])? in
      guard wanted, storedManager == nil, !hubs.isEmpty, let identity else { return nil }
      let host = Host(reticulum: reticulum, identity: identity, nickname: nickname)
      let manager = RRCManager(app: host)
      (self.host, storedManager) = (host, manager)
      return (manager, hubs)
    }
    guard let (manager, hubs) = started else { return }
    manager.onMessageCallback = { [directory] hub, message in
      Self.keep(message, from: hub, in: directory)
    }
    for held in hubs {
      let hub = manager.addHub(hash: held.hash, destName: held.destName)
      hub.setAutoReconnect(true, save: false)
      for room in held.rooms { _ = hub.addRoom(room) }
      hub.connect()
    }
  }

  private func disconnect() {
    lock.withLock {
      defer { (storedManager, host) = (nil, nil) }
      return storedManager
    }?.shutdown()
  }

  private static func keep(_ message: RRCMessage, from hub: RRCHub, in directory: URL) {
    guard message.isChat, let room = message.room,
      let data = try? JSONEncoder().encode(
        HeldMessage(
          hub: hub.hubHash, room: room, sender: message.src ?? Data(), nick: message.nick,
          text: message.storedText, ts: message.ts))
    else { return }
    try? BackgroundMessaging.drop(
      data, at: directory.appendingPathComponent("\(message.ts)-\(UUID().uuidString)"))
  }
}
