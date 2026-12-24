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

/// Production NomadNetBrowser subclass that performs real page requests
/// over live RNS Links.
///
/// Protocol (mirrors Python Browser.request_page):
///   1. Check transport has a path to the destination hash.
///   2. If missing, request a path and *wait* for it to resolve (up to
///      `firstHopTimeout + timeout`) before proceeding, asking again while it waits.
///   3. Recall the remote identity, build an outbound Destination.
///   4. Reuse the page link while it is active and the request goes to the same
///      node, as `Browser.__load` does (Browser.py:1952-1956); otherwise tear it
///      down and initiate a new one. Partials get their own links, one per node,
///      never identified (Browser.py:1304-1324).
///   5. Once established, call link.request(path:nativeValue:) with the field/var
///      map INLINE (so a Python node reads it as a dict—see swift_devel/bugs/008;
///      the old encode()+data: path double-packed it).
///   6. Hand response bytes to handleResponse(_:url:) for Micron parsing.
///
/// Threading: every entry point is only ever invoked from `NomadNetController`
/// (a `@MainActor` type), so it runs on the main thread. The path-wait poll and
/// every link callback are scheduled back onto the main queue, keeping every
/// `Transport` access on the same thread as the initial call (Transport is not
/// internally serialized) and letting the link and request state be read and
/// written without a lock.
final class ReticulumNomadNetBrowser: NomadNetBrowser {

  private weak var transport: Transport?

  /// Local identity used to identify to the node on the link (Python
  /// `Browser` identifies the browsing peer so nodes can gate / personalise
  /// pages).
  ///
  /// Nil → can never identify (always anonymous).
  private let appIdentity: Identity?

  /// Per-node "identify on connect" predicate, mirroring Python NomadNet's
  /// `directory.should_identify_on_connect(destination_hash)`.
  ///
  /// Called at link
  /// establishment with the node's destination hash; return `true` to reveal
  /// the local identity to that node ("log in"). Nil / `false` → browse anonymously.
  /// Backed by a persisted per-node toggle in `NomadNetController`, so the
  /// answer is always fresh for whichever node is actually being contacted—correct
  /// for navigate, back/forward and reload alike (no pushed state).
  var shouldIdentify: ((Data) -> Bool)?

  /// How often to re-check `hasPath` while waiting for a path to resolve.
  private static let pathPollInterval: TimeInterval = 0.25

  /// How long to wait for a path before asking for it again, as LXMF's `PATH_REQUEST_WAIT` does.
  var pathRequestInterval: TimeInterval = 7

  /// Bumped on every page request.
  ///
  /// A page request still waiting on its path or its response compares against
  /// this and drops its result if the user has since navigated elsewhere—so a
  /// late answer can't clobber a newer page.
  private var currentGeneration = 0

  /// The link pages and downloads go over.
  private(set) var pageLink: Link?
  /// Links partials load over, by node.
  private var partialLinks: [Data: Link] = [:]
  /// Requests waiting for their link to establish, by link.
  private var waiting: [ObjectIdentifier: [(pending: Pending, start: (Link) -> Void)]] = [:]
  /// Requests sent and not yet answered, by link.
  private var running: [ObjectIdentifier: [Pending]] = [:]

  /// The response bytes and, for a file, the resource's metadata.
  typealias Response = Result<(data: Data, metadata: MsgPack.Value?), RequestError>

  struct RequestError: Error {
    let reason: String
    /// Whether a new path and link could get the answer this attempt didn't.
    var canRetry = false
  }

  init(
    transport: Transport,
    identity: Identity? = nil,
    timeout: TimeInterval = NomadNetBrowser.defaultTimeout
  ) {
    self.transport = transport
    self.appIdentity = identity
    super.init(timeout: timeout)
  }

