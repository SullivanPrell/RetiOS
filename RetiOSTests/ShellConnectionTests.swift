//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

// The Shell tab is iPhone and iPad only.
#if os(iOS)
import XCTest

@testable import RetiOS

@MainActor
final class ShellConnectionTests: XCTestCase {
  func testOutputWaitsForTheTerminal() {
    let shell = ShellConnection()
    shell.handle(.connected(serverVersion: "0.3.0"))
    shell.handle(.output(Data("one ".utf8)))
    var shown = Data()
    shell.terminalSink = { shown.append($0) }
    shell.handle(.output(Data("two".utf8)))
    XCTAssertEqual(shown, Data("one two".utf8))
    XCTAssertEqual(shell.phase, .connected)
  }

  /// Python's initiator hangs up on any error (`initiator.py:192-197`); the first reason stays.
  func testErrorEndsTheSessionAndKeepsItsReason() {
    let shell = ShellConnection()
    var shown = Data()
    shell.terminalSink = { shown.append($0) }
    shell.handle(.error("Identity not allowed", fatal: true))
    shell.handle(.closed)
    XCTAssertEqual(shell.phase, .ended("Identity not allowed"))
    XCTAssertFalse(shell.isActive)
    XCTAssertEqual(shown, Data("\r\n[Identity not allowed]\r\n".utf8))
  }
}
#endif
