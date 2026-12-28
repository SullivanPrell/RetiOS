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

/// Why a typed command didn't run, in words for the user.
struct RoomCommandError: LocalizedError {
  let errorDescription: String?
}

extension NomadNetController {
  /// The commands a hub runs itself (`Channels.py:982-989`), and `/list`.
  private static let hubCommands: Set<String> = [
    "list", "who", "names", "topic", "mode", "kick", "kline", "ban", "invite", "op", "deop",
    "voice", "devoice", "register", "unregister", "stats", "reload",
  ]

  private static let commandHelp = """
    /me text: send an action
    /join room, /part [room]: join or leave a room
    /nick [name]: show or set your nick on this hub
    /who [room]: list who is here
    /list: refresh the hub's room list
    /clear: delete this room's messages from this device
    /ping: time a round trip to the hub
    /connect, /disconnect: open or close the hub connection
    The hub decides who may use /topic, /mode, /register, /unregister, /kick, /ban, /invite, /op, \
    /deop, /voice, /devoice, /kline, /stats and /reload.
    """

  /// Sends what the user typed in `room`: a message, or a slash command (`Channels.py:997-1118`).
  ///
  /// - Returns: The room to show next, or `nil` once the user has left this one.
  func send(_ text: String, in room: String, on hub: RRCHub) throws -> String? {
    // A hub drops what arrives before its WELCOME, which `RRCHub` would record as sent.
    func online() throws -> RRCHub {
      guard hub.status == .connected else { throw RRCHubError.notConnected }
      return hub
    }
    guard text.hasPrefix("/") else {
      hub.connect()
      try online().sendMessage(room: room, text: text)
      return room
    }

    let words = text.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
    let command = words.first?.lowercased() ?? ""
    let argument =
      words.count > 1 ? words[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let named = argument.drop { $0 == "#" }

    switch command {
    case "help":
      show(Self.commandHelp, in: room, on: hub)
    case "me":
      try online().sendAction(room: room, text: argument)
    case "join", "j":
      let target = hub.addRoom(try hub.normalizeRoom(String(named)))
      if hub.status == .connected { try hub.joinRoom(target) }
      return target
    case "part", "leave":
      let target = named.isEmpty ? room : try hub.normalizeRoom(String(named))
      leaveRoom(target, on: hub)
      return target == room ? nil : room
    case "nick":
      guard argument.utf8.count <= hub.maxNickBytes else {
        throw RoomCommandError(
          errorDescription: "Nicks on this hub can't be longer than \(hub.maxNickBytes) bytes.")
      }
      if !argument.isEmpty { hub.setNickOverride(argument) }
      show("Your nick on this hub: \(hub.getEffectiveNick() ?? "none")", in: room, on: hub)
    case "ping":
      try online().sendPing(room: room)
    case "clear":
      clearRoom(room, on: hub)
    case "connect":
      hub.connect()
    case "disconnect", "quit":
      hub.disconnect()
    case let name where Self.hubCommands.contains(name):
      let line = argument.isEmpty ? "/\(name)" : "/\(name) \(argument)"
      try online().sendCommand(text: line, room: room)
    default:
      throw RoomCommandError(errorDescription: "Unknown command: /\(command). Try /help.")
    }
    return room
  }

  /// Shows a line only this device sees, among the room's hub events.
  private func show(_ text: String, in room: String, on hub: RRCHub) {
    handleRRCMessage(
      hub: hub,
      msg: RRCMessage(
        kind: "system", room: room, src: nil, nick: nil, text: text,
        ts: Int64(Date().timeIntervalSince1970 * 1000)))
  }
}
