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
import ReticulumSwift
import XCTest

@testable import RetiOS

/// The gravity and stamp settings a Python config file carries in an interface block, in
/// `[reticulum]` and in `[stamps]`, plus LXMF's delivery stamp value.
final class NetworkStampSettingsTests: XCTestCase {
  private let suite = "NetworkStampSettingsTests"
  private let ifaceName = "test-\(UUID().uuidString)"
  private var defaults: UserDefaults!

  override func setUp() {
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
    Reticulum.storedDefaultGravity = nil
  }

  override func tearDown() {
    IfacPassphraseStore.write(nil, for: ifaceName)
    IfacPassphraseStore.write(nil, for: "rpc_key", service: ifaceName)
    defaults.removePersistentDomain(forName: suite)
    Reticulum.storedDefaultGravity = nil
  }

  private func makeStack() -> Reticulum {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return Reticulum(configuration: .init(storagePath: dir))
  }

  // MARK: - Per interface

  func testAnInterfaceListSavedByV073DecodesWithNoSettings() throws {
    let json =
      #"[{"name":"\#(ifaceName)","host":"10.0.0.2","port":4242,"kind":"backbone","networkName":"n"}]"#
    defaults.set(Data(json.utf8), forKey: "savedTCPInterfaces")

    let saved = try XCTUnwrap(StackController.loadSavedInterfaces(from: defaults)?.first)
    XCTAssertEqual(saved.host, "10.0.0.2")
    XCTAssertEqual(saved.kind, .backbone)
    XCTAssertEqual(saved.networkName, "n")
    XCTAssertNil(saved.gravity)
    XCTAssertNil(saved.destinationCost)
    XCTAssertNil(saved.prCost)
  }

  func testInterfaceSettingsPersistAndReachTheInterface() throws {
    StackController.persist(
      [
        .init(
          name: ifaceName, host: "h", port: 4242, networkName: "n", passphrase: "p",
          gravity: 3, destinationCost: 250, prCost: 12.5)
      ], to: defaults)
    let saved = try XCTUnwrap(StackController.loadSavedInterfaces(from: defaults)?.first)

    let iface = StackController.makeInterface(for: saved)
    XCTAssertEqual(iface.gravity, 3)
    // Clamped to `STAMP_COST_CAP` (`Reticulum.py:1079-1087`).
    XCTAssertEqual(iface.destinationCost, 100)
    XCTAssertEqual(iface.prCost, 12.5)
    XCTAssertEqual(iface.ifacNetname, "n")
    XCTAssertNotNil(iface.ifacKey)
  }

  func testAnInterfaceWithoutGravityTakesTheDefaultGravity() {
    var settings = StackController.NetworkSettings()
    settings.defaultGravity = 4
    settings.apply(to: makeStack())

    let iface = StackController.makeInterface(for: .init(name: ifaceName, host: "h", port: 1))
    XCTAssertEqual(iface.gravity, 4)
    XCTAssertNil(iface.destinationCost)
    XCTAssertNil(iface.prCost)
  }

  // MARK: - [stamps]

  func testStampSettingsReachTheTransportClampedAsPythonClampsThem() {
    var settings = StackController.NetworkSettings()
    settings.destinationCost = 30
    settings.destinationValue = 250
    settings.prCost = -1
    settings.prValue = 14
    settings.lrCost = 60
    settings.lrStampTimeout = 0.001
    settings.prStampTimeout = 20
    let stack = makeStack()
    settings.apply(to: stack)

    let stamps = stack.transport.stamps
    XCTAssertEqual(stamps.destinationCost, 30)
    XCTAssertEqual(stamps.destinationValue, 100)
    XCTAssertEqual(stamps.prCost, 0)
    XCTAssertEqual(stamps.prValue, 14)
    XCTAssertEqual(stamps.lrCost, 40)
    XCTAssertEqual(stamps.linkStampTimeout, 0.020)
    XCTAssertEqual(stamps.prStampTimeout, 20)
  }

