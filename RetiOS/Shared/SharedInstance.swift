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
import ReticulumSwift

/// The shared instance the packet tunnel runs, and where the app finds it.
///
/// A packet tunnel can't host a network listener (TN3120), so the instance listens on a Unix
/// socket in the App Group container instead of TCP 37428.
enum SharedInstance {
  static let appGroup = "group.dev.sprell.retios"

  /// The App Group container both processes can read and write, or `nil` without the
  /// entitlement.
  static var container: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
  }

  /// The instance's config directory and socket under `container`.
  ///
  /// The socket sits at the container's root: `sun_path` holds 103 bytes. On a device the
  /// container is about 84 bytes, so `rns.sock` and the control socket `rns.sock.rpc` fit.
  static func paths(in container: URL) -> (configDirectory: URL, socketPath: String) {
    (
      container.appendingPathComponent("rns", isDirectory: true),
      container.appendingPathComponent("rns.sock").path
    )
  }

  /// Connects to the instance at `socketPath` and hangs up: "connected", or why it couldn't.
  static func probe(socketPath: String, timeout: TimeInterval = 1) -> String {
    let client = LocalInterface(name: "Probe", socketPath: socketPath)
    client.connectTimeout = timeout
    defer { client.stop() }
    do {
      try client.start()
      return "connected"
    } catch {
      return "\(error)"
    }
  }

  /// What the tunnel runs. iOS runs one VPN at a time, so the background node and the
  /// Yggdrasil node share the one tunnel, and each has its own setting.
  struct TunnelPlan: Equatable {
    var yggdrasil: Bool
    var sharedInstance: Bool

    /// The VPN entry's Server in iOS Settings: what the tunnel runs.
    var serverLabel: String {
      switch (sharedInstance, yggdrasil) {
      case (true, true): return "Reticulum background node and Yggdrasil"
      case (true, false): return "Reticulum background node"
      default: return "Yggdrasil"
      }
    }

    /// The VPN entry's Account: the Yggdrasil node's key, only while Yggdrasil runs.
    func account(yggdrasilKey: String?) -> String? { yggdrasil ? yggdrasilKey : nil }
  }

  /// The tunnel profile's provider configuration.
  ///
  /// The Yggdrasil JSON holds the node key, so it stays in the profile while Yggdrasil is off.
  ///
  /// The background node's interfaces travel as values, not config text: the Swift config
  /// parser has no quoting, so a passphrase holding `#` would lose its tail in a file.
  static func providerConfiguration(
    json: Data, yggdrasil: Bool, sharedInstance: Bool,
    interfaces: [ReticulumConfig.InterfaceConfig] = []
  ) -> [String: Any] {
    [
      "json": json, "yggdrasil": yggdrasil, "sharedInstance": sharedInstance,
      "interfaces": interfaces.map {
        ["name": $0.name, "type": $0.type, "parameters": $0.parameters] as [String: Any]
      },
    ]
  }

  /// The interfaces a profile asks the background node to run.
  ///
  /// 0.15.0 also put AutoInterface in the profile, and a tunnel that stays up keeps its old one.
  static func interfaces(providerConfiguration: [String: Any]?)
    -> [ReticulumConfig.InterfaceConfig]
  {
    let blocks = providerConfiguration?["interfaces"] as? [[String: Any]] ?? []
    return blocks.compactMap { block in
      guard let name = block["name"] as? String, let type = block["type"] as? String,
        type != "AutoInterface"
      else { return nil }
      return ReticulumConfig.InterfaceConfig(
        name: name, type: type, enabled: true,
        parameters: block["parameters"] as? [String: String] ?? [:])
    }
  }

  /// The background node's RPC key, from its transport identity in the shared container, as
  /// `rnstatus` derives it.
  static func rpcKey(in container: URL) throws -> Data {
    try rpcKey(configDirectory: paths(in: container).configDirectory)
  }

  /// The key of the instance in `configDirectory`: the config's `rpc_key`, or the one derived from
  /// its transport identity (`Reticulum.py:399-400`).
  static func rpcKey(configDirectory: URL) throws -> Data {
    let config = ReticulumConfig.load(from: configDirectory.appendingPathComponent("config"))
    return try config?.reticulum.rpcKey
      ?? RPCClient.authkey(storagePath: InstanceConnection.storagePath(for: configDirectory))
  }

  /// The client that reads the background node's interface stats over its control socket.
  static func controlClient(in container: URL) throws -> RPCClient {
    // `Reticulum.Configuration.controlSocketPath`: the shared socket's path plus ".rpc".
    RPCClient(
      authkey: try rpcKey(in: container), socketPath: paths(in: container).socketPath + ".rpc")
  }
}

extension SharedInstance.TunnelPlan {
  /// Reads a profile.
  ///
  /// One saved before the background node existed has only the JSON, and ran Yggdrasil.
  init(providerConfiguration: [String: Any]?) {
    let stored = providerConfiguration ?? [:]
    yggdrasil = stored["yggdrasil"] as? Bool ?? (stored["json"] != nil)
    sharedInstance = stored["sharedInstance"] as? Bool ?? false
  }
}
