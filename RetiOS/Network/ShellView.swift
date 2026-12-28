//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

// iPhone and iPad only: the Mac app has no Remote Shell.
#if os(iOS)
import ReticulumSwift
import SwiftTerm
import SwiftUI

/// Settings ▸ Remote Shell: an rnsh client with a full-screen terminal.
struct ShellView: View {
  @Environment(StackController.self) private var stack
  @AppStorage("rnshDestination") private var destination = ""
  @State private var shell = ShellConnection()
  @State private var showTerminal = false

  var body: some View {
    rnsSettingsContainer {
      connectSection
    }
    .rnsScreenBackground()
    .navigationTitle("Remote Shell")
    .rnsInlineNavigationTitle()
    .fullScreenCover(isPresented: $showTerminal) {
      ShellTerminalScreen(shell: shell, title: "<\(destination.prefix(8))>")
    }
  }

  private var identityHex: String? { stack.identity?.hash.hexString }
  private var hexCount: Int { destination.filter(\.isHexDigit).count }

  private var canConnect: Bool {
    hexCount == 32 && stack.isRunning && identityHex != nil && !shell.isActive
  }

  private var connectSection: some View {
    Section {
      RNSHashField(
        "Destination",
        prompt: "32 hex characters",
        compactPrompt: "rnsh destination (32 hex chars)",
        text: $destination
      )
      .onChange(of: destination) { _, new in
        let filtered = String(new.filter(\.isHexDigit).prefix(32))
        if filtered != new { destination = filtered }
      }
      .onSubmit { if canConnect { connect() } }

      if let identityHex { identityRow(identityHex) }

      if shell.isActive {
        Button(role: .destructive) {
          shell.disconnect()
        } label: {
          Text("Disconnect").frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(.rnsError)
        .keyboardShortcut(.cancelAction)
      } else {
        Button {
          connect()
        } label: {
          Text("Connect").frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(.rnsAccentFill)
        .keyboardShortcut(.defaultAction)
        .disabled(!canConnect)
      }

      if case .connecting(let stage) = shell.phase {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(stage).foregroundStyle(.secondary)
        }
      } else if case .ended(let reason?) = shell.phase {
        Text(reason).foregroundStyle(.secondary)
      }
    } footer: {
      Text(footer)
    }
  }

  private var footer: String {
    let id = identityHex ?? "<your identity>"
    return "Connects to a server running rnsh -l, which must allow your identity: rnsh -l -a \(id)"
  }

  /// The identity the server's `-a` list needs, next to the destination it's for.
  private func identityRow(_ hex: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Your Identity").font(.subheadline).foregroundStyle(.secondary)
      HStack {
        Text(hex)
          .font(.callout.monospaced())
          .textSelection(.enabled)
          .lineLimit(1)
          .minimumScaleFactor(0.5)
        Spacer(minLength: 8)
        Button("Copy", systemImage: "doc.on.doc") { rnsCopyToPasteboard(hex) }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .frame(minWidth: 44, minHeight: 44)
          .accessibilityLabel("Copy identity hash")
      }
    }
    .contextMenu {
      Button("Copy Identity Hash", systemImage: "doc.on.doc") { rnsCopyToPasteboard(hex) }
      Button("Copy Server Command", systemImage: "terminal") {
        rnsCopyToPasteboard("rnsh -l -a \(hex)")
      }
    }
  }

  private func connect() {
    guard let hash = Data(hexString: destination), let transport = stack.transport,
      let identity = stack.identity
    else { return }
    Task {
      let timeout = await PathLookup.timeout(for: stack.reticulum)
      shell.connect(
        transport: transport, identity: identity, destination: hash, timeout: timeout)
      showTerminal = true
    }
  }
}

// MARK: - Connection

/// One rnsh session's state, fed from `RNSHClientSession` on the main thread.
@MainActor
@Observable
final class ShellConnection {
  enum Phase: Equatable {
    case idle
    case connecting(String)
    case connected
    case ended(String?)
  }

  private(set) var phase: Phase = .idle

  /// Where terminal bytes go; output that arrives before it's set waits.
  @ObservationIgnored var terminalSink: ((Data) -> Void)? {
    didSet {
      guard let terminalSink, !pending.isEmpty else { return }
      terminalSink(pending)
      pending = Data()
    }
  }
  @ObservationIgnored private var pending = Data()
  @ObservationIgnored private var session: RNSHClientSession?
  @ObservationIgnored private var size = (rows: 24, cols: 80)
  /// Events from an earlier connection are ignored.
  @ObservationIgnored private var generation = 0

  var isActive: Bool {
    switch phase {
    case .connecting, .connected: return true
    case .idle, .ended: return false
    }
  }

