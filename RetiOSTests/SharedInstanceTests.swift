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

/// The shared instance the packet tunnel runs on the App Group socket.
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

  // MARK: - The background node's interfaces

  func testBackgroundNodeRunsEveryGatewayItCanDial() {
    let saved: [StackController.SavedInterface] = [
      .init(name: "gw", host: "example.net", port: 4242, passphrase: "a#b"),
      .init(name: "bb", host: "2001:db8::1", port: 4243, kind: .backbone),
      .init(name: "ygg", host: "200:1::1", port: 4244, kind: .yggdrasil),
    ]
    let blocks = StackController.backgroundNodeInterfaces(saved)

    XCTAssertEqual(blocks.map(\.name), ["gw", "bb"])
    XCTAssertEqual(blocks.map(\.type), ["TCPClientInterface", "BackboneInterface"])
    XCTAssertEqual(blocks[0]["target_host"], "example.net")
    XCTAssertEqual(blocks[0].int("target_port"), 4242)
    XCTAssertEqual(blocks[0]["passphrase"], "a#b")
    XCTAssertEqual(blocks[1]["target_host"], "2001:db8::1")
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

  /// A tunnel that stays up keeps its old profile, and 0.15.0 put AutoInterface in it.
  func testAnOldProfilesAutoInterfaceIsSkipped() {
    let blocks = ["AutoInterface", "TCPClientInterface"].map {
      ReticulumConfig.InterfaceConfig(name: $0, type: $0, enabled: true, parameters: [:])
    }
    let profile = SharedInstance.providerConfiguration(
      json: Data(), yggdrasil: false, sharedInstance: true, interfaces: blocks)
    XCTAssertEqual(
      SharedInstance.interfaces(providerConfiguration: profile).map(\.type),
      ["TCPClientInterface"])
  }

  /// An app that just attached has an empty table of its own, and lists the node's paths.
  func testPathsComeFromTheBackgroundNode() async throws {
    let container = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: container) }
    let paths = SharedInstance.paths(in: container)
    try FileManager.default.createDirectory(
      at: paths.configDirectory, withIntermediateDirectories: true)
    let node = try InstanceConnection.attach(
      configDirectory: paths.configDirectory, synthesizeInterfaces: false,
      localSocketPath: paths.socketPath)
    defer { node.stop() }
    node.reticulum.transport.stamps.enforced = false
    let peer = Transport()
    peer.stamps.stampDestinations = false  // A Debug build takes seconds to grind one.
    let link = LocalInterface(name: "peer", socketPath: paths.socketPath)
    peer.register(interface: link)
    try link.start()
    defer { link.stop() }
    let destination = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "test", aspects: ["path"])
    peer.register(destination: destination)
    try peer.announce(destination: destination)
    let deadline = Date().addingTimeInterval(5)
    while node.reticulum.transport.getPathTable().isEmpty, Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }

    let previous = Reticulum.rpcKey
    defer { Reticulum.rpcKey = previous }
    let app = StackController.makeStack(
      storage: container.appendingPathComponent("app/storage"), socketPath: paths.socketPath,
      rpcKey: try SharedInstance.rpcKey(in: container))
    let attached = try StackController.attachToSharedInstance(app, socketPath: paths.socketPath)
    defer { attached.stop() }
    try app.start()
    defer { app.stop() }
    XCTAssertEqual(app.transport.getPathTable().count, 0)
    let nodePaths = await StackController.pathTable(of: app)
    XCTAssertEqual(nodePaths.map(\.destinationHash), [destination.hash])
    XCTAssertEqual(nodePaths.first?.hops, node.reticulum.transport.getPathTable().first?.hops)
  }

  /// The app has its own identity, so its calls need the node's socket and key.
  func testTheAppsStackCallsTheBackgroundNode() throws {
    let previous = Reticulum.rpcKey
    defer { Reticulum.rpcKey = previous }
    let container = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: container) }
    let paths = SharedInstance.paths(in: container)
    try FileManager.default.createDirectory(
      at: paths.configDirectory, withIntermediateDirectories: true)
    let node = try InstanceConnection.attach(
      configDirectory: paths.configDirectory, synthesizeInterfaces: false,
      localSocketPath: paths.socketPath)
    defer { node.stop() }

    let app = StackController.makeStack(
      storage: container.appendingPathComponent("app/storage"), socketPath: paths.socketPath,
      rpcKey: try SharedInstance.rpcKey(in: container))
    let link = try StackController.attachToSharedInstance(app, socketPath: paths.socketPath)
    defer { link.stop() }
    try app.start()
    defer { app.stop() }
    XCTAssertTrue(app.wantsDestinationType("nomadnetwork.node"))
  }

  /// `Reticulum.py:399-400` and `:616-622`: the config's `rpc_key`, or the derived key.
  func testAnInstancesKeyComesFromItsFolder() throws {
    let previous = Reticulum.rpcKey
    defer { Reticulum.rpcKey = previous }
    let folder = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    XCTAssertThrowsError(try SharedInstance.rpcKey(configDirectory: folder))

    for config in ["[reticulum]\n", "[reticulum]\nrpc_key = c0ffee\n"] {
      Reticulum.rpcKey = nil
      try Data(config.utf8).write(to: folder.appendingPathComponent("config"))
      let node = try InstanceConnection.attach(
        configDirectory: folder, synthesizeInterfaces: false,
        localSocketPath: folder.appendingPathComponent("rns.sock").path)
      defer { node.stop() }
      XCTAssertEqual(
        try SharedInstance.rpcKey(configDirectory: folder), node.reticulum.rpcAuthenticationKey())
    }
    XCTAssertEqual(Reticulum.rpcKey, Data([0xc0, 0xff, 0xee]), "the control: the config was read")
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
