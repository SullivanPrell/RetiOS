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
import XCTest

@testable import RetiOS

final class ContactAddressesTests: XCTestCase {
  /// A contact page lists the identity and each destination it has announced, and no
  /// derived address it hasn't: those route nowhere.
  func testListsOnlyAnnouncedDestinationsOfTheIdentity() {
    let peer = Identity()
    let delivery = Destination.hash(identity: peer, appName: "lxmf", aspects: ["delivery"])
    let call = CallsController.callHash(for: peer)
    let announced: (Data) -> Identity? = { $0 == delivery || $0 == call ? peer : nil }

    XCTAssertEqual(
      ContactAddresses.of(deliveryHex: delivery.hexString, recall: announced),
      [
        .init(label: "Identity", hex: peer.hexHash),
        .init(label: "LXMF messaging", hex: delivery.hexString),
        .init(label: "LXST calls", hex: call.hexString),
      ])
  }

  /// A contact added by hash before any announce still shows the address it was saved with.
  func testUnknownIdentityShowsTheSavedAddress() {
    let hex = String(repeating: "ab", count: 16)
    XCTAssertEqual(
      ContactAddresses.of(deliveryHex: hex, recall: { _ in nil }),
      [.init(label: "LXMF messaging", hex: hex)])
  }
}
