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
}