  override func performRequest(_ url: NomadNetURL, fields: [String: String]) {
    currentGeneration += 1
    let generation = currentGeneration
    send(url, fields: fields, partial: false, generation: generation) { [weak self] result in
      guard let self, generation == self.currentGeneration else { return }
      switch result {
      case .success(let response): self.handleResponse(response.data, url: url)
      case .failure(let error): self.onError?(error.reason, url)
      }
    }
  }

  /// Requests a `/file/` path over the page link (Browser.py:1577-1640).
  func download(
    _ url: NomadNetURL, fields: [String: String], completion: @escaping (Response) -> Void
  ) {
    send(url, fields: fields, partial: false, generation: nil, completion: completion)
  }

  /// Requests a partial over its node's partial link (Browser.py:1282-1335).
  func loadPartial(
    _ url: NomadNetURL, fields: [String: String], completion: @escaping (Response) -> Void
  ) {
    send(url, fields: fields, partial: true, generation: nil, completion: completion)
  }

  /// Fetches a page image from its node's `/media` handler, as `Browser.__load_image` does
  /// (Browser.py:930-996): it waits for a path, then asks over the node's unidentified link.
  ///
  /// - Returns: The response bytes, or `nil` when the request fails.
  @MainActor
  func fetchMedia(hash: Data, path: String) async -> Data? {
    guard let url = NomadNetURL.parse(hash.hexString + ":/media") else { return nil }
    return await withCheckedContinuation { continuation in
      send(
        url, fields: [:], value: MicronMedia.request(path: path), partial: true, generation: nil
      ) { continuation.resume(returning: try? $0.get().data) }
    }
  }

  /// Closes the page link, so the next page identifies (or not) afresh.
  ///
  /// A page still loading over it is dropped, not reported.
  func closePageLink() {
    currentGeneration += 1
    dropPageLink()
  }

  /// Closes the page link and leaves the current page request alone.
  private func dropPageLink() {
    guard let link = pageLink else { return }
    try? link.teardown()
    closed(link, reason: "Link closed before the page loaded")
  }

  /// Waits for a path when there is none, then sends the request.
  ///
  /// Python stops at the first failure and leaves the reader to reload. This tries once more over
  /// a fresh path and link, which is what a reload gets, when nothing answered on the first link.
  ///
  /// A `generation` that is no longer current abandons the wait. `value` replaces the
  /// field and variable map, for a request that isn't a page.
  private func send(
    _ url: NomadNetURL,
    fields: [String: String],
    value: MsgPack.Value? = nil,
    partial: Bool,
    generation: Int?,
    retry: Bool = true,
    completion: @escaping (Response) -> Void
  ) {
    guard let transport else { return completion(.failure(.init(reason: "Transport unavailable"))) }
    let destHash = url.destinationHash
    let request: () -> Void = { [weak self] in
      self?.request(url, fields: fields, value: value, partial: partial) { result in
        guard retry, case .failure(let error) = result, error.canRetry, let self,
          generation == nil || generation == self.currentGeneration
        else { return completion(result) }
        if !partial { self.dropPageLink() }
        self.transport?.dropPath(for: destHash)
        self.send(
          url, fields: fields, value: value, partial: partial, generation: generation,
          retry: false, completion: completion)
      }
    }
    if isReachable(destHash) { return request() }

    // No cached path yet: ask for one and wait for it to arrive, instead of
    // erroring out immediately. The deadline is Python's `path_timeout` (Browser.py:1539-1540).
    try? transport.requestPath(for: destHash)
    let deadline = Date().addingTimeInterval(
      max(transport.firstHopTimeout(for: destHash) + timeout, transport.mediumPathTimeout()))
    pollForPath(
      destHash, deadline: deadline, askAgain: Date() + pathRequestInterval, generation: generation,
      then: request
    ) {
      completion(.failure(.init(reason: $0)))
    }
  }

  /// Whether a link can open: the node's path is known, and so is its identity.
  ///
  /// A path restored from disk can lack one, and the answer to a path request carries both.
  private func isReachable(_ destHash: Data) -> Bool {
    transport?.hasPath(to: destHash) == true
      && Identity.recall(destinationHash: destHash) != nil
  }

