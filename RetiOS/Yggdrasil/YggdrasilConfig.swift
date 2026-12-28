//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

// The Yggdrasil node configuration: the JSON that the engine's StartJSON reads, as an editable
// dictionary. Adapted from yggdrasil-ios `ConfigurationProxy`.
//
// The engine generates the config and keys (MobileGenerateConfigJSON), so the private-key format is
// what yggdrasil-go expects. The app saves the JSON and the extension reads it back unchanged.
import Foundation
import Yggdrasil

/// An editable Yggdrasil node configuration.
final class YggdrasilConfig {
  /// The underlying config dictionary (JSON object).
  ///
  /// Mutated in place.
  private(set) var dict: [String: Any]

  /// Create a fresh configuration with a newly generated node key.
  /// - Parameter multicastEnabled: enable LAN peer discovery over IPv6
  ///   multicast. Off by default. It needs the multicast entitlement (separate
  ///   Apple approval). Internet peers work without it.
  init(multicastEnabled: Bool = false) {
    if let data = MobileGenerateConfigJSON(),
      let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    {
      dict = parsed
    } else {
      dict = [:]
    }
    normalize()
    setMulticastEnabled(multicastEnabled)
  }

  /// Rehydrate a configuration from previously saved JSON.
  init?(json: Data) {
    guard let parsed = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
      return nil
    }
    dict = parsed
    normalize()
  }

  /// Force the mobile-safe settings the extension requires, regardless of
  /// what was generated or previously stored.
  ///
  /// The system tunnel provides the
  /// TUN, so it never listens for inbound peerings and never binds an admin
  /// socket (the sandbox can't anyway).
  private func normalize() {
    dict["Listen"] = [String]()
    dict["AdminListen"] = "none"
  }

  // MARK: - Editable fields

  /// Yggdrasil peer URIs, for example, "tls://host:port", "quic://host:port",
  /// "tcp://host:port".
  ///
  /// The node dials these to join the mesh.
  var peers: [String] {
    get { dict["Peers"] as? [String] ?? [] }
    set { dict["Peers"] = newValue }
  }

  /// Optional human-readable node name advertised in NodeInfo.
  var nodeName: String? {
    get { (dict["NodeInfo"] as? [String: Any])?["name"] as? String }
    set {
      var nodeInfo = dict["NodeInfo"] as? [String: Any] ?? [:]
      if let newValue, !newValue.isEmpty {
        nodeInfo["name"] = newValue
      } else {
        nodeInfo.removeValue(forKey: "name")
      }
      dict["NodeInfo"] = nodeInfo.isEmpty ? nil : nodeInfo
    }
  }

  /// Whether LAN multicast peer discovery is configured.
  var multicastEnabled: Bool {
    !((dict["MulticastInterfaces"] as? [[String: Any]]) ?? []).isEmpty
  }

  func setMulticastEnabled(_ enabled: Bool) {
    if enabled {
      if ((dict["MulticastInterfaces"] as? [[String: Any]]) ?? []).isEmpty {
        dict["MulticastInterfaces"] = [
          ["Regex": "en.*", "Beacon": true, "Listen": true, "Password": ""],
          ["Regex": "bridge.*", "Beacon": true, "Listen": true, "Password": ""],
        ]
      }
    } else {
      dict["MulticastInterfaces"] = [[String: Any]]()
    }
  }

  // MARK: - Derived identity

  /// The node's ed25519 public key in hex. yggdrasil-go stores PrivateKey as
  /// the 64-byte ed25519 key (32-byte seed ‖ 32-byte public key), so the public
  /// key is the trailing 32 bytes, derivable without the engine.
  var publicKeyHex: String? {
    guard let priv = dict["PrivateKey"] as? String, priv.count == 128 else { return nil }
    return String(priv.suffix(64))
  }

  // MARK: - Serialization

  func jsonData() -> Data? {
    try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
  }
}
