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
import SwiftUI

// MARK: - HubRoomsView

/// One RRC hub: the rooms joined on it, then the public rooms its `/list` reply names.
struct HubRoomsView: View {
  let channelHash: String
  let channelName: String
  let destName: String

  @Environment(NomadNetController.self) private var nomadNet
  @State private var showJoinPrompt = false
  @State private var roomInput = ""
  @State private var joinError: String?

  var body: some View {
    // `RRCHub` has no observation support; this counter is what refreshes hub state.
    let _ = nomadNet.rrcRevision
    let hub = nomadNet.hub(channelHash: channelHash, destName: destName)
    let joined = hub?.rooms.sorted() ?? []
    let available = (hub?.availableRooms ?? [:])
      .filter { !joined.contains($0.key) }
      .sorted { $0.key < $1.key }

    let motd = hub?.motd.map(NomadNetUtil.stripMicron)

    List {
      if let motd {
        Section("Message of the Day") {
          Text(motd).textSelection(.enabled)
        }
      }
      if !joined.isEmpty, let hub {
        Section("Joined") {
          ForEach(joined, id: \.self) { room in
            NavigationLink {
              ChannelRoomView(channelHash: channelHash, destName: destName, room: room)
                .environment(nomadNet)
            } label: {
              JoinedRoomRow(room: room, hub: hub)
            }
            .swipeActions(edge: .trailing) {
              Button("Leave", role: .destructive) { nomadNet.leaveRoom(room, on: hub) }
            }
            .contextMenu { LeaveRoomButton { nomadNet.leaveRoom(room, on: hub) } }
          }
        }
      }
      if !available.isEmpty, let hub {
        Section {
          ForEach(available, id: \.key) { name, topic in
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text("#\(name)")
                if let topic {
                  Text(topic)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
              }
              Spacer()
              Button("Join") { join(name, on: hub) }
                .buttonStyle(.bordered)
                .accessibilityLabel("Join #\(name)")
            }
          }
        } header: {
          Text("Available on This Hub")
        }
      }
    }
    .rnsContentListStyle()
    .rnsScreenBackground()
    .refreshable { try? hub?.sendCommand(text: "/list") }
    .overlay {
      if joined.isEmpty && available.isEmpty && motd == nil {
        RNSEmptyState(
          title: "No Rooms",
          systemImage: "number",
          description: hub?.status == .connected
            ? "This hub lists no public rooms. Join one by name."
            : "Connecting to hub…",
          actionTitle: "Join Room…",
          action: { showJoinPrompt = true })
      }
    }
    .rrcHubStatus(hub)
    .toolbar {
      #if os(macOS)
      // iOS refreshes by pulling the list down (`.refreshable` below).
      ToolbarItem(placement: .rnsTrailing) {
        Button("Refresh Room List", systemImage: "arrow.clockwise") {
          try? hub?.sendCommand(text: "/list")
        }
        .disabled(hub?.status != .connected)
      }
      #endif
      ToolbarItem(placement: .rnsTrailing) {
        Button("Join Room", systemImage: "plus") {
          roomInput = ""
          showJoinPrompt = true
        }
      }
    }
    .rnsDetailTitle(channelName, subtitle: hub?.plainStatus)
    .alert("Join Room", isPresented: $showJoinPrompt) {
      TextField("Room name", text: $roomInput)
        .autocorrectionDisabled()
        .rnsNoAutocapitalization()
      Button("Join") { if let hub { join(roomInput, on: hub) } }
      Button("Cancel", role: .cancel) {}
    }
    .alert(
      "Couldn't Join Room",
      isPresented: Binding(get: { joinError != nil }, set: { if !$0 { joinError = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(joinError ?? "")
    }
    .onAppear {
      nomadNet.clearUnread(channelHash: channelHash)
      guard let hub else {
        // A channel row whose hub the RRC store lost: re-add it rather than wait forever.
        if let hash = Data(hexString: channelHash) {
          nomadNet.joinChannel(hubHash: hash, destName: destName)
        }
        return
      }
      if hub.status == .disconnected || hub.status == .failed { hub.connect() }
      // A hub welcomed before auto-list was on has no room list yet.
      if hub.status == .connected && hub.availableRooms.isEmpty {
        try? hub.sendCommand(text: "/list")
      }
    }
  }

  private func join(_ room: String, on hub: RRCHub) {
    let name = room.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { return }
    do {
      try hub.joinRoom(name)
    } catch {
      joinError = error.localizedDescription
    }
  }
}

// MARK: - JoinedRoomRow

struct LeaveRoomButton: View {
  let action: () -> Void

  var body: some View {
    Button(
      "Leave Room", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive,
      action: action)
  }
}

struct JoinedRoomRow: View {
  let room: String
  let hub: RRCHub
  @Environment(NomadNetController.self) private var nomadNet

  var body: some View {
    // `RRCHub` has no observation support; this counter is what refreshes hub state.
    let _ = nomadNet.rrcRevision
    let memberCount = hub.getMembers(room: room).count
    let held = nomadNet.isHeld(room, on: hub)
    let unread = hub.unreadRooms.contains(room)
    let mentioned = hub.mentionRooms.contains(room)
    HStack(spacing: 10) {
      Circle()
        .fill(unread ? Color.rnsAccent : .clear)
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
      Text("#\(room)")
        .fontWeight(unread ? .semibold : .regular)
      Spacer()
      if held {
        Image(systemName: "pin.fill")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if mentioned {
        Image(systemName: "at")
          .font(.caption.weight(.bold))
          .foregroundStyle(Color.rnsAccent)
      }
      if memberCount > 0 {
        Label("\(memberCount)", systemImage: "person.2")
          .font(.caption)
          .foregroundStyle(.secondary)
          .labelStyle(.titleAndIcon)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(
      [
        unread ? "Unread" : nil, mentioned ? "Mentioned" : nil,
        held ? "Stays connected" : nil,
        memberCount > 0 ? "\(memberCount) members" : nil,
      ].compactMap { $0 }.joined(separator: ", "))
  }
}

// MARK: - Connection status

extension View {
  /// A button that opens ``HubConnectionView``.
  ///
  /// On iOS its colored dot is the hub's connection state. On macOS that is the subtitle passed to
  /// `rnsDetailTitle`, because a status label inside the toolbar's button group reads as a control
  /// (HIG ▸ Toolbars).
  func rrcHubStatus(_ hub: RRCHub?) -> some View { modifier(HubStatusModifier(hub: hub)) }
}

private struct HubStatusModifier: ViewModifier {
  let hub: RRCHub?
  @State private var showConnection = false

  func body(content: Content) -> some View {
    content
      .toolbar {
        if let hub {
          ToolbarItem(placement: .rnsTrailing) {
            Button {
              showConnection = true
            } label: {
              #if os(macOS)
              Label("Connection", systemImage: "pin")
              #else
              HubStatusDot(status: hub.status)
              #endif
            }
            .accessibilityLabel("Connection")
            .accessibilityValue(hub.plainStatus)
            .help("Choose rooms to stay connected to")
          }
        }
      }
      .sheet(isPresented: $showConnection) {
        if let hub { HubConnectionView(hub: hub) }
      }
  }
}

extension RRCHub {
  var plainStatus: String { Self.plainStatus(statusText) }

  /// `statusText` without the protocol's message names, which it keeps to match NomadNet
  /// (`RRC.py:456`, `:472`).
  static func plainStatus(_ text: String) -> String {
    switch text {
    case "Identified, sending HELLO": return "Waiting for the hub to answer…"
    case "WELCOME timeout": return "The hub didn't answer"
    default: return text
    }
  }
}

private struct HubStatusDot: View {
  let status: RRCHub.Status

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 9, height: 9)
      .accessibilityHidden(true)
  }

  private var color: Color {
    switch status {
    case .connected: return .rnsSuccess
    case .connecting: return .rnsWarning
    case .disconnected: return .secondary
    case .failed: return .rnsError
    }
  }
}

// MARK: - HubConnectionView

/// A hub's connection status, and the joined rooms to stay connected to.
private struct HubConnectionView: View {
  let hub: RRCHub
  @Environment(NomadNetController.self) private var nomadNet
  @Environment(StackController.self) private var stack
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    // `RRCHub` has no observation support; this counter is what refreshes hub state.
    let _ = nomadNet.rrcRevision
    let rooms = hub.rooms.sorted()
    NavigationStack {
      rnsSettingsContainer {
        Section {
          LabeledContent("Status") {
            HStack(spacing: 6) {
              HubStatusDot(status: hub.status)
              Text(hub.plainStatus)
            }
          }
          if let name = hub.hubName {
            LabeledContent("Server", value: name + (hub.hubVersion.map { " " + $0 } ?? ""))
          }
        }
        Section {
          if rooms.isEmpty {
            Text("Join a room first.").foregroundStyle(.secondary)
          }
          ForEach(rooms, id: \.self) { room in
            Toggle(
              "#\(room)",
              isOn: Binding(
                get: { nomadNet.isHeld(room, on: hub) },
                set: { nomadNet.setHeld($0, room: room, on: hub) }))
          }
        } header: {
          Text("Stay Connected")
        } footer: {
          Text(footer)
        }
      }
      .rnsScreenBackground()
      .navigationTitle("Connection")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 380, minHeight: 320)
    #else
    .presentationDetents([.medium, .large])
    #endif
  }

  private var footer: String {
    let loss = "A hub doesn't store messages, so you miss what's said while you're disconnected. "
    #if os(macOS)
    return loss + "RetiOS keeps trying to reach this hub for the rooms you turn on, for as long as "
      + "it's running."
    #else
    if stack.inBackgroundNode {
      return loss + "The background node stays in the rooms you turn on after you leave RetiOS, "
        + "even while your phone sleeps. That uses more battery."
    }
    return loss + "To stay in the rooms you turn on after you leave RetiOS, "
      + (stack.backgroundNodeEnabled
        ? "RetiOS has to connect through the background node. Settings ▸ Background Node shows "
          + "whether it does."
        : "turn on Settings ▸ Background Node.")
    #endif
  }
}
