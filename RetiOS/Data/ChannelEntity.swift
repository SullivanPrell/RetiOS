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
import SwiftData

/// A NomadNet RRC chat room (hub) that the user has joined or bookmarked.
///
/// Keyed by `channelHash`: the hex-encoded `RRCHub.hubHash` (16 bytes, 32 hex
/// chars).
@Model
final class ChannelEntity {
  /// Hub destination hash in hex (32 chars / 16 bytes).
  ///
  /// Unique identifier.
  @Attribute(.unique) var channelHash: String
  /// Human-readable room name received in the T_WELCOME frame (`RRCHub.name`).
  var name: String
  /// Destination name used to build the RNS link (for example, `"nomadnetwork.rrc"`).
  var destName: String
  /// When the user last received a message in this room.
  var lastActivity: Date
  /// Number of messages received since the user last viewed this room.
  var unreadCount: Int

  init(channelHash: String, name: String, destName: String = "") {
    self.channelHash = channelHash
    self.name = name
    self.destName = destName
    self.lastActivity = Date()
    self.unreadCount = 0
  }

  var shortHash: String { String(channelHash.prefix(8)) }

  /// No name yet: empty, or the `prettyhexrep` placeholder `RRCHub.name` defaults to.
  var isUnnamed: Bool { name.isEmpty || name == "<\(channelHash)>" }

  var displayName: String { isUnnamed ? "<\(shortHash)>" : name }
}
