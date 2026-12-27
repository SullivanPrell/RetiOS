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

/// One GATT connection, by this device's role in it and CoreBluetooth's ID for the other end.
enum MeshLink: Hashable {
  case central(String)
  case peripheral(String)
}

/// The connections that reach each peer.
///
/// Two devices can dial each other at once, so one peer can hold a link in each role.
struct MeshPeerLinks {
  private var links: [BLEMeshPeerID: [MeshLink]] = [:]

  var peers: [BLEMeshPeerID] { Array(links.keys) }

  /// The link to send on: the oldest, so that one packet's fragments stay on one connection.
  func link(to peer: BLEMeshPeerID) -> MeshLink? { links[peer]?.first }

  func peer(on link: MeshLink) -> BLEMeshPeerID? {
    links.first { $0.value.contains(link) }?.key
  }

  /// Returns whether this is the peer's first link.
  mutating func add(_ link: MeshLink, to peer: BLEMeshPeerID) -> Bool {
    guard self.peer(on: link) == nil else { return false }
    links[peer, default: []].append(link)
    return links[peer]?.count == 1
  }

  /// Returns the peer if this was its last link.
  mutating func remove(_ link: MeshLink) -> BLEMeshPeerID? {
    guard let peer = peer(on: link) else { return nil }
    links[peer]?.removeAll { $0 == link }
    guard links[peer]?.isEmpty == true else { return nil }
    links[peer] = nil
    return peer
  }
}
