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
import NomadNet
import ReticulumSwift

/// Serves the Pages folder as a `nomadnetwork.node` while the app runs.
///
/// Mirrors Python NomadNet's `Node` (`nomadnet/Node.py`) for static pages: each page is its file's
/// bytes at `/page/<relative path>`, behind its `.allowed` list.
///
/// shortcut: no executable pages, `/file/` or `/media` requests; port `Node.serve_file` and
/// `serve_media` when pages here link to them.
final class NomadNodeServer {
  let destination: Destination
  private let transport: Transport
  /// The request paths registered on `destination`, sorted.
  private(set) var servedPaths: [String] = []

  init(identity: Identity, transport: Transport) throws {
    destination = try Destination(
      identity: identity, direction: .in, kind: .single, appName: "nomadnetwork",
      aspects: ["node"])
    self.transport = transport
    transport.register(destination: destination)
  }

  /// Registers `pages` and drops paths no longer among them (`Node.py:65-86`).
  func serve(pages: [MicronPage]) {
    for path in servedPaths { destination.deregisterRequestHandler(path: path) }
    var handlers: [String: @Sendable (Identity?) -> Data?] = [
      "/page/" + MicronPageStore.indexPageName: { _ in Self.defaultIndex }
    ]
    for page in pages {
      let url = page.url
      handlers["/page/" + page.relativePath] = { Self.response(for: url, remoteIdentity: $0) }
    }
    for (path, respond) in handlers {
      destination.registerRequestHandler(path: path, allow: .all) { _, _, _, link, _ in
        respond(link.remoteIdentity)
      }
    }
    servedPaths = handlers.keys.sorted()
  }

  /// Announces the node, with its name as the app data (`Node.py:346-351`).
  func announce(name: String) {
    _ = try? transport.announce(
      destination: destination, appData: Self.announceData(name: name))
  }

  func stop() {
    for path in servedPaths { destination.deregisterRequestHandler(path: path) }
    servedPaths = []
    transport.deregister(destination: destination)
  }

  /// Python names an unnamed node after its peer's display name, `Anonymous Peer` by default
  /// (`Node.py:45-46`, `NomadNetworkApp.py:323`).
  static func announceData(name: String) -> Data {
    Data((name.isEmpty ? "Anonymous Peer's Node" : name).utf8)
  }

  static let defaultIndex = Data(NNNode.defaultIndexPage.utf8)
  static let notAllowed = Data(NNNode.defaultNotAllowedPage.utf8)

  /// A page's bytes, or Python's not-allowed page (`Node.py:124-158`).
  static func response(for file: URL, remoteIdentity: Identity?) -> Data? {
    guard requestAllowed(file, remoteIdentity: remoteIdentity) else { return notAllowed }
    return try? Data(contentsOf: file)
  }

  /// Mirrors Python `Node.request_allowed` (`Node.py:288-316`): open without a `.allowed` file,
  /// otherwise only to the identity hashes it lists, one hex hash per line (`Node.py:301-306`).
  ///
  /// Python runs an executable `.allowed` file for its list. This app runs nothing, so such a page
  /// is denied to everyone.
  static func requestAllowed(_ file: URL, remoteIdentity: Identity?) -> Bool {
    if file.lastPathComponent.lowercased().hasSuffix(MicronPageStore.allowedSuffix) {
      return false
    }
    let allowed = URL(fileURLWithPath: file.path + MicronPageStore.allowedSuffix)
    let manager = FileManager.default
    guard manager.fileExists(atPath: allowed.path) else { return true }
    guard !manager.isExecutableFile(atPath: allowed.path),
      let text = try? String(contentsOf: allowed, encoding: .utf8),
      let remote = remoteIdentity?.hash
    else { return false }
    // Python keeps only lines of exactly 32 hex characters, untrimmed.
    return text.split(whereSeparator: \.isNewline)
      .filter { $0.count == 32 }
      .compactMap { Data(hexString: String($0)) }
      .contains(remote)
  }
}
