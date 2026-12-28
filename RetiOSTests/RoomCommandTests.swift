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
import XCTest

@testable import NomadNet
@testable import RetiOS

/// What the user types in a room, and what the hub says back (`Channels.py:870-890`, `997-1118`).
@MainActor
final class RoomCommandTests: XCTestCase {
  private var context: ModelContext!
  private var nomadNet: NomadNetController!
  private var hub: RRCHub!
  /// The type, room and text of every envelope the hub was sent.
  private let sent = Locked(wrappedValue: [String]())

  override func setUp() async throws {
    let container = try ModelContainer(
      for: ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    context = ModelContext(container)  // Keeps the container alive; `mainContext` doesn't.
    let manager = RRCManager(identity: Identity(), nickname: "al")
    hub = manager.addHub(hash: Data(repeating: 7, count: 16))
    _ = hub.addRoom("lobby")
    hub.setStatus(.connected)
    hub.sendHook = { [sent] data in
      guard case .map(let pairs)? = try? CBOR.decode(data) else { return }
      func field(_ key: Int) -> String {
        for case (.uint(UInt64(key)), let value) in pairs {
          switch value {
          case .uint(let number): return "\(number)"
          case .text(let text): return text
          default: return "…"
          }
        }
        return "-"
      }
      sent.withLock {
        $0.append([RRC.Key.type, RRC.Key.room, RRC.Key.body].map(field).joined(separator: "|"))
      }
    }
    nomadNet = NomadNetController(
      defaults: UserDefaults(suiteName: "commands-\(UUID().uuidString)")!, rrcManager: manager,
      modelContext: context)
  }

  /// Runs what the user typed in #lobby.
  @discardableResult
  private func type(_ text: String) throws -> String? {
    try nomadNet.send(text, in: "lobby", on: hub)
  }

  private func stored() throws -> [ChannelMessageEntity] {
    try context.fetch(
      FetchDescriptor<ChannelMessageEntity>(sortBy: [SortDescriptor(\.timestamp)]))
  }

  private func hear(_ kind: String, _ text: String, from sender: Data?, at ts: Int64) {
    nomadNet.handleRRCMessage(
      hub: hub,
      msg: RRCMessage(kind: kind, room: "lobby", src: sender, nick: nil, text: text, ts: ts))
  }

  func testTextIsAMessageAndCommandsAreNot() throws {
    XCTAssertEqual(try type("hello"), "lobby")
    try type("/me waves")
    try type("/ping")
    try type("/WHO")
    try type("/topic lobby  new topic")
    XCTAssertEqual(
      sent.withLock { $0 },
      [
        "\(RRC.MessageType.msg)|lobby|hello", "\(RRC.MessageType.action)|lobby|waves",
        "\(RRC.MessageType.ping)|-|…", "\(RRC.MessageType.msg)|lobby|/who",
        "\(RRC.MessageType.msg)|lobby|/topic lobby  new topic",
      ])
  }

  func testAnUnknownCommandIsRefused() {
    XCTAssertThrowsError(try type("/shrug")) {
      XCTAssertEqual($0.localizedDescription, "Unknown command: /shrug. Try /help.")
    }
    XCTAssertEqual(sent.withLock { $0 }, [])
  }

  /// A hub drops what arrives before it answered, but the app would show the message as sent.
  func testNothingIsSentWhileTheHubConnects() {
    hub.setStatus(.connecting)
    for text in ["hello", "/me waves", "/ping", "/who"] {
      XCTAssertThrowsError(try type(text), text) {
        XCTAssertEqual($0 as? RRCHubError, .notConnected)
      }
    }
    XCTAssertEqual(sent.withLock { $0 }, [])
  }

  func testJoiningAndLeavingChangeTheRoomShown() throws {
    XCTAssertEqual(try type("/join #Dev"), "dev")
    XCTAssertTrue(hub.rooms.contains("dev"))
    XCTAssertEqual(try type("/part dev"), "lobby")
    XCTAssertNil(try type("/leave"))
    XCTAssertEqual(hub.rooms, [])
    XCTAssertEqual(
      sent.withLock { $0 },
      [
        "\(RRC.MessageType.join)|dev|-", "\(RRC.MessageType.part)|dev|-",
        "\(RRC.MessageType.part)|lobby|-",
      ])
    XCTAssertThrowsError(try type("/join")) { XCTAssertEqual($0 as? RRCHubError, .emptyRoom) }
  }

  /// Python drops the room's buffer and unread mark with it (`Channels.py:1892-1894`).
  func testALeftRoomKeepsNoUnreadMark() {
    hub.recordMessage(
      RRCMessage(kind: "msg", room: "lobby", src: Data([1]), nick: nil, text: "hi", ts: 1))
    XCTAssertEqual(hub.unreadRooms, ["lobby"])
    nomadNet.leaveRoom("lobby", on: hub)
    XCTAssertEqual(hub.unreadRooms, [])
    XCTAssertEqual(hub.getMessages(room: "lobby").count, 0)
  }

  func testNickIsShownSetAndLimited() throws {
    try type("/nick")
    try type("/nick bo")
    XCTAssertEqual(hub.nickOverride, "bo")
    XCTAssertEqual(
      try stored().map(\.content), ["Your nick on this hub: al", "Your nick on this hub: bo"])
    XCTAssertThrowsError(try type("/nick " + String(repeating: "x", count: hub.maxNickBytes + 1)))
    XCTAssertEqual(hub.nickOverride, "bo")
  }

  func testClearEmptiesOnlyThisRoom() throws {
    hear("msg", "hi", from: Data([1]), at: 1)
    hear("system", "bo joined", from: nil, at: 2)
    nomadNet.handleRRCMessage(
      hub: hub,
      msg: RRCMessage(kind: "msg", room: "dev", src: Data([1]), nick: nil, text: "other", ts: 3))
    try type("/clear")
    XCTAssertEqual(try stored().map(\.content), ["other"])
  }

  /// Notices and errors go to the strip above the chat, which holds what has no sender.
  func testNoticesAndErrorsAreRoomEvents() throws {
    hear("notice", "`!Topic`!: tea", from: Data([9]), at: 1)
    hear("error", "rate limited", from: nil, at: 2)
    hear("msg", "hi", from: Data([1]), at: 3)
    nomadNet.handleRRCMessage(
      hub: hub,
      msg: RRCMessage(kind: "error", room: nil, src: nil, nick: nil, text: "no room", ts: 4))
    let messages = try stored()
    XCTAssertEqual(messages.map(\.content), ["Topic: tea", "Error: rate limited", "hi"])
    XCTAssertEqual(messages.map(\.senderHash), ["", "", "01"])
    let channel = try XCTUnwrap(context.fetch(FetchDescriptor<ChannelEntity>()).first)
    XCTAssertEqual(channel.unreadCount, 1, "a notice counts as unread")
  }

  /// A stored message has no kind, so an action names its sender in its text.
  func testAnActionNamesItsSender() throws {
    let action = RRCMessage(
      kind: "action", room: "lobby", src: Data([1]), nick: "bo", text: "waves", ts: 1)
    nomadNet.handleRRCMessage(hub: hub, msg: action)
    hear("action", "nods", from: Data(repeating: 0xAB, count: 16), at: 2)
    XCTAssertEqual(try stored().map(\.content), ["* bo waves", "* abababab nods"])
  }
}