  /// RNS 1.6.2 enforces stamps and stamps every link request, and its config can't turn either
  /// off (`Transport.py:192-197`, `Reticulum.py:535-539`), so the app has no switch for them.
  func testTheStackEnforcesStampsAndStampsEveryLinkRequest() {
    let stack = makeStack()
    StackController.NetworkSettings().apply(to: stack)
    let stamps = stack.transport.stamps
    XCTAssertTrue(stamps.enforced)
    XCTAssertTrue(stamps.lrEnforced)
    XCTAssertTrue(stamps.alwaysStampLRs)
  }

  /// Settings saved by v0.10.0 carry the two removed switches; the rest must still load.
  func testSettingsSavedWithTheRemovedSwitchesStillLoad() {
    let saved = #"{"enforceStamps":false,"alwaysStampLRs":true,"prValue":14}"#
    defaults.set(Data(saved.utf8), forKey: "networkSettings")
    XCTAssertEqual(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName).prValue, 14)
  }

  func testUnsetSettingsLeaveTheLibraryDefaults() {
    let stack = makeStack()
    let before = stack.transport.stamps
    StackController.NetworkSettings().apply(to: stack)
    XCTAssertEqual(stack.transport.stamps, before)
    XCTAssertNil(Reticulum.storedDefaultGravity)
  }

  func testNetworkSettingsPersist() {
    XCTAssertEqual(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName), .init())

    var settings = StackController.NetworkSettings()
    settings.defaultGravity = 2
    settings.prValue = 14
    settings.deliveryStampValue = 30
    StackController.persistNetworkSettings(settings, to: defaults, rpcKeyService: ifaceName)
    XCTAssertEqual(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName), settings)
  }

  /// As Python, a blank or malformed `rpc_key` falls back to the derived key
  /// (`Reticulum.py:616-622`).
  func testTheRPCKeySettingIsHex() {
    var settings = StackController.NetworkSettings()
    XCTAssertNil(settings.rpcKeyData)
    for (text, key) in [
      ("", nil), ("abc", nil), ("zz", nil), ("+1", nil), (" 0aFF\n", Data([0x0a, 0xff])),
    ] {
      settings.rpcKey = text
      XCTAssertEqual(settings.rpcKeyData, key, text)
    }
    StackController.persistNetworkSettings(settings, to: defaults, rpcKeyService: ifaceName)
    XCTAssertEqual(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName).rpcKey,
      " 0aFF\n")
  }

  func testTheRPCKeyIsKeptOutOfUserDefaults() {
    var settings = StackController.NetworkSettings()
    settings.rpcKey = "c0ffee"
    StackController.persistNetworkSettings(settings, to: defaults, rpcKeyService: ifaceName)
    let stored = String(decoding: defaults.data(forKey: "networkSettings") ?? Data(), as: UTF8.self)
    XCTAssertFalse(stored.contains("c0ffee"))
    XCTAssertEqual(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName).rpcKey, "c0ffee"
    )

    settings.rpcKey = nil
    StackController.persistNetworkSettings(settings, to: defaults, rpcKeyService: ifaceName)
    XCTAssertNil(
      StackController.loadNetworkSettings(from: defaults, rpcKeyService: ifaceName).rpcKey)
  }

  // MARK: - Wanted types and the LXMF stamp value

  func testTheStackWantsNomadNetNodesAndRRCHubs() {
    let stack = makeStack()
    StackController.NetworkSettings().apply(to: stack)
    for type in ["nomadnetwork.node", "rrc.hub"] {
      XCTAssertTrue(
        stack.transport.unwantsDestinationType(
          type, requester: stack.transport.applicationIdentity.hash), type)
    }
  }

  func testTheDeliveryStampValueReachesTheDeliveryDestination() throws {
    var settings = StackController.NetworkSettings()
    settings.deliveryStampValue = 30
    let transport = makeStack().transport
    let delivery = try LXMRouter(transport: transport).register(
      identity: Identity(), transport: transport, stampValue: settings.deliveryStampValue)
    // Above the default `destination_value` of 25 (`Transport.py:205`).
    XCTAssertEqual(delivery.targetValue(transport.stamps), 30)
  }
}
