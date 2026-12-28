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
import SwiftUI

// MARK: - Lookup

/// rnpath's default mode (rnpath.py:447-474), reported as steps instead of a spinner.
///
/// Reticulum has no traceroute: the relays in between are never visible here. All a node
/// learns is whether the path was already known, that a request went out, and, when the
/// answer lands, the hop count, next hop and interface.
enum PathLookup {
  enum Event: Equatable {
    case alreadyKnown
    case requested
    case found(hops: UInt8?)
    case timedOut
  }

  @MainActor
  static func run(
    _ hash: Data, resolver: RNPathPathResolver, timeout: TimeInterval,
    poll: Duration = .milliseconds(100), emit: (Event) -> Void
  ) async {
    if resolver.hasPath(to: hash) {
      emit(.alreadyKnown)
    } else {
      resolver.requestPath(for: hash)
      emit(.requested)
      let deadline = Date().addingTimeInterval(timeout)
      while !resolver.hasPath(to: hash), Date() < deadline, !Task.isCancelled {
        try? await Task.sleep(for: poll)
      }
      guard resolver.hasPath(to: hash) else {
        emit(.timedOut)
        return
      }
    }
    emit(.found(hops: resolver.hopsTo(hash)))
  }

  /// Python's `limit = time.time()+max(timeout, reticulum.get_medium_path_timeout())`.
  ///
  /// `async`, because a shared instance is asked for it and may take seconds to answer.
  static func timeout(for reticulum: Reticulum?) async -> TimeInterval {
    max(Transport.pathRequestTimeout, reticulum?.getMediumPathTimeout() ?? 0)
  }
}

// MARK: - Detail

/// One path, pushed from a Paths row.
struct PathDetailView: View {
  let hashHex: String
  @Environment(StackController.self) private var stack
  @State private var entry: RNPathTableEntry?
  @State private var loaded = false

  var body: some View {
    rnsSettingsContainer {
      PathHeaderSection(hashHex: hashHex)
      if let entry {
        PathEntrySections(entry: entry)
      } else if loaded {
        Section {
          Label("This path has expired or was dropped.", systemImage: "clock.badge.xmark")
            .foregroundStyle(.secondary)
        }
      }
    }
    .rnsScreenBackground()
    .navigationTitle("Path")
    .task {
      while !Task.isCancelled {
        let next = await stack.pathTable().first { $0.destinationHash.hexString == hashHex }
        if next != entry { entry = next }
        loaded = true
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }
}

/// The destination's name, when an announce told us one, and its full hash.
struct PathHeaderSection: View {
  let hashHex: String
  @Environment(\.modelContext) private var context

  var body: some View {
    Section {
      if let name = knownName {
        LabeledContent("Name", value: name)
      }
      LabeledContent("Destination") {
        Text(hashHex)
          .font(.caption.monospaced())
          .textSelection(.enabled)
      }
      .contextMenu {
        Button("Copy Hash", systemImage: "doc.on.doc") { rnsCopyToPasteboard(hashHex) }
      }
    }
  }

  /// A filtered fetch on demand, not `@Query`: an unfiltered query re-runs on every save.
  private var knownName: String? {
    let hex = hashHex
    let peer = try? context.fetch(
      FetchDescriptor<PeerEntity>(predicate: #Predicate { $0.destinationHash == hex })
    ).first
    if let name = peer?.name, !name.isEmpty { return name }
    let node = try? context.fetch(
      FetchDescriptor<NomadNodeEntity>(predicate: #Predicate { $0.destinationHash == hex })
    ).first
    return node?.displayName
  }
}

/// Everything the path table holds for one entry, which is what `rnpath -t`
/// prints, as rows.
struct PathEntrySections: View {
  let entry: RNPathTableEntry

  var body: some View {
    Section("Route") {
      LabeledContent("Hops", value: "\(entry.hops)")
      LabeledContent("Next hop") {
        // Swift stores nil for a direct peer where Python stores the destination itself.
        if let via = entry.via, via != entry.destinationHash {
          Text(via.hexString.truncatedHash).font(.caption.monospaced()).textSelection(.enabled)
        } else {
          Text("Direct")
        }
      }
      LabeledContent("Interface", value: entry.interfaceName)
    }
    Section("Timing") {
      LabeledContent("Last heard", value: ago(entry.timestamp))
      LabeledContent("Expires") {
        Text(Date(timeIntervalSince1970: entry.expires), style: .relative)
      }
      if let used = entry.used {
        LabeledContent("Last used", value: used == 0 ? "Never" : ago(used))
      }
    }
    if entry.value != nil || entry.lrCost != nil {
      Section("Announce") {
        if let value = entry.value {
          LabeledContent("Stamp value", value: value.formatted())
        }
        if let cost = entry.lrCost {
          LabeledContent("Link request cost", value: cost.formatted())
        }
      }
    }
  }

  private func ago(_ t: TimeInterval) -> String { RNSDate.ago(Date(timeIntervalSince1970: t)) }
}
