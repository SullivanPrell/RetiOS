//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import LXMF
import SwiftData
import XCTest

@testable import RetiOS

/// "Resend with fresh path" on a bubble that didn't deliver.
@MainActor
final class ResendWithFreshPathTests: XCTestCase {
  private func failedMessage(in context: ModelContext) -> MessageEntity {
    let peer = String(repeating: "ab", count: 16)
    let message = MessageEntity(
      messageHash: String(repeating: "cd", count: 32), conversationHash: peer,
      senderHash: String(repeating: "ef", count: 16), recipientHash: peer, title: "",
      content: "hello", timestamp: Date(), isOutbound: true,
      deliveryState: Int16(LXMessage.State.failed.rawValue))
    context.insert(message)
    try? context.save()
    return message
  }

  /// A resend that can't go out keeps the failed bubble, so the text isn't lost.
  func testAResendThatCannotGoOutKeepsTheFailedMessage() async throws {
    let container = try ModelContainer(
      for: MessageEntity.self, PeerEntity.self, NomadNodeEntity.self, ChannelEntity.self,
      ChannelMessageEntity.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let message = failedMessage(in: context)

    do {
      try await StackController().resendWithFreshPath(message, context: context)
      XCTFail("a stopped stack sent")
    } catch {}
    let left = try context.fetch(FetchDescriptor<MessageEntity>())
    XCTAssertEqual(left.map(\.content), ["hello"])
    XCTAssertEqual(left.first?.deliveryState, Int16(LXMessage.State.failed.rawValue))
  }

  func testOnlyOutboundMessagesThatDidNotDeliverOfferIt() {
    func offers(_ state: LXMessage.State, outbound: Bool = true) -> Bool {
      MessageEntity(
        messageHash: "h", conversationHash: "c", senderHash: "s", recipientHash: "c",
        title: "", content: "x", timestamp: Date(), isOutbound: outbound,
        deliveryState: Int16(state.rawValue)
      ).canResendWithFreshPath
    }
    XCTAssertTrue(offers(.failed))
    XCTAssertTrue(offers(.outbound))
    XCTAssertTrue(offers(.sending))
    XCTAssertFalse(offers(.delivered))
    XCTAssertFalse(offers(.sent))
    XCTAssertFalse(offers(.failed, outbound: false))
  }
}
