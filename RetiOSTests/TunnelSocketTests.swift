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

/// The Unix socket the app and the packet tunnel share in the App Group container (RI-09).
final class TunnelSocketTests: XCTestCase {
  /// The simulator's temporary directory is longer than `sun_path`, so use `/tmp`.
  private func shortPath() -> String { "/tmp/rt-\(UUID().uuidString.prefix(8)).sock" }

  func testPingGetsPongFromEchoServer() throws {
    let path = shortPath()
    let server = try TunnelSocket.EchoServer(path: path)
    defer { server.stop() }
    XCTAssertEqual(try TunnelSocket.ping(path: path, timeout: 2), "pong ping")
  }

  /// A crashed extension leaves its socket file behind; the next start must still bind.
  func testBindsOverStaleSocketFile() throws {
    let path = shortPath()
    XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data()))
    let server = try TunnelSocket.EchoServer(path: path)
    defer { server.stop() }
    XCTAssertEqual(try TunnelSocket.ping(path: path, timeout: 2), "pong ping")
  }

  func testPingFailsWithNoServer() {
    XCTAssertThrowsError(try TunnelSocket.ping(path: shortPath(), timeout: 1))
  }

  func testStopRemovesTheSocketFile() throws {
    let path = shortPath()
    let server = try TunnelSocket.EchoServer(path: path)
    server.stop()
    let deadline = Date().addingTimeInterval(2)
    while FileManager.default.fileExists(atPath: path), Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    XCTAssertThrowsError(try TunnelSocket.ping(path: path, timeout: 1))
  }

  /// `sun_path` holds 104 bytes; binding a truncated name would put the socket somewhere else.
  func testRejectsPathLongerThanSunPath() {
    let path = "/tmp/" + String(repeating: "a", count: 120)
    XCTAssertThrowsError(try TunnelSocket.EchoServer(path: path)) {
      XCTAssertEqual($0 as? TunnelSocket.Failure, .pathTooLong)
    }
    XCTAssertThrowsError(try TunnelSocket.ping(path: path, timeout: 1)) {
      XCTAssertEqual($0 as? TunnelSocket.Failure, .pathTooLong)
    }
  }
}
