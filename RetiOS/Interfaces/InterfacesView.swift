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
import SwiftUI

// MARK: - InterfacesView

struct InterfacesView: View {
  @Environment(StackController.self) private var stack
  @State private var showAddSheet = false
  @State private var showDirectorySheet = false
  @State private var showYggdrasilSheet = false
  @State private var showYggdrasilNodeSheet = false
  @State private var showI2PSheet = false

  @ViewBuilder
  private var sections: some View {
    activeSection
    radioSection
    overlayNetworksSection
    addSection
  }

  var body: some View {
    rnsSettingsContainer { sections }
      .rnsScreenBackground()
      .navigationTitle("Interfaces")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .rnsTrailing) {
          Button {
            showAddSheet = true
          } label: {
            Image(systemName: "plus")
          }
          .accessibilityLabel("Add Interface")
        }
      }
      .sheet(isPresented: $showAddSheet) {
        AddInterfaceSheet(mode: .tcp)
          .environment(stack)
      }
      .sheet(isPresented: $showDirectorySheet) {
        InterfaceDirectorySheet()
          .environment(stack)
      }
      .sheet(isPresented: $showYggdrasilSheet) {
        AddInterfaceSheet(mode: .yggdrasil)
          .environment(stack)
      }
      .sheet(isPresented: $showYggdrasilNodeSheet) {
        YggdrasilNodeSheet(vpn: stack.yggdrasilVPN)
          .environment(stack)
      }
      .sheet(isPresented: $showI2PSheet) {
        I2PConfigSheet()
          .environment(stack)
      }
  }

  // MARK: Active interfaces

  private var activeSection: some View {
    Section {
      if stack.isRunning, let transport = stack.transport {
        // Establish the observation dependency that `Transport` itself
        // can't provide: it isn't observable, so registering or
        // deregistering an interface would otherwise never invalidate
        // this view. `StackController` bumps this counter on both.
        let _ = stack.interfacesRevision
        // Key rows by the interface's unique name, not array offset.
        // Offset-keyed rows mis-associate identity when an interface is
        // added/removed (offsets shift), corrupting remove animations
        // and swipe/context-menu state.
        ForEach(transport.interfaces, id: \.name) { iface in
          let isSaved =
            stack.savedInterfaces.contains(where: { $0.name == iface.name })
            || stack.savedI2PConfig?.name == iface.name
          NavigationLink {
            InterfaceDetailView(name: iface.name)
          } label: {
            InterfaceRow(interface: iface)
          }
          // allowsFullSwipe:false so a full swipe can't silently
          // tear down an interface; the revealed button (and the
          // context menu) require a deliberate tap.
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isSaved {
              Button(role: .destructive) {
                stack.removeInterface(named: iface.name)
              } label: {
                Label("Remove", systemImage: "trash")
              }
            }
          }
          .contextMenu {
            if isSaved {
              Button(role: .destructive) {
                stack.removeInterface(named: iface.name)
              } label: {
                Label("Remove Interface", systemImage: "trash")
              }
            }
          }
        }
      } else {
        HStack {
          ProgressView()
            .controlSize(.small)
          Text("Stack starting…")
            .foregroundStyle(.secondary)
        }
      }
    } header: {
      Text("Active")
    } footer: {
      Text(
        "AutoInterface is always active. Added interfaces are restored automatically on next launch."
      )
    }
  }

  // MARK: Radio hardware

  private var radioSection: some View {
    Section("Radio Hardware") {
      NavigationLink(destination: RNodeView()) {
        Label("RNode (LoRa / BLE)", systemImage: "dot.radiowaves.left.and.right")
      }
      NavigationLink(destination: BLEMeshView()) {
        Label("BLE Mesh", systemImage: "personalhotspot")
      }
    }
  }

  // MARK: Overlay networks (I2P, Yggdrasil)

  private var overlayNetworksSection: some View {
    Section {
      // I2P
      Button {
        showI2PSheet = true
      } label: {
        HStack {
          Label("I2P Network", systemImage: "lock.shield")
          Spacer()
          if stack.i2pRestartRequired {
            Label("Relaunch to apply", systemImage: "arrow.clockwise.circle.fill")
              .foregroundStyle(Color.rnsWarning)
              .font(.caption)
          } else if stack.savedI2PConfig != nil {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(Color.rnsSuccess)
              .font(.caption)
          } else {
            Text("Configure")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        // Without this, only the label/trailing text is hittable and the
        // Spacer gap in the row's middle is a dead zone—tapping the
        // visual center of the row does nothing. Make the whole row tap.
        .contentShape(Rectangle())
      }

      // Yggdrasil—run an embedded node (system VPN packet tunnel).
      Button {
        showYggdrasilNodeSheet = true
      } label: {
        HStack {
          Label("Yggdrasil Node", systemImage: "globe.europe.africa")
          Spacer()
          switch stack.yggdrasilVPN.status {
          case .connected:
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(Color.rnsSuccess)
              .font(.caption)
          case .connecting, .reasserting:
            ProgressView().controlSize(.small)
          default:
            Text(stack.savedYggdrasilConfig?.enabled == true ? "Enabled" : "Configure")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .contentShape(Rectangle())
      }

      // Yggdrasil—dial a specific peer over its IPv6 address.
      Button {
        showYggdrasilSheet = true
      } label: {
        HStack {
          Label("Add Yggdrasil Peer…", systemImage: "point.3.connected.trianglepath.dotted")
          Spacer()
        }
        .contentShape(Rectangle())
      }
    } header: {
      Text("Overlay Networks")
    } footer: {
      Text(
        "I2P routes Reticulum over the anonymous I2P network. Run a Yggdrasil Node to give this device its own Yggdrasil IPv6 (a cryptographic mesh overlay); Reticulum then rides over it, interoperable with Python RNS-over-Yggdrasil. Or add a single Yggdrasil peer by its IPv6 address."
      )
    }
    // These rows present sheets; render them like the adjacent navigation
    // rows (primary text) rather than full-blue Button labels.
    .buttonStyle(.plain)
  }

  // MARK: Add / reference

  private var addSection: some View {
    Section {
      Button {
        showDirectorySheet = true
      } label: {
        HStack {
          Label("Quick Add from Public Directory…", systemImage: "list.bullet.rectangle.portrait")
          Spacer()
        }
        .contentShape(Rectangle())
      }

      Button {
        showAddSheet = true
      } label: {
        HStack {
          Label("Add TCP / IPv6 Gateway…", systemImage: "network.badge.shield.half.filled")
          Spacer()
        }
        .contentShape(Rectangle())
      }

    } header: {
      Text("Add Interface")
    } footer: {
      Text(
        "The public directory lists community-run gateways at directory.rns.recipes — pick one to connect with one tap. IPv4 and IPv6 addresses are both supported."
      )
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Interface row

private struct InterfaceRow: View {
  let interface: any Interface

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: iconName)
        .frame(width: 28)
        .foregroundStyle(Color.rnsAccent)

      VStack(alignment: .leading, spacing: 2) {
        Text(interface.name)
          .font(.body)

        Text(interfaceTypeName)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer()

      // `Interface.isOnline` is the `status` `rnstatus` prints as Up or Down. `Transport` isn't
      // observable, so the dot re-reads it on a timer rather than when it changes.
      TimelineView(.periodic(from: .now, by: 2)) { _ in
        Circle()
          .fill(interface.isOnline ? Color.rnsSuccess : Color.rnsTextMuted)
          .frame(width: 8, height: 8)
          .accessibilityLabel(interface.isOnline ? "Up" : "Down")
      }
    }
    .padding(.vertical, 2)
  }

  private var iconName: String {
    let name = interface.name.lowercased()
    if name.contains("auto") { return "wifi" }
    if name.contains("ygg") || name.contains("yggdrasil") { return "globe.europe.africa" }
    if name.contains("i2p") { return "lock.shield" }
    if name.contains("tcp") { return "network" }
    if name.contains("udp") { return "bolt.horizontal" }
    if name.contains("rnode") || name.contains("ble") || name.contains("serial") {
      return "antenna.radiowaves.left.and.right"
    }
    if name.contains("local") { return "bolt.ring.closed" }
    return "circle.hexagongrid"
  }

  private var interfaceTypeName: String {
    switch interface {
    case is TCPClientInterface: return "TCP gateway"
    case is BackboneInterface: return "Backbone gateway"
    case is AutoInterface: return "Local network"
    case is LocalInterface: return "Shared instance"
    case is I2PInterface: return "I2P"
    case is RNodeInterface: return "LoRa radio"
    case is BLEMeshInterface: return "Bluetooth mesh"
    default: return "Interface"
    }
  }
}

// MARK: - Interface detail

/// The interface's `rnstatus -A` block, refreshed every two seconds.
private struct InterfaceDetailView: View {
  @Environment(StackController.self) private var stack
  let name: String

  var body: some View {
    TimelineView(.periodic(from: .now, by: 2)) { _ in
      ScrollView([.vertical, .horizontal]) {
        Text(
          stack.transport?.rnstatusBlock(named: name) ?? "This interface is no longer registered."
        )
        .font(.footnote.monospaced())
        .textSelection(.enabled)
        .padding()
      }
      .defaultScrollAnchor(.topLeading)
    }
    .rnsScreenBackground()
    .navigationTitle(name)
    .rnsInlineNavigationTitle()
  }
}

// MARK: - Add interface sheet (TCP / Yggdrasil)

struct AddInterfaceSheet: View {
  enum Mode {
    case tcp, yggdrasil

    var defaultName: String {
      switch self {
      case .tcp: return "TCP Gateway"
      case .yggdrasil: return "Yggdrasil Peer"
      }
    }

    var hostPlaceholder: String {
      switch self {
      case .tcp: return "hostname or IP (IPv4 or IPv6)"
      case .yggdrasil: return "200:xxxx:xxxx:xxxx::1"
      }
    }

    var title: String {
      switch self {
      case .tcp: return "Add TCP Gateway"
      case .yggdrasil: return "Add Yggdrasil Peer"
      }
    }

    var sectionHeader: String {
      switch self {
      case .tcp: return "TCP Gateway"
      case .yggdrasil: return "Yggdrasil Peer"
      }
    }

    var footerText: String {
      switch self {
      case .tcp:
        return
          "Connects RetiOS to a remote Reticulum node over TCP. Both IPv4 addresses and IPv6 addresses (with or without brackets) are accepted."
      case .yggdrasil:
        return
          "Enter the Yggdrasil IPv6 address of a peer node (starts with 200:). Reticulum routes normally over the Yggdrasil IPv6 mesh."
      }
    }

    var savedKind: StackController.SavedInterfaceKind {
      switch self {
      case .tcp: return .tcp
      case .yggdrasil: return .yggdrasil
      }
    }
  }

  let mode: Mode

  @Environment(StackController.self) private var stack
  @Environment(\.dismiss) private var dismiss

  @State private var host = ""
  @State private var port: String
  @State private var name: String
  @State private var networkName = ""
  @State private var passphrase = ""
  @State private var gravity: Int?
  @State private var destinationCost: Double?
  @State private var prCost: Double?
  @State private var errorMessage: String?
  @FocusState private var portFocused: Bool

  init(mode: Mode) {
    self.mode = mode
    _name = State(initialValue: mode.defaultName)
    _port = State(initialValue: "4242")
  }

  private var canAdd: Bool {
    !host.trimmingCharacters(in: .whitespaces).isEmpty && stack.isRunning
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Name", text: $name)
          TextField("Host", text: $host, prompt: Text(mode.hostPlaceholder))
            .autocorrectionDisabled()
            .rnsNoAutocapitalization()
            #if os(iOS)
          .keyboardType(.URL)
            #endif
          TextField("Port", text: $port)
            #if os(iOS)
          .keyboardType(.numberPad)
            #endif
            .focused($portFocused)
        } header: {
          Text(mode.sectionHeader)
        } footer: {
          if !stack.isRunning {
            Text("Waiting for Reticulum stack to start…")
              .foregroundStyle(Color.rnsWarning)
          } else {
            Text(mode.footerText)
          }
        }

        // IFAC—the segment credentials. Optional, and left blank for the public
        // network. An interface on an IFAC-protected segment *without* them comes up,
        // reports Up and passes nothing, so the fields exist rather than the setting
        // being unreachable from the app.
        Section {
          TextField(
            "Network name", text: $networkName,
            prompt: Text("optional, e.g. internal_1")
          )
          .autocorrectionDisabled()
          .rnsNoAutocapitalization()
          SecureField("Passphrase", text: $passphrase, prompt: Text("optional"))
        } header: {
          Text("Interface Access Code")
        } footer: {
          Text(
            "Set both to join an IFAC-protected segment. They must match the "
              + "`network_name` and `passphrase` on the peer exactly. Leave blank for "
              + "the public network.")
        }

        // The block's `gravity`, `destination_cost` and `pr_cost` (`Reticulum.py:1071-1087`).
        Section {
          LabeledContent("Gravity") {
            TextField("Gravity", value: $gravity, format: .number, prompt: Text("default"))
              .labelsHidden()
              .multilineTextAlignment(.trailing)
              #if os(iOS)
            .keyboardType(.numberPad)
              #endif
          }
          LabeledContent("Announce cost") {
            TextField(
              "Announce cost", value: $destinationCost, format: .number, prompt: Text("default")
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
          }
          LabeledContent("Path request cost") {
            TextField(
              "Path request cost", value: $prCost, format: .number, prompt: Text("default")
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
          }
        } header: {
          Text("Gravity and Stamps")
        } footer: {
          Text(
            "Costs this interface requires of announces and path requests it receives, capped "
              + "at 100. Leave blank for the defaults set in Stamps & Gravity.")
        }

        if let err = errorMessage {
          Section {
            Label(err, systemImage: "exclamationmark.triangle")
              .foregroundStyle(Color.rnsError)
          }
        }
      }
      // macOS's automatic style is `.columns`, and a sheet doesn't inherit one set higher up.
      .formStyle(.grouped)
      .rnsScreenBackground()
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle(mode.title)
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Add") { addInterface() }
            .disabled(!canAdd)
        }
        // iOS-only keyboard-accessory "Done"; see IdentityView note.
        #if os(iOS)
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") { portFocused = false }
        }
        #endif
      }
    }
  }

  private func addInterface() {
    let trimName =
      name.trimmingCharacters(in: .whitespaces).isEmpty
      ? mode.defaultName
      : name.trimmingCharacters(in: .whitespaces)
    guard let portNum = UInt16(port), portNum > 0 else {
      errorMessage = "Port must be a number between 1 and 65535."
      return
    }
    let trimNetwork = networkName.trimmingCharacters(in: .whitespaces)
    let trimPassphrase = passphrase.trimmingCharacters(in: .whitespaces)
    do {
      try stack.addAndSaveInterface(
        name: trimName, host: host, port: portNum, kind: mode.savedKind,
        networkName: trimNetwork.isEmpty ? nil : trimNetwork,
        passphrase: trimPassphrase.isEmpty ? nil : trimPassphrase,
        gravity: gravity, destinationCost: destinationCost, prCost: prCost)
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

// MARK: - I2P configuration sheet

struct I2PConfigSheet: View {
  @Environment(StackController.self) private var stack
  @Environment(\.dismiss) private var dismiss

  @State private var name: String = ""
  @State private var peersText: String = ""
  @State private var connectable: Bool = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      Form {
        if stack.i2pRestartRequired {
          Section {
            Label(
              "Saved. Quit and reopen RetiOS to apply these settings.",
              systemImage: "arrow.clockwise.circle.fill"
            )
            .foregroundStyle(Color.rnsWarning)
          }
        }

        configSection
        peersSection

        if let err = errorMessage {
          Section {
            Label(err, systemImage: "exclamationmark.triangle")
              .foregroundStyle(Color.rnsError)
          }
        }
      }
      // macOS's automatic style is `.columns`, and a sheet doesn't inherit one set higher up.
      .formStyle(.grouped)
      .rnsScreenBackground()
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("I2P Network")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { saveConfig() }
        }
      }
      .onAppear { loadExistingConfig() }
    }
  }

  // MARK: Sections

  private var configSection: some View {
    Section {
      TextField("Name", text: $name)
    } header: {
      Text("Interface")
    } footer: {
      Text(
        "The embedded i2pd daemon starts automatically with Reticulum and provides an anonymous I2P tunnel. Add peer b32 addresses below to dial out — outbound connections are fully supported. Inbound accept is not yet implemented.\n\nChanges take effect the next time RetiOS starts: i2pd's router is set up once per launch and cannot be reconfigured while it runs."
      )
    }
  }

  private var peersSection: some View {
    Section {
      TextEditor(text: $peersText)
        .font(.caption.monospaced())
        .frame(minHeight: 120)
        .autocorrectionDisabled()
        .rnsNoAutocapitalization()
    } header: {
      Text("Peers (b32 addresses)")
    } footer: {
      Text("One b32 address per line, e.g. abc123xyz…qrs.b32.i2p")
    }
  }

  // MARK: Actions

  private func loadExistingConfig() {
    guard let config = stack.savedI2PConfig else {
      name = "I2P"
      return
    }
    name = config.name
    peersText = config.peers.joined(separator: "\n")
    connectable = config.connectable
  }

  private func saveConfig() {
    let trimName =
      name.trimmingCharacters(in: .whitespaces).isEmpty
      ? "I2P" : name.trimmingCharacters(in: .whitespaces)
    let peers =
      peersText
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }

    // Validate the peer addresses. This wires up the error Section that was
    // previously dead code—malformed lines used to save silently. The
    // message states the rule the check actually enforces (a `.i2p` suffix,
    // which covers `.b32.i2p`); base64 destinations are dialed via a separate
    // path and aren't entered here.
    if let bad = peers.first(where: { !$0.lowercased().hasSuffix(".i2p") }) {
      errorMessage =
        "“\(bad)” is not a valid I2P address — addresses must end in .i2p (such as a .b32.i2p address)"
      return
    }
    errorMessage = nil

    let config = StackController.SavedI2PConfig(
      name: trimName, peers: peers, connectable: connectable)
    stack.saveI2PConfig(config)
    dismiss()
  }
}