  /// Re-check for a resolved path on the main queue until it arrives (→ `then`)
  /// or the deadline passes (→ `failed`).
  ///
  /// Self-cancels if superseded.
  private func pollForPath(
    _ destHash: Data,
    deadline: Date,
    askAgain: Date,
    generation: Int?,
    then: @escaping () -> Void,
    failed: @escaping (String) -> Void
  ) {
    // Called and run on the main queue only, so neither closure crosses threads.
    nonisolated(unsafe) let then = then
    nonisolated(unsafe) let failed = failed
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pathPollInterval) { [weak self] in
      guard let self, generation == nil || generation == self.currentGeneration else { return }
      guard let transport = self.transport else { return failed("Transport unavailable") }
      if self.isReachable(destHash) {
        then()
      } else if Date() >= deadline {
        failed("No path to destination")
      } else {
        let due = Date() >= askAgain
        if due { try? transport.requestPath(for: destHash) }
        self.pollForPath(
          destHash, deadline: deadline,
          askAgain: due ? Date() + self.pathRequestInterval : askAgain, generation: generation,
          then: then, failed: failed)
      }
    }
  }

  /// Sends the request over the reused link, or over a new one once it establishes.
  ///
  /// Only called once a path is known.
  private func request(
    _ url: NomadNetURL,
    fields: [String: String],
    value: MsgPack.Value?,
    partial: Bool,
    completion: @escaping (Response) -> Void
  ) {
    let pending = Pending(completion)
    let link: Link
    do {
      link = try self.link(to: url.destinationHash, partial: partial)
    } catch {
      return pending.finish(
        .failure(.init(reason: (error as? RequestError)?.reason ?? error.localizedDescription)))
    }

    // A link left open from before may be dead, so silence on it is worth another try. A form may
    // have arrived all the same, and is never sent twice.
    pending.canResend =
      !partial && link.status == .active && fields.isEmpty && url.variables.isEmpty

    // Build the request data as an INLINE msgpack map and submit it via the
    // nativeValue overload—NOT encode()+data:, which re-wraps the already-packed
    // Data as a msgpack .bytes value (double-packing), so a Python NomadNet node
    // reads bytes instead of a dict and drops every field/var. See bugs/008.
    let requestValue =
      value ?? NomadNetBrowser.encodeValue(fields: fields, variables: url.variables) ?? .nil
    let start: (Link) -> Void = { [weak self] l in
      guard let self else { return }
      let id = ObjectIdentifier(l)
      self.running[id, default: []].append(pending)
      pending.onFinish = { [weak self] in self?.running[id]?.removeAll { $0 === pending } }
      // Route a thrown request (for example, the link went stale between
      // establishment and this call) to the completion instead of swallowing it
      // with `try?`—otherwise no callback ever fires and the UI spins forever.
      do {
        try l.request(
          path: url.path,
          nativeValue: requestValue,
          responseCallback: { data, receipt in
            let metadata = receipt.metadata
            DispatchQueue.main.async { pending.finish(.success((data, metadata))) }
          },
          failedCallback: { reason, _ in
            DispatchQueue.main.async {
              pending.finish(.failure(.init(reason: reason, canRetry: pending.canResend)))
            }
          }
          // No timeout: Python's takes the RTT-based default (Browser.py:2012), at least 11.25 s.
        )
      } catch {
        pending.finish(
          .failure(
            .init(reason: "Request failed: \(error.localizedDescription)", canRetry: true)))
      }
    }
    if link.status == .active {
      start(link)
    } else {
      waiting[ObjectIdentifier(link), default: []].append((pending, start))
    }
  }

  /// The link to reuse for `destHash`, or a new one.
  private func link(to destHash: Data, partial: Bool) throws -> Link {
    if partial, let l = partialLinks[destHash], [.pending, .handshake, .active].contains(l.status) {
      return l
    }
    if !partial {
      if let l = pageLink, l.destination.hash == destHash, l.status == .active { return l }
      dropPageLink()
    }
    guard let transport else { throw RequestError(reason: "Transport unavailable") }
    guard let remoteIdentity = Identity.recall(destinationHash: destHash) else {
      throw RequestError(reason: "Destination not yet known — wait for announce")
    }
    let dest: Destination
    do {
      dest = try Destination(
        identity: remoteIdentity,
        direction: .out,
        kind: .single,
        appName: "nomadnetwork",
        aspects: ["node"]
      )
    } catch {
      throw RequestError(reason: "Failed to build destination: \(error.localizedDescription)")
    }

    let link = try Link.initiate(destination: dest, transport: transport)
    if partial { partialLinks[destHash] = link } else { pageLink = link }
    link.onEstablished = { [weak self] l in
      DispatchQueue.main.async {
        guard let self else { return }
        // Identify the page link to the node ONLY when the per-node toggle is
        // set, exactly like Python's Browser (which identifies solely when
        // `should_identify_on_connect(destination_hash)` is true)—never
        // unconditionally, which would leak the user's identity to every node
        // they browse. Partial links never identify. Best-effort: a node that
        // doesn't require identity still serves, and a genuine failure surfaces
        // via the request path.
        if !partial, self.shouldIdentify?(destHash) == true, let identity = self.appIdentity {
          try? l.identify(as: identity)
        }
        for w in self.waiting.removeValue(forKey: ObjectIdentifier(l)) ?? [] { w.start(l) }
      }
    }
    link.onTimeout = { [weak self] l in
      DispatchQueue.main.async {
        self?.closed(l, reason: "Link establishment timed out", canRetry: true)
      }
    }
    // Surface an unexpected link close (before a response concluded) as an
    // error rather than an endless spinner.
    link.onClosed = { [weak self] l in
      let reason = Self.closedReason(l.teardownReason)
      DispatchQueue.main.async { self?.closed(l, reason: reason, canRetry: true) }
    }
    return link
  }

  /// What to tell the reader when a link closes before its page loads.
  ///
  /// A watchdog timeout can close the link before its `onTimeout` message lands.
  static func closedReason(_ reason: Link.TeardownReason?) -> String {
    switch reason {
    case .stampFailure:
      return "This node requires a link stamp that took too long to compute. Try again."
    case .timeout: return "Link establishment timed out"
    case .destinationClosed: return "The node closed the link"
    default: return "Link closed before the page loaded"
    }
  }

  /// Forgets a closed link and fails every request still waiting on it.
  ///
  /// `canRetry` is false when this browser closed the link itself.
  private func closed(_ link: Link, reason: String, canRetry: Bool = false) {
    if pageLink === link { pageLink = nil }
    if partialLinks[link.destination.hash] === link { partialLinks[link.destination.hash] = nil }
    let id = ObjectIdentifier(link)
    let unsent = (waiting.removeValue(forKey: id) ?? []).map(\.pending)
    let sent = running.removeValue(forKey: id) ?? []
    for p in unsent { p.finish(.failure(.init(reason: reason, canRetry: canRetry))) }
    for p in sent {
      p.finish(.failure(.init(reason: reason, canRetry: canRetry && p.canResend)))
    }
  }
}

/// One request's completion, called once: the first of response, failure, timeout or link
/// close wins.
///
/// Main-thread only: link callbacks hop to the main queue before calling it.
private final class Pending: @unchecked Sendable {
  private var completion: ((ReticulumNomadNetBrowser.Response) -> Void)?
  var onFinish: (() -> Void)?
  /// Whether the request went over a link that was already open, and is safe to send twice.
  var canResend = false

  init(_ completion: @escaping (ReticulumNomadNetBrowser.Response) -> Void) {
    self.completion = completion
  }

  func finish(_ result: ReticulumNomadNetBrowser.Response) {
    guard let completion else { return }
    self.completion = nil
    onFinish?()
    onFinish = nil
    completion(result)
  }
}
