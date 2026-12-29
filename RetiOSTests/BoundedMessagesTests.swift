//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import SwiftData
import SwiftUI
import XCTest

@testable import RetiOS

@MainActor
final class BoundedMessagesTests: XCTestCase {
  private let peer = String(repeating: "a", count: 32)

  private func makeContainer() throws -> ModelContainer {
    try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self,
      ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
  }

  private func message(_ i: Int, isRead: Bool = true) -> MessageEntity {
    MessageEntity(
      messageHash: "\(i)", conversationHash: peer, senderHash: peer, recipientHash: "me",
      title: "", content: "\(i)", timestamp: Date(timeIntervalSince1970: Double(i)),
      isOutbound: false, isRead: isRead)
  }

  /// A full list keeps its oldest row when messages arrive, and a room's joins and parts don't
  /// use up its window.
  func testListsHoldTheNewestMessages() throws {
    let container = try makeContainer()
    let context = container.mainContext
    func insert(_ range: Range<Int>) {
      for i in range {
        context.insert(message(i))
        for sender in ["bb", ""] {
          context.insert(
            ChannelMessageEntity(
              channelHash: peer, messageID: "\(i)\(sender)", senderHash: sender, room: "r",
              content: "\(i)", timestamp: Date(timeIntervalSince1970: Double(i))))
        }
      }
    }
    func assertHeld(_ window: MessageWindow, _ expected: [String]) throws {
      XCTAssertEqual(
        try context.fetch(ThreadMessages.descriptor(peerHash: peer, window: window))
          .map(\.content), expected)
      let chat = try context.fetch(
        RoomMessageList.descriptor(channelHash: peer, room: "r", window: window))
      XCTAssertEqual(chat.map(\.content), expected)
      XCTAssertEqual(Set(chat.map(\.senderHash)), ["bb"])
    }

    insert(0..<10)
    var window = MessageWindow(limit: 3)
    try assertHeld(window, ["9", "8", "7"])
    window.settle(count: 3, oldest: Date(timeIntervalSince1970: 7))
    insert(10..<12)
    try assertHeld(window, ["11", "10", "9", "8", "7"])

    window = MessageWindow(limit: 100)
    window.settle(count: 12, oldest: Date(timeIntervalSince1970: 0))
    XCTAssertEqual(window.start, .distantPast, "Nothing earlier is left to show.")
  }

  #if os(iOS)
  /// Keeps the open thread's container for the rest of the run.
  ///
  /// SwiftUI can drop the thread's queries after the test returns, and SwiftData traps on the next
  /// save in any context if a live query's container is gone.
  private static var threadContainer: ModelContainer?

  /// An open thread marks every message read, including those older than the ones it loads.
  func testAnOpenThreadMarksOlderMessagesRead() async throws {
    let container = try makeContainer()
    Self.threadContainer = container
    let context = container.mainContext
    let count = MessageWindow.page + 20
    for i in 1...count { context.insert(message(i, isRead: false)) }
    try context.save()
    let unread = FetchDescriptor<MessageEntity>(predicate: #Predicate { !$0.isRead })

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(
      rootView: NavigationStack { MessageThreadView(peerHash: peer) }
        .environment(StackController()).modelContainer(container))
    window.makeKeyAndVisible()
    defer { window.isHidden = true }

    func waitUntilRead(_ step: String) async throws {
      for _ in 0..<50 where try context.fetchCount(unread) > 0 {
        try await Task.sleep(for: .milliseconds(100))
      }
      XCTAssertEqual(try context.fetchCount(unread), 0, step)
    }
    try await waitUntilRead("on opening")
    context.insert(message(0, isRead: false))
    try context.save()
    XCTAssertEqual(try context.fetchCount(unread), 1)
    try await waitUntilRead("a late message with an old timestamp")
  }
  #endif
}