// MARK: - Yggdrasil node sheet

/// Configure and control the embedded Yggdrasil node (a system-VPN packet
/// tunnel).
///
/// Enabling it gives the device a real Yggdrasil IPv6 address; Reticulum
/// then rides over it, interoperable with Python RNS-over-Yggdrasil nodes.
struct YggdrasilNodeSheet: View {
  @Environment(StackController.self) private var stack
  @Environment(\.dismiss) private var dismiss
  let vpn: YggdrasilVPNManager

  @State private var enabled = false
  @State private var nodeName = ""
  @State private var peersText = ""
  @State private var multicastEnabled = false
  @State private var errorMessage: String?
  @State private var isBusy = false

  var body: some View {
    NavigationStack {
      Form {
        if vpn.isConfigured || stack.savedYggdrasilConfig != nil {
          statusSection
        }
        enableSection
        peersSection
        advancedSection

        if hasNoReachability {
          Section {
            Label(
              "This node has no peers and LAN discovery is off, so it can't reach the mesh. Add at least one peer URI above.",
              systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(Color.rnsWarning)
          }
        }

        if let err = errorMessage ?? vpn.lastError {
          Section {
            Label(err, systemImage: "exclamationmark.triangle")
              .foregroundStyle(Color.rnsError)
          }
        }
      }
      // macOS's automatic style is `.columns`, and a sheet doesn't inherit one set higher up.
      .formStyle(.grouped)
      .rnsScreenBackground()
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("Yggdrasil Node")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { save() }.disabled(isBusy)
        }
      }
      .onAppear { load() }
      .task {
        await vpn.refreshManager()
        await vpn.pollWhileVisible()
      }
    }
  }

  // MARK: Sections

  private var statusSection: some View {
    Section {
      LabeledContent("Status") {
        HStack(spacing: 6) {
          Circle().fill(statusColor).frame(width: 8, height: 8)
          Text(vpn.status.rawValue.capitalized)
        }
      }
      if let addr = vpn.nodeAddress {
        LabeledContent("IPv6 address") {
          Text(addr).font(.caption.monospaced()).textSelection(.enabled)
        }
      }
      if let subnet = vpn.nodeSubnet {
        LabeledContent("Subnet") {
          Text(subnet).font(.caption.monospaced()).textSelection(.enabled)
        }
      }
      if !vpn.peers.isEmpty {
        LabeledContent("Peers") {
          Text("\(vpn.peers.filter { $0.up }.count) up / \(vpn.peers.count)")
        }
      }
      if let probe = vpn.instanceProbe {
        LabeledContent("Shared instance") {
          Text(probe).font(.caption.monospaced()).textSelection(.enabled)
        }
      }
      if vpn.status == .connected {
        Button("Retry peers now") { vpn.retryPeers() }
          .font(.caption)
      }
    } header: {
      Text("Status")
    }
  }

  private var enableSection: some View {
    Section {
      Toggle("Run Yggdrasil node", isOn: $enabled)
      TextField("Node name (optional)", text: $nodeName)
        .autocorrectionDisabled()
    } header: {
      Text("Node")
    } footer: {
      Text(
        "Runs the Yggdrasil engine in a network extension and adds a system VPN carrying only the Yggdrasil range (0200::/7) — your normal traffic is untouched."
      )
    }
  }

  private var peersSection: some View {
    Section {
      TextEditor(text: $peersText)
        .font(.caption.monospaced())
        .frame(minHeight: 100)
        .autocorrectionDisabled()
        .rnsNoAutocapitalization()
    } header: {
      Text("Peers")
    } footer: {
      Text(
        "One peer URI per line, e.g. tls://host:port or quic://host:port. Find public peers at publicpeers.neilalexander.dev."
      )
    }
  }

  private var advancedSection: some View {
    Section {
      Toggle("LAN peer discovery (multicast)", isOn: $multicastEnabled)
      if stack.savedYggdrasilConfig != nil {
        Button(role: .destructive) {
          removeNode()
        } label: {
          Text("Remove Yggdrasil node")
        }
      }
    } header: {
      Text("Advanced")
    } footer: {
      Text(
        "Multicast discovers other Yggdrasil nodes on the local network."
      )
    }
  }

  // MARK: Derived

  private var statusColor: Color {
    switch vpn.status {
    case .connected: return .rnsSuccess
    case .connecting, .reasserting: return .rnsWarning
    default: return .rnsTextMuted
    }
  }

  /// Enabling a node with no peers and no LAN discovery yields a valid address
  /// that can reach no one—warn before that surprises the user.
  private var hasNoReachability: Bool {
    enabled
      && !multicastEnabled
      && peersText.components(separatedBy: .newlines)
        .allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
  }

  // MARK: Actions

  private func load() {
    if let saved = stack.savedYggdrasilConfig {
      enabled = saved.enabled
      nodeName = saved.nodeName
      peersText = saved.peers.joined(separator: "\n")
      multicastEnabled = saved.multicastEnabled
    }
  }

  private func save() {
    let peers =
      peersText
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }

    if let bad = peers.first(where: { !$0.contains("://") }) {
      errorMessage = "“\(bad)” is not a valid peer URI — use a scheme like tls://host:port."
      return
    }
    errorMessage = nil

    let config = StackController.SavedYggdrasilConfig(
      enabled: enabled,
      peers: peers,
      nodeName: nodeName.trimmingCharacters(in: .whitespaces),
      multicastEnabled: multicastEnabled
    )
    isBusy = true
    Task {
      await stack.saveYggdrasilConfig(config)
      isBusy = false
      if vpn.lastError == nil { dismiss() }
    }
  }

  private func removeNode() {
    isBusy = true
    Task {
      await stack.removeYggdrasilConfig()
      isBusy = false
      enabled = false
      peersText = ""
      nodeName = ""
      multicastEnabled = false
    }
  }
}
