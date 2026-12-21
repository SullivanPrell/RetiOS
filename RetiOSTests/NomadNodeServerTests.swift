//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import NomadNet
import ReticulumSwift
import XCTest

@testable import RetiOS

/// Serving the Pages folder as a `nomadnetwork.node`, as Python NomadNet's `Node` does.
final class NomadNodeServerTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("nnserve-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
  }

  private func page(_ relative: String, _ text: String) throws -> RetiOS.MicronPage {
    let url = root.appendingPathComponent(relative)
    try Data(text.utf8).write(to: url)
    return RetiOS.MicronPage(
      relativePath: relative, url: url, modified: Date(), byteCount: text.utf8.count)
  }

  /// `Node.py:65-86`: each page at `/page/<relative path>`, and the default index when there's no
  /// `index.mu`.
  func testEachPageIsServedAtItsRequestPath() throws {
    let transport = Transport()
    let server = try NomadNodeServer(identity: Identity(), transport: transport)
    server.serve(pages: [try page("about.mu", "a"), try page("sub/more.mu", "b")])
    XCTAssertEqual(server.servedPaths, ["/page/about.mu", "/page/index.mu", "/page/sub/more.mu"])

    server.serve(pages: [try page("index.mu", "home")])
    XCTAssertEqual(server.servedPaths, ["/page/index.mu"], "a removed page is no longer served")
  }

  func testTheDestinationIsTheNodeAddress() throws {
    let identity = Identity()
    let server = try NomadNodeServer(identity: identity, transport: Transport())
    XCTAssertEqual(
      server.destination.hash,
      Destination.hash(identity: identity, appName: "nomadnetwork", aspects: ["node"]))
  }

  /// `Node.py:124-158`: a page is its file's bytes, read at request time.
  func testAPageIsItsFileReadWhenRequested() throws {
    let about = try page("about.mu", "first")
    try Data("edited".utf8).write(to: about.url)
    XCTAssertEqual(
      NomadNodeServer.response(for: about.url, remoteIdentity: nil), Data("edited".utf8))
  }

  func testTheDefaultIndexIsNomadNetsPlaceholder() {
    XCTAssertEqual(NomadNodeServer.defaultIndex, Data(NNNode.defaultIndexPage.utf8))
  }

  /// `Node.py:288-316`: a `<page>.allowed` file lists the identity hashes that may read the page.
  func testAnAllowedListAdmitsOnlyTheIdentitiesItNames() throws {
    let about = try page("about.mu", "secret")
    let friend = Identity()
    try Data("\(friend.hash.hexString)\n\n".utf8)
      .write(to: root.appendingPathComponent("about.mu.allowed"))

    XCTAssertEqual(
      NomadNodeServer.response(for: about.url, remoteIdentity: friend), Data("secret".utf8))
    let denied = Data(NNNode.defaultNotAllowedPage.utf8)
    XCTAssertEqual(NomadNodeServer.response(for: about.url, remoteIdentity: Identity()), denied)
    XCTAssertEqual(NomadNodeServer.response(for: about.url, remoteIdentity: nil), denied)
  }

  /// Python runs an executable `.allowed` file for its list; this app can't, so it denies.
  func testAnExecutableAllowedListDeniesEveryone() throws {
    let about = try page("about.mu", "secret")
    let friend = Identity()
    let allowed = root.appendingPathComponent("about.mu.allowed")
    try Data(friend.hash.hexString.utf8).write(to: allowed)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: allowed.path)
    XCTAssertEqual(
      NomadNodeServer.response(for: about.url, remoteIdentity: friend),
      Data(NNNode.defaultNotAllowedPage.utf8))
  }

  func testAPageWithNoAllowedListIsOpen() throws {
    let about = try page("about.mu", "open")
    XCTAssertEqual(
      NomadNodeServer.response(for: about.url, remoteIdentity: Identity()), Data("open".utf8))
  }

  /// `Node.py:346-351`: the announce carries the node name as UTF-8.
  func testTheAnnounceCarriesTheName() {
    XCTAssertEqual(NomadNodeServer.announceData(name: "Pocket"), Data("Pocket".utf8))
    XCTAssertEqual(NomadNodeServer.announceData(name: ""), Data("Anonymous Peer's Node".utf8))
  }
}
