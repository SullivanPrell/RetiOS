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

/// One end of a wire between two transports, which can lose packets on the way out.
private final class Wire: Interface, @unchecked Sendable {
  let name: String
  var bitrate = 10_000_000
  var isOnline = true
  var hwMtu: Int? = 500
  let interfaceState = InterfaceState()
  weak var peer: Wire?
  /// Delivers in order and off the sender's stack, as a socket does.
  private let queue = DispatchQueue(label: "wire")
  var inboundHandler: (@Sendable (Packet, any Interface) -> Void)?
  var rawInboundHandler: (@Sendable (Data, any Interface) -> Void)?
  /// Says which outgoing packets are lost.
  ///
  /// Called on the sender's thread.
  var loses: (Packet) -> Bool = { _ in false }

  init(_ name: String) { self.name = name }
  func start() { isOnline = true }
  func stop() { isOnline = false }

  func send(_ packet: Packet) throws {
    guard !loses(packet), let peer else { return }
    let copy = try Packet.unpack(packet.pack())
    queue.async { peer.inboundHandler?(copy, peer) }
  }
}

/// Loading pages from two nodes over a wire, with one submit each.
@MainActor
final class NomadNetPageLoadTests: XCTestCase {
  private var root: URL!
  private var stack: Reticulum!
  private var remote: Transport!
  private var near: Wire!
  private var far: Wire!
  private var nodes: [NomadNodeServer] = []
  private var browser: ReticulumNomadNetBrowser!
  private var loaded: [NomadNetURL] = []
  private var errors: [String] = []

  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "load-\(UUID().uuidString)")
    stack = Reticulum(configuration: .init(storagePath: root, shareInstance: false))
    try stack.start()
    remote = Transport()
    // This is about loading pages, so neither end grinds proof-of-work stamps.
    for transport in [stack.transport, remote!] {
      transport.stamps.enabled = false
      transport.stamps.lrEnforced = false
      transport.stamps.stampDestinations = false
      transport.stamps.stampPRs = false
      transport.stamps.stampLRs = false
    }
    near = Wire("near")
    far = Wire("far")
    near.peer = far
    far.peer = near
    stack.transport.register(interface: near)
    remote.register(interface: far)
    for _ in 0..<2 {
      let node = try NomadNodeServer(identity: Identity(), transport: remote)
      node.serve(pages: [])
      nodes.append(node)
    }
    browser = ReticulumNomadNetBrowser(transport: stack.transport)
    browser.onPageParsed = { [weak self] _, url in
      MainActor.assumeIsolated { self?.loaded.append(url) }
    }
    browser.onError = { [weak self] reason, _ in
      MainActor.assumeIsolated { self?.errors.append(reason) }
    }
  }

  override func tearDown() async throws {
    browser.closePageLink()
    stack.stop()
    try? FileManager.default.removeItem(at: root)
  }

  private func home(_ index: Int) -> NomadNetURL {
    NomadNetURL.parse(nodes[index].destination.hash.hexString)!
  }

  private func wait(
    _ what: String, seconds: TimeInterval = 5, line: UInt = #line, until done: () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() {
      guard Date() < deadline else {
        XCTFail("timed out waiting for \(what); errors: \(errors)", line: line)
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// Opening a second node closes the first node's link.
  ///
  /// That close marked the new page as superseded, so it arrived and was dropped, and the spinner
  /// never stopped.
  func testAPageOnAnotherNodeLoadsTheFirstTime() async throws {
    browser.navigate(to: home(0))
    try await wait("the first node's page") { loaded == [home(0)] }
    browser.navigate(to: home(1))
    try await wait("the second node's page") { loaded == [home(0), home(1)] }
    XCTAssertEqual(errors, [])
  }

  func testALinkThatNeverEstablishesIsTriedAgainOverAFreshPath() async throws {
    var requests = 0
    near.loses = { packet in
      guard packet.packetType == .linkRequest else { return false }
      requests += 1
      return requests == 1
    }
    browser.navigate(to: home(0))
    try await wait("the lost link request") { requests == 1 && browser.pageLink != nil }
    // What the link's own watchdog does once its establishment time is up.
    browser.pageLink?.close()
    try await wait("the page") { loaded == [home(0)] }
    XCTAssertEqual(requests, 2)
    XCTAssertEqual(errors, [])
  }

  func testASecondFailureIsReported() async throws {
    var requests = 0
    near.loses = { packet in
      guard packet.packetType == .linkRequest else { return false }
      requests += 1
      return true
    }
    browser.navigate(to: home(0))
    for attempt in 1...2 {
      try await wait("attempt \(attempt)") { requests == attempt && browser.pageLink != nil }
      browser.pageLink?.close()
    }
    try await wait("the error") { errors.count == 1 }
    XCTAssertEqual(requests, 2)
  }

  /// After the phone wakes, the old link still looks open but nothing answers on it.
  func testAPageAskedForOverADeadLinkIsAskedForAgain() async throws {
    browser.navigate(to: home(0))
    try await wait("the first page") { loaded.count == 1 }
    let dead = browser.pageLink
    near.loses = { $0.packetType != .linkRequest && $0.destinationHash == dead?.linkID }
    browser.reload()
    dead?.close()
    try await wait("the page again") { loaded.count == 2 }
    XCTAssertFalse(browser.pageLink === dead)
    XCTAssertEqual(errors, [])
  }

  /// A form may have reached the node before its link died, so it's never sent twice.
  func testAFormSentOverADeadLinkIsNotSentAgain() async throws {
    browser.navigate(to: home(0))
    try await wait("the first page") { loaded.count == 1 }
    let dead = browser.pageLink
    near.loses = { $0.packetType != .linkRequest && $0.destinationHash == dead?.linkID }
    browser.navigate(to: home(0), fields: ["message": "hi"])
    dead?.close()
    try await wait("the error") { errors.count == 1 }
    XCTAssertEqual(loaded.count, 1)
  }

  /// A path request sent before any interface is up, or lost on the way, went unanswered until
  /// the wait ran out.
  func testALostPathRequestIsSentAgain() async throws {
    browser.pathRequestInterval = 0.5
    var requests = 0
    near.loses = { packet in
      guard packet.destinationType == .plain else { return false }
      requests += 1
      return requests == 1
    }
    browser.navigate(to: home(0))
    try await wait("the page") { loaded == [home(0)] }
    XCTAssertGreaterThan(requests, 1)
  }
}
