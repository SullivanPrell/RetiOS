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

/// The shared instance the packet tunnel runs, and where the app finds it (RI-09).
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
  /// The socket sits at the container's root: `sun_path` holds 103 bytes, and the device
  /// spike showed this path fits.
  static func paths(in container: URL) -> (configDirectory: URL, socketPath: String) {
    (
      container.appendingPathComponent("rns", isDirectory: true),
      container.appendingPathComponent("rns.sock").path
    )
  }

  /// Connects to the instance at `socketPath` and hangs up: "connected", or why it couldn't.
  static func probe(socketPath: String) -> String {
    let client = LocalInterface(name: "Probe", socketPath: socketPath)
    client.connectTimeout = 1
    defer { client.stop() }
    do {
      try client.start()
      return "connected"
    } catch {
      return "\(error)"
    }
  }
}
