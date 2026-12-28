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
import SwiftData

/// Listens for LXMF delivery announces and upserts PeerEntity records.
///
/// A busy mesh can deliver hundreds of announces per second, and each `save()` re-runs every
/// `@Query` in the app. So this handler buffers announces in a lock-protected map where the last
/// one wins, and flushes at most once per `flushInterval` with one fetch and one `save()`.
///
/// The flush runs on a private serial queue with its own `ModelContext`, which keeps the database
/// work off the main thread. SwiftData merges the save into the main context, so `@Query` views
/// still update.
final class LXMFPeerAnnounceHandler: AnnounceHandler {
  /// The announce aspect this handler subscribes to.
  public var aspectFilter: String? { "lxmf.delivery" }

  /// Also receive path responses, so a peer whose path was requested (for example, when
  /// the user tries to message a not-yet-known peer) is recorded, with its display
  /// name, as soon as the path response arrives, without waiting for a fresh broadcast
  /// announce.
  ///
  /// Mirrors NomadNet's `receive_path_responses = True`.
  public var receivePathResponses: Bool { true }

  private let container: ModelContainer
  /// Serial queue that owns `ingestContext`; all SwiftData work happens here.
  private let queue = DispatchQueue(
    label: "dev.sprell.retios.peer-announce-ingest",
    qos: .utility)
  /// Background context: created on, and confined to, `queue`.
  private var ingestContext: ModelContext?

  private let lock = NSLock()
  private var pending: [String: (name: String?, date: Date)] = [:]
  private var flushScheduled = false

  /// Coalescing window.
  ///
  /// Bursts collapse into a single batched save per window.
  private let flushInterval: TimeInterval = 1.0

  init(container: ModelContainer) {
    self.container = container
  }

  func receivedAnnounce(
    destinationHash: Data, identity: Identity, appData: Data?,
    announcePacketHash: Data, isPathResponse: Bool
  ) {
    // Capture value types here: called on a Transport background thread.
    let hex = destinationHash.hexString
    let displayName = Self.extractDisplayName(from: appData)
    let now = Date()

    lock.lock()
    if let existing = pending[hex] {
      // Last write wins; keep a name once one has been seen.
      pending[hex] = (displayName ?? existing.name, now)
    } else {
      pending[hex] = (displayName, now)
    }
    let needSchedule = !flushScheduled
    flushScheduled = true
    lock.unlock()

    if needSchedule {
      queue.asyncAfter(deadline: .now() + flushInterval) { [weak self] in
        self?.flush()
      }
    }
  }

  /// Drains the pending buffer and writes it in one transaction.
  ///
  /// Runs on `queue` against the background context, never the main thread.
  private func flush() {
    let context: ModelContext
    if let existing = ingestContext {
      context = existing
    } else {
      context = ModelContext(container)
      ingestContext = context
    }

    lock.lock()
    let batch = pending
    pending.removeAll(keepingCapacity: true)
    flushScheduled = false
    lock.unlock()

    guard !batch.isEmpty else { return }

    // One fetch for every peer in the batch, then upsert in memory.
    let hexes = Array(batch.keys)
    let descriptor = FetchDescriptor<PeerEntity>(
      predicate: #Predicate { hexes.contains($0.destinationHash) }
    )
    var byHex: [String: PeerEntity] = [:]
    for peer in (try? context.fetch(descriptor)) ?? [] {
      byHex[peer.destinationHash] = peer
    }

    for (hex, info) in batch {
      if let existing = byHex[hex] {
        existing.lastSeen = info.date
        if let name = info.name { existing.displayName = name }
      } else {
        context.insert(PeerEntity(destinationHash: hex, displayName: info.name))
      }
    }
    try? context.save()
  }

  /// LXMF announce app_data is msgpack([display_name_bytes?, stamp_cost?, ...]).
  ///
  /// Delegates to LXMF's `displayNameFromAppData`, which handles both bin (.bytes) and legacy str
  /// (.string) first elements, and falls back to plain UTF-8 for announces from LXMF older than
  /// 0.5.0.
  private static func extractDisplayName(from data: Data?) -> String? {
    displayNameFromAppData(data)
  }
}
