//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

@testable import RetiOS
@testable import ReticulumSwift

/// The Interfaces screen's Remove action and its per-interface `rnstatus` block.
@MainActor
final class InterfaceRemovalAndStatusTests: XCTestCase {
  private let suite = "InterfaceRemovalAndStatusTests"
  private var defaults: UserDefaults!

  override func setUp() {
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
  }

  func testRemovingTheI2PRowDeletesTheSavedI2PConfig() {
    let stack = StackController()
    stack.defaults = defaults
    stack.saveI2PConfig(.init(name: "test I2P", peers: ["x.b32.i2p"]))
    XCTAssertNotNil(defaults.data(forKey: "savedI2PConfig"))

    stack.removeInterface(named: "test I2P")

    XCTAssertNil(stack.savedI2PConfig)
    XCTAssertNil(defaults.data(forKey: "savedI2PConfig"))
  }

  func testRemovingATCPRowDeletesItsSavedEntry() {
    let stack = StackController()
    stack.defaults = defaults
    stack.saveInterface(name: "test TCP", host: "h", port: 4242)

    stack.removeInterface(named: "test TCP")

    XCTAssertEqual(StackController.loadSavedInterfaces(from: defaults)?.count, 0)
  }

  func testAWiFiPeerIsNotListedBesideItsParent() {
    let transport = Transport()
    let parent = AutoInterface(name: "AutoInterface")
    transport.register(interface: parent)
    transport.register(
      interface: AutoInterfacePeer(address: "fe80::1", ifname: "en0", parentInterface: parent))

    XCTAssertEqual(transport.interfaces.count, 2)
    XCTAssertEqual(transport.listedInterfaces.map(\.name), ["AutoInterface"])
  }

  func testStatusBlockShowsStateGravityAndIfacButNotThePassphrase() throws {
    let transport = Transport()
    let iface = TCPClientInterface(name: "gw", host: "127.0.0.1", port: 1)
    iface.gravity = 3
    let saved = StackController.SavedInterface(
      name: "gw", host: "127.0.0.1", port: 1, networkName: "testnet", passphrase: "hunter2")
    Reticulum.applyIfacConfiguration(to: iface, from: saved.configBlock)
    transport.register(interface: iface)

    let block = try XCTUnwrap(transport.rnstatusBlock(named: "gw"))

    XCTAssertTrue(block.contains("Status    : Down, gravity 3"), block)
    XCTAssertTrue(block.contains("Network   : testnet"), block)
    XCTAssertTrue(block.contains("-bit IFAC by <"), block)
    XCTAssertFalse(block.contains("hunter2"), block)
    XCTAssertNil(transport.rnstatusBlock(named: "absent"))
  }

  // MARK: - Editing

  func testEditingChangesTypeHostNameAndKeepsThePassphrase() throws {
    let stack = StackController()
    stack.defaults = defaults
    stack.saveInterface(name: "edit old", host: "h", port: 4242, passphrase: "p")
    defer {
      IfacPassphraseStore.write(nil, for: "edit old")
      IfacPassphraseStore.write(nil, for: "edit new")
    }

    try stack.updateInterface(
      named: "edit old",
      to: .init(
        name: "edit new", host: "[2001:db8::1]", port: 4243, kind: .backbone, passphrase: "p"))

    let saved = try XCTUnwrap(StackController.loadSavedInterfaces(from: defaults))
    XCTAssertEqual(saved.map(\.name), ["edit new"])
    XCTAssertEqual(saved.first?.kind, .backbone)
    XCTAssertEqual(saved.first?.host, "2001:db8::1")
    XCTAssertEqual(saved.first?.port, 4243)
    XCTAssertEqual(saved.first?.passphrase, "p")
    XCTAssertNil(IfacPassphraseStore.read("edit old"))
  }

  func testRenamingOntoAnotherInterfaceIsRefused() {
    let stack = StackController()
    stack.defaults = defaults
    stack.saveInterface(name: "a", host: "h", port: 1)
    stack.saveInterface(name: "b", host: "h", port: 2)

    XCTAssertThrowsError(
      try stack.updateInterface(named: "a", to: .init(name: "b", host: "x", port: 3)))
    XCTAssertEqual(
      StackController.loadSavedInterfaces(from: defaults)?.map(\.name).sorted(), ["a", "b"])
  }

  // MARK: - Detail rows

  func testStatusBlockBecomesLabelledRowsInSections() {
    let block = """
       TCPInterface[gw/127.0.0.1:1]
          Network   : testnet
          Status    : Up
          Rem.Tr.ID : <abcd>
          Traffic   : ↑1 KB  2 bps
                      ↓3 KB  4 bps
      """
    let sections = InterfaceStatusRows.sections(from: block)
    XCTAssertEqual(sections.map(\.title), ["Status", "Traffic", "Remote Peer"])
    XCTAssertEqual(sections[0].rows.map(\.label), ["Network", "Status"])
    XCTAssertEqual(sections[1].rows.first?.value, "↑1 KB  2 bps\n↓3 KB  4 bps")
    XCTAssertEqual(sections[2].rows.first?.label, "Remote transport ID")
  }
}
