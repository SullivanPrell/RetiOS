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
import XCTest

@testable import RetiOS

final class ConversationSummaryTests: XCTestCase {
  private func makeContainer() throws -> ModelContainer {
    try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self,
      ChannelEntity.self, ChannelMessageEntity.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
  }

  private func message(
    _ conversation: String, _ content: String, at seconds: TimeInterval, read: Bool = true
  ) -> MessageEntity {
    MessageEntity(
      messageHash: UUID().uuidString, conversationHash: conversation,
      senderHash: conversation, recipientHash: "me", title: "", content: content,
      timestamp: Date(timeIntervalSince1970: seconds), isOutbound: false, isRead: read)
  }

  /// Messages ▸ Messages lists each conversation once, newest first, with its latest
  /// message and its unread count.
  @MainActor
  func testSummariesGroupConversationsNewestFirstWithUnreadCounts() throws {
    let container = try makeContainer()
    let context = container.mainContext
    context.insert(message("a", "a-old", at: 10, read: false))
    context.insert(message("a", "a-new", at: 30, read: false))
    context.insert(message("b", "b-only", at: 20))
    try context.save()

    let summaries = try ConversationSummary.load(from: container)

    XCTAssertEqual(summaries.map(\.peerHash), ["a", "b"])
    XCTAssertEqual(summaries.map(\.preview), ["a-new", "b-only"])
    XCTAssertEqual(summaries.map(\.unread), [2, 0])
  }

  /// A peer announce saves a `PeerEntity` about once a second, which mustn't touch the list.
  ///
  /// After any other save, re-reading the changed conversations must match a full load.
  @MainActor
  func testUpdatingChangedConversationsMatchesAFullLoad() throws {
    let container = try makeContainer()
    let context = container.mainContext
    var saves: [Notification] = []
    let token = NotificationCenter.default.addObserver(
      forName: ModelContext.didSave, object: context, queue: nil
    ) { saves.append($0) }
    defer { NotificationCenter.default.removeObserver(token) }
    var current: [ConversationSummary] = []
    func saveAndUpdate(line: UInt = #line) throws {
      try context.save()
      let changed = ConversationSummary.messages(
        in: try XCTUnwrap(saves.last), .insertedIdentifiers, .updatedIdentifiers)
      XCTAssertFalse(changed.isEmpty, line: line)
      current = try ConversationSummary.update(current, changed: changed, from: container)
      XCTAssertEqual(current, try ConversationSummary.load(from: container), line: line)
    }

    context.insert(PeerEntity(destinationHash: String(repeating: "0", count: 32)))
    try context.save()
    XCTAssertEqual(
      ConversationSummary.messages(
        in: try XCTUnwrap(saves.last), .insertedIdentifiers, .updatedIdentifiers,
        .deletedIdentifiers), [])

    context.insert(message("a", "first", at: 10, read: false))
    context.insert(message("b", "second", at: 20))
    try saveAndUpdate()
    let late = message("a", "older than the newest", at: 5, read: false)
    context.insert(late)
    try saveAndUpdate()
    XCTAssertEqual(current.map(\.unread), [0, 2])
    context.insert(message("a", "newest", at: 30))
    try saveAndUpdate()
    XCTAssertEqual(current.map(\.preview), ["newest", "second"])
    late.isRead = true
    try saveAndUpdate()
    XCTAssertEqual(current.map(\.unread), [1, 0])

    context.delete(late)
    try context.save()
    XCTAssertEqual(
      ConversationSummary.messages(in: try XCTUnwrap(saves.last), .deletedIdentifiers).count, 1)
  }
}
