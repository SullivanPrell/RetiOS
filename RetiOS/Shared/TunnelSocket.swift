//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Darwin
import Foundation

/// A Unix stream socket in the App Group container, shared by the app and the packet tunnel.
///
/// TN3120 rules out a network listener in a packet tunnel, so the shared instance can't serve
/// the app on 127.0.0.1:37428. Python's shared instance also runs over `AF_UNIX`
/// (`RNS/Reticulum.py:874-885`). This echo proves the two processes reach each other (RI-09).
/// Compiled into both the app and the `YggdrasilTunnel` extension.
enum TunnelSocket {
  static let appGroup = "group.dev.sprell.retios"

  enum Failure: Error, Equatable, CustomStringConvertible {
    case pathTooLong
    case posix(String, Int32)
    case closed

    var description: String {
      switch self {
      case .pathTooLong: return "path longer than sun_path"
      case .posix(let call, let code): return "\(call): \(String(cString: strerror(code)))"
      case .closed: return "closed with no reply"
      }
    }
  }

  /// `rns.sock` in the App Group container, or nil when the entitlement is missing.
  static func containerPath() -> String? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
      .appending(path: "rns.sock").path(percentEncoded: false)
  }

  /// Listens on `path` and answers each connection's first line with `pong <line>`.
  final class EchoServer: Sendable {
    private let source: DispatchSourceRead

    init(path: String) throws {
      var addr = try TunnelSocket.address(path)
      let fd = try TunnelSocket.openSocket()
      // A crashed extension leaves its socket file behind, and bind fails on an existing name.
      unlink(path)
      let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bound == 0, listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
        let code = errno
        close(fd)
        throw Failure.posix("bind", code)
      }
      let queue = DispatchQueue(label: "RetiOS.TunnelSocket.accept")
      source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler {
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return }
        TunnelSocket.setTimeout(client, 2)
        DispatchQueue.global(qos: .utility).async {
          if let line = TunnelSocket.readLine(client) {
            _ = TunnelSocket.writeAll(client, "pong \(line)\n")
          }
          close(client)
        }
      }
      source.setCancelHandler {
        close(fd)
        unlink(path)
      }
      source.resume()
    }

    func stop() { source.cancel() }
  }

  /// Sends `ping` to the server at `path` and returns its reply line.
  static func ping(path: String, timeout: TimeInterval) throws -> String {
    var addr = try address(path)
    let fd = try openSocket()
    defer { close(fd) }
    setTimeout(fd, timeout)
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { throw Failure.posix("connect", errno) }
    guard writeAll(fd, "ping\n") else { throw Failure.posix("write", errno) }
    guard let line = readLine(fd) else { throw Failure.closed }
    return line
  }

  // MARK: - POSIX helpers

  private static func address(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    // Keep one byte for the terminator; the zeroed struct supplies it.
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
      throw Failure.pathTooLong
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    return addr
  }

  private static func openSocket() throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.posix("socket", errno) }
    // A write to a peer that hung up would otherwise raise SIGPIPE and end the process.
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    return fd
  }

  private static func setTimeout(_ fd: Int32, _ seconds: TimeInterval) {
    var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1e6))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
  }

  private static func writeAll(_ fd: Int32, _ text: String) -> Bool {
    var bytes = Array(text.utf8)[...]
    while !bytes.isEmpty {
      let sent = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
      if sent < 0 && errno == EINTR { continue }
      guard sent > 0 else { return false }
      bytes = bytes.dropFirst(sent)
    }
    return true
  }

  /// Reads up to the first newline, at most 1 KiB; nil on EOF, timeout or error.
  private static func readLine(_ fd: Int32) -> String? {
    var line: [UInt8] = []
    var byte: UInt8 = 0
    while line.count < 1024 {
      let got = read(fd, &byte, 1)
      if got < 0 && errno == EINTR { continue }
      guard got == 1 else { return nil }
      if byte == UInt8(ascii: "\n") { return String(decoding: line, as: UTF8.self) }
      line.append(byte)
    }
    return nil
  }
}
