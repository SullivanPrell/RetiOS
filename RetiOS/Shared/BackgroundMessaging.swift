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
import UserNotifications

/// LXMF in the background node (RI-09 phase 2, D5).
///
/// The extension runs the only router, as Sideband's Android service does. The app hands it
/// requests as provider messages, and reads what it receives from files in the App Group
/// container. A Darwin notification tells a running app to look.
enum BackgroundMessaging {
  /// Where the two processes meet in the App Group container.
  struct Paths: Equatable {
    /// The router's storage: ratchets, tickets, stamps and its outbound queue.
    let lxmf: URL
    /// A copy of the user's identity, for the extension to load.
    let identity: URL
    /// One file per received message: its packed bytes.
    let inbox: URL
    /// One file per outbound message whose state changed: the state's raw byte.
    let states: URL
    /// One file per RRC room message the node heard (``HeldMessage``).
    let chats: URL
    /// The settings the app hands the extension.
    let config: URL
  }

  static func paths(in container: URL) -> Paths {
    let messaging = container.appendingPathComponent("messaging", isDirectory: true)
    return Paths(
      lxmf: container.appendingPathComponent("lxmf", isDirectory: true),
      identity: messaging.appendingPathComponent("identity"),
      inbox: messaging.appendingPathComponent("inbox", isDirectory: true),
      states: messaging.appendingPathComponent("states", isDirectory: true),
      chats: messaging.appendingPathComponent("chats", isDirectory: true),
      config: messaging.appendingPathComponent("config.json"))
  }

  /// The settings the extension's router runs with.
  struct Config: Codable, Equatable {
    var displayName: String?
    var stampValue: Double?
    var announce = true
    var announceInterval: TimeInterval = 6 * 3_600
    /// The outbound propagation node, hex.
    var propagationNode: String?
    /// The RRC rooms to keep connected, and the nickname to join them with.
    ///
    /// Optional, so a config an older version wrote still decodes.
    var heldChats: [HeldHub]?
    var chatNickname: String?
  }

  static func readConfig(_ paths: Paths) -> Config {
    (try? Data(contentsOf: paths.config)).flatMap {
      try? JSONDecoder().decode(Config.self, from: $0)
    }
      ?? Config()
  }

  static func write(_ config: Config, to paths: Paths) throws {
    try drop(JSONEncoder().encode(config), at: paths.config)
  }

  /// What the app asks of the extension.
  enum Request: Codable, Equatable {
    case send(
      destination: Data, title: String, content: String, attachments: MessageAttachments? = nil)
    /// Re-read the identity copy and the config.
    case reload
    case announce
    case sync
    case cancelSync
    case syncState
    /// Cancel `cancelling` if it's still queued, forget the node's path to `destination`, and
    /// ask for a new one.
    case dropPath(destination: Data, cancelling: Data?)
    /// Redial the gateways if they're asleep: the app is on screen, so the phone is awake.
    case wake
    /// Connect to the held RRC rooms because the app is leaving, or let go of them because it's
    /// back.
    case holdChats(Bool)
  }

  struct Reply: Codable, Equatable {
    var messageHash: Data?
    var error: String?
    var syncState: String?
    var syncProgress: Double?

    static let unknownPeer = Reply(error: "unknownPeer")
    static let notRunning = Reply(error: "notRunning")
  }

  // MARK: - Files

  /// Writes `data` whole, so the other process never reads half of it.
  static func drop(_ data: Data, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }

  /// The files in `directory`, oldest name first.
  static func pending(in directory: URL) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    // `.atomic` writes through a temporary file in the same folder.
    return names.filter { !$0.hasPrefix(".") }.sorted().map {
      directory.appendingPathComponent($0)
    }
  }

  /// Hands the received messages to `deliver`, then removes their files.
  ///
  /// `deliver` must have kept them when it returns: the files are gone after it.
  static func importInbox(_ paths: Paths, deliver: ([LXMessage]) -> Void) {
    let urls = pending(in: paths.inbox)
    guard !urls.isEmpty else { return }
    deliver(
      urls.compactMap { url in
        guard let data = try? Data(contentsOf: url), let message = try? LXMessage.unpack(data)
        else { return nil }
        message.state = .delivered
        return message
      })
    for url in urls { try? FileManager.default.removeItem(at: url) }
  }

  /// The latest state of each outbound message that changed, by hash; removes the files.
  static func takeStates(_ paths: Paths) -> [Data: LXMessage.State] {
    var states: [Data: LXMessage.State] = [:]
    for url in pending(in: paths.states) {
      if let hash = RNIDEncoding.hexDecode(url.lastPathComponent),
        let byte = (try? Data(contentsOf: url))?.first,
        let state = LXMessage.State(rawValue: byte)
      {
        states[hash] = state
      }
      try? FileManager.default.removeItem(at: url)
    }
    return states
  }

  // MARK: - Darwin notification

  /// Posted after the extension writes to `inbox` or `states`.
  static let changed = "dev.sprell.retios.messaging.changed"

  static func postChanged() {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(changed as CFString), nil,
      nil, true)
  }

  // MARK: - Notification

  /// The banner for a call the app was too suspended to answer.
  static func missedCallNotification() -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "Missed call"
    content.body = "Someone called while RetiOS was in the background."
    content.sound = .default
    return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
  }

  /// A message banner in the app's format, so its tap handler opens the conversation.
  static func messageNotification(senderName: String, preview: String, peerHash: String)
    -> UNNotificationRequest
  {
    let content = UNMutableNotificationContent()
    content.title = senderName
    let body = preview.trimmingCharacters(in: .whitespacesAndNewlines)
    content.body = body.isEmpty ? "New message" : body
    content.sound = .default
    content.categoryIdentifier = messageCategory
    content.threadIdentifier = peerHash
    content.userInfo = [peerHashKey: peerHash]
    return UNNotificationRequest(
      identifier: "msg-\(UUID().uuidString)", content: content, trigger: nil)
  }

  static let messageCategory = "MESSAGE"
  static let peerHashKey = "peerHash"
}

extension PropagationTransferState {
  /// Reads the name a ``BackgroundMessaging/Reply`` carries, `"\(state)"`.
  init?(name: String) {
    let all: [PropagationTransferState] = [
      .idle, .pathRequested, .linkEstablishing, .linkEstablished, .requestSent, .receiving,
      .done, .failed,
    ]
    guard let state = all.first(where: { "\($0)" == name }) else { return nil }
    self = state
  }
}
