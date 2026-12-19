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

/// Navigation value for a contact's page.
///
/// Its own type so it doesn't collide with the `String` route to a thread.
struct ContactPage: Hashable { let hash: String }

/// The addresses a contact's identity is known to answer on.
enum ContactAddresses {
  struct Address: Hashable {
    let label: String
    let hex: String
  }

  /// The destinations a peer's identity may announce, in display order.
  static let names: [(label: String, app: String, aspects: [String])] = [
    ("LXMF messaging", "lxmf", ["delivery"]),
    ("LXST calls", "lxst", ["telephony"]),
    ("NomadNet node", "nomadnetwork", ["node"]),
    ("Propagation node", "lxmf", ["propagation"]),
  ]

  /// The identity hash and each announced destination of the identity behind `deliveryHex`.
  ///
  /// Only announced destinations are listed: deriving one always succeeds, but an address
  /// the peer never announced routes nowhere (see `CallPeerResolver`). An identity not yet
  /// heard leaves only the address the contact was saved with.
  static func of(
    deliveryHex: String,
    recall: (Data) -> Identity? = Identity.recall(destinationHash:)
  ) -> [Address] {
    guard let identity = Data(hexString: deliveryHex).flatMap(recall) else {
      return [Address(label: "LXMF messaging", hex: deliveryHex)]
    }
    return [Address(label: "Identity", hex: identity.hexHash)]
      + names.compactMap { name in
        let hash = Destination.hash(identity: identity, appName: name.app, aspects: name.aspects)
        return recall(hash) == nil ? nil : Address(label: name.label, hex: hash.hexString)
      }
  }
}

/// A contact's page: an editable alias, every address of its identity, and a way to message it.
struct ContactDetailView: View {
  @Environment(\.modelContext) private var context
  @Query private var peers: [PeerEntity]
  @State private var alias = ""
  private let hash: String
  private let addresses: [ContactAddresses.Address]

  init(hash: String) {
    self.hash = hash
    addresses = ContactAddresses.of(deliveryHex: hash)
    _peers = Query(filter: #Predicate<PeerEntity> { $0.destinationHash == hash })
  }

  private var peer: PeerEntity? { peers.first }

  var body: some View {
    Form {
      Section {
        TextField(peer?.displayName ?? "Alias", text: $alias)
          .onSubmit(saveAlias)
      } header: {
        Text("Alias")
      } footer: {
        Text("Shown instead of the name this peer announces. Leave blank to use that name.")
      }
      Section("Addresses") {
        ForEach(addresses, id: \.self) {
          AddressActionRow(label: $0.label, fullHex: $0.hex, isRunning: false)
        }
      }
      Section {
        NavigationLink(value: hash) {
          Label("Message", systemImage: "message")
        }
      }
    }
    .formStyle(.grouped)
    .rnsScreenBackground()
    .navigationTitle(peer?.label ?? hash.truncatedHash)
    .rnsInlineNavigationTitle()
    .onAppear { alias = peer?.nickname ?? "" }
    // Saved on leave as well as on Return, not per keystroke: every peer save re-runs the
    // peer lists' queries.
    .onDisappear(perform: saveAlias)
  }

  private func saveAlias() {
    guard let peer else { return }
    let trimmed = alias.trimmingCharacters(in: .whitespaces)
    let nickname = trimmed.isEmpty ? nil : trimmed
    guard nickname != peer.nickname else { return }
    peer.nickname = nickname
    try? context.save()
  }
}
