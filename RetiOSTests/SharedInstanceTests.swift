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

/// The shared instance the packet tunnel runs on the App Group socket (RI-09).
final class SharedInstanceTests: XCTestCase {
  /// The simulator's temporary directory is longer than `sun_path`, so use `/tmp`.
  private func shortPath() -> String { "/tmp/rt-\(UUID().uuidString.prefix(8)).sock" }

  func testProbeReachesASharedInstanceOnThePath() throws {
    let path = shortPath()
    let server = PosixTCPServer(name: "Shared Instance", socketPath: path)
    try server.start()
    defer { server.stop() }
    XCTAssertEqual(SharedInstance.probe(socketPath: path), "connected")
  }

  func testProbeReportsWhyItCouldNotConnect() {
    let path = shortPath()
    XCTAssertEqual(
      SharedInstance.probe(socketPath: path),
      "could not connect to shared instance at \(path)")
  }

  func testSocketAndConfigLiveInTheContainer() {
    let container = URL(fileURLWithPath: "/group", isDirectory: true)
    let paths = SharedInstance.paths(in: container)
    XCTAssertEqual(paths.configDirectory.path, "/group/rns")
    XCTAssertEqual(paths.socketPath, "/group/rns.sock")
  }

  // MARK: - What the tunnel runs

  func testProfileCarriesEachSettingSeparately() {
    let json = Data("{}".utf8)
    for (yggdrasil, sharedInstance) in [(true, true), (true, false), (false, true)] {
      let stored = SharedInstance.providerConfiguration(
        json: json, yggdrasil: yggdrasil, sharedInstance: sharedInstance)
      XCTAssertEqual(
        SharedInstance.TunnelPlan(providerConfiguration: stored),
        SharedInstance.TunnelPlan(yggdrasil: yggdrasil, sharedInstance: sharedInstance))
      // The node key lives in the JSON, so it survives Yggdrasil being off.
      XCTAssertEqual(stored["json"] as? Data, json)
    }
  }

  /// A profile saved before the background node existed ran Yggdrasil only.
  func testProfileWithOnlyTheYggdrasilConfigRunsYggdrasil() {
    XCTAssertEqual(
      SharedInstance.TunnelPlan(providerConfiguration: ["json": Data("{}".utf8)]),
      SharedInstance.TunnelPlan(yggdrasil: true, sharedInstance: false))
    XCTAssertEqual(
      SharedInstance.TunnelPlan(providerConfiguration: nil),
      SharedInstance.TunnelPlan(yggdrasil: false, sharedInstance: false))
  }

  /// iOS Settings shows the profile's server and account: they name what runs, and the
  /// Yggdrasil key appears only while Yggdrasil does.
  func testVPNSettingsDescribeWhatTheTunnelRuns() {
    let key = "ab12"
    let backgroundOnly = SharedInstance.TunnelPlan(yggdrasil: false, sharedInstance: true)
    XCTAssertEqual(backgroundOnly.serverLabel, "Reticulum background node")
    XCTAssertNil(backgroundOnly.account(yggdrasilKey: key))

    let yggdrasilOnly = SharedInstance.TunnelPlan(yggdrasil: true, sharedInstance: false)
    XCTAssertEqual(yggdrasilOnly.serverLabel, "Yggdrasil")
    XCTAssertEqual(yggdrasilOnly.account(yggdrasilKey: key), key)

    let both = SharedInstance.TunnelPlan(yggdrasil: true, sharedInstance: true)
    XCTAssertEqual(both.serverLabel, "Reticulum background node and Yggdrasil")
    XCTAssertEqual(both.account(yggdrasilKey: key), key)
  }

  // MARK: - The background node's interfaces (RI-09 step 3)

  func testBackgroundNodeRunsAutoAndEveryGatewayItCanDial() {
    let saved: [StackController.SavedInterface] = [
      .init(name: "gw", host: "example.net", port: 4242, passphrase: "a#b"),
      .init(name: "bb", host: "2001:db8::1", port: 4243, kind: .backbone),
      .init(name: "ygg", host: "200:1::1", port: 4244, kind: .yggdrasil),
    ]
    let blocks = StackController.backgroundNodeInterfaces(saved)

    XCTAssertEqual(blocks.map(\.name), ["AutoInterface", "gw", "bb"])
    XCTAssertEqual(
      blocks.map(\.type), ["AutoInterface", "TCPClientInterface", "BackboneInterface"])
    XCTAssertEqual(blocks[1]["target_host"], "example.net")
    XCTAssertEqual(blocks[1].int("target_port"), 4242)
    XCTAssertEqual(blocks[1]["passphrase"], "a#b")
    XCTAssertEqual(blocks[2]["target_host"], "2001:db8::1")
  }

  func testProfileCarriesTheInterfacesUnchanged() {
    let blocks = [
      ReticulumConfig.InterfaceConfig(
        name: "gw", type: "TCPClientInterface", enabled: true,
        parameters: ["target_host": "h", "target_port": "1", "passphrase": "a#b = c"])
    ]
    let profile = SharedInstance.providerConfiguration(
      json: Data(), yggdrasil: false, sharedInstance: true, interfaces: blocks)
    let read = SharedInstance.interfaces(providerConfiguration: profile)

    XCTAssertEqual(read.map(\.name), ["gw"])
    XCTAssertEqual(read.map(\.type), ["TCPClientInterface"])
    XCTAssertEqual(read.first?.parameters, blocks[0].parameters)
    XCTAssertEqual(read.first?.enabled, true)
    XCTAssertEqual(SharedInstance.interfaces(providerConfiguration: nil).count, 0)
  }

  func testTheAppAttachesOnlyWhenTheNodeCarriesEveryInterface() {
    let gateway = StackController.SavedInterface(name: "gw", host: "h", port: 1)
    let yggPeer = StackController.SavedInterface(
      name: "ygg", host: "200:1::1", port: 2, kind: .yggdrasil)

    XCTAssertTrue(StackController.backgroundNodeCarries([gateway], i2pPeers: 0))
    // The extension's own sockets bypass its tunnel, so it can't reach a Yggdrasil peer.
    XCTAssertFalse(StackController.backgroundNodeCarries([gateway, yggPeer], i2pPeers: 0))
    XCTAssertFalse(StackController.backgroundNodeCarries([gateway], i2pPeers: 1))
  }
}