  func connect(
    transport: Transport, identity: Identity, destination: Data, timeout: TimeInterval
  ) {
    session?.disconnect()
    session = nil
    generation += 1
    let current = generation
    phase = .connecting("Requesting a path…")
    pending = Data()
    // The server's default shell.
    let command = RNSHClientSession.Command(
      cmdline: nil, term: "xterm-256color", rows: size.rows, cols: size.cols)
    let deliver: @Sendable (@escaping @MainActor @Sendable (ShellConnection) -> Void) -> Void = {
      [weak self] work in
      // `main.async`, not a Task: events must reach the view in the order they arrived.
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == current else { return }
          work(self)
        }
      }
    }
    Task.detached {
      let result = RNSHClient.connect(
        transport: transport, identity: identity, destinationHash: destination,
        command: command, timeout: timeout,
        onStage: { stage in deliver { $0.stage(stage) } },
        onEvent: { event in deliver { $0.handle(event) } })
      deliver { $0.finishConnecting(result) }
    }
  }

  func disconnect() {
    session?.disconnect()
    session = nil
    if isActive { end("Disconnected.") }
  }

  func send(_ data: Data) { session?.send(data) }

  func resize(rows: Int, cols: Int) {
    size = (rows, cols)
    session?.resize(rows: rows, cols: cols)
  }

  func handle(_ event: RNSHClientSession.Event) {
    switch event {
    case .connected:
      if case .ended = phase { return }
      phase = .connected
    case .output(let data):
      show(data)
    case .exited:
      // Python's server reports 0 for every normal exit (`process.py:641-643`), so no code.
      end("The session ended.")
    case .error(let message, _):
      end(message.isEmpty ? "The server reported an error." : message)
    case .closed:
      end("The link closed.")
    }
  }

  private func stage(_ stage: RNSHClient.Stage) {
    guard case .connecting = phase else { return }
    switch stage {
    case .requestingPath: phase = .connecting("Requesting a path…")
    case .establishingLink: phase = .connecting("Opening a link…")
    case .identifying: phase = .connecting("Identifying…")
    }
  }

  private func finishConnecting(_ result: Result<RNSHClientSession, RNSHClient.ConnectError>) {
    switch result {
    case .success(let opened):
      guard isActive else { return opened.disconnect() }
      session = opened
      // The terminal may have measured itself while the link was opening.
      if size.rows != 24 || size.cols != 80 { opened.resize(rows: size.rows, cols: size.cols) }
    case .failure(.pathNotFound): end("No path to that destination. It may be offline.")
    case .failure(.identityUnknown): end("Its identity isn't known yet. Try after it announces.")
    case .failure(.linkTimedOut): end("The link didn't open.")
    case .failure(.failed(let message)): end("Couldn't connect: \(message)")
    }
  }

  /// Ends the session once, keeping the first reason; Python's initiator hangs up on any error.
  private func end(_ reason: String) {
    if case .ended = phase { return }
    phase = .ended(reason)
    session?.disconnect()
    session = nil
    show(Data("\r\n[\(reason)]\r\n".utf8))
  }

  private func show(_ data: Data) {
    if let terminalSink { terminalSink(data) } else { pending.append(data) }
  }
}

// MARK: - Terminal

/// The full-screen terminal, with a bar above it that keeps Disconnect out of the typing area.
private struct ShellTerminalScreen: View {
  let shell: ShellConnection
  let title: String
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ShellTerminal(shell: shell)
      .background(Color.black)
      .safeAreaInset(edge: .top, spacing: 0) { bar }
      .onDisappear { shell.disconnect() }
  }

  private var bar: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline.monospaced())
        Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 8)
      Button(role: shell.isActive ? .destructive : nil) {
        shell.disconnect()
        dismiss()
      } label: {
        Text(shell.isActive ? "Disconnect" : "Close")
          .font(.subheadline)
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(lineWidth: 1) }
          .frame(minHeight: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(shell.isActive ? Color.rnsError : .secondary)
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
  }

  private var status: String {
    switch shell.phase {
    case .idle: return ""
    case .connecting(let stage): return stage
    case .connected: return "Connected"
    case .ended(let reason): return reason ?? "Ended"
    }
  }
}

private struct ShellTerminal: UIViewRepresentable {
  let shell: ShellConnection

  func makeCoordinator() -> Coordinator { Coordinator(shell: shell) }

  func makeUIView(context: Context) -> TerminalView {
    let view = TerminalView(frame: .zero)
    view.terminalDelegate = context.coordinator
    shell.terminalSink = { [weak view] data in view?.feed(byteArray: ArraySlice(data)) }
    DispatchQueue.main.async { _ = view.becomeFirstResponder() }
    return view
  }

  func updateUIView(_ uiView: TerminalView, context: Context) {}

  static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
    coordinator.shell.terminalSink = nil
  }

  @MainActor
  final class Coordinator: NSObject, TerminalViewDelegate {
    let shell: ShellConnection
    init(shell: ShellConnection) { self.shell = shell }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { shell.send(Data(data)) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
      shell.resize(rows: newRows, cols: newCols)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }
}
#endif
