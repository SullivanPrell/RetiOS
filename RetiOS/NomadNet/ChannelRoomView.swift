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
import SwiftData
import SwiftUI

// MARK: - ChannelRoomView

/// One room on an RRC hub.
///
/// The title is a menu for jumping to the hub's other joined rooms, and the members button opens
/// the room's member list.
struct ChannelRoomView: View {
  let channelHash: String
  let destName: String
  /// Shows another room, or none, in place of this one; without it the view does so itself.
  private let onChangeRoom: ((String?) -> Void)?

  @Environment(NomadNetController.self) private var nomadNet
  @Environment(\.dismiss) private var dismiss
  @State private var room: String
  @State private var composeDraft = ""
  @State private var sendError: String?
  @State private var showMembers = false
  @State private var window = MessageWindow()

  init(
    channelHash: String, destName: String = RRC.defaultDestName, room: String,
    onChangeRoom: ((String?) -> Void)? = nil
  ) {
    self.channelHash = channelHash
    self.destName = destName
    self.onChangeRoom = onChangeRoom
    _room = State(initialValue: room)
  }

  var body: some View {
    // `RRCHub` has no observation support; this counter is what refreshes hub state.
    let _ = nomadNet.rrcRevision
    let hub = nomadNet.hub(channelHash: channelHash, destName: destName)
    let members = hub?.getMembers(room: room) ?? []
    let connecting = hub?.status == .connecting

    // `.id(room)` rebuilds the list's `@Query` when the title menu switches rooms.
    RoomMessageList(channelHash: channelHash, room: room, window: $window, connecting: connecting)
      .id(room)
      // A safe-area inset, not a trailing VStack element, so keyboard avoidance moves only the
      // inset (see MessageThreadView).
      .rnsBottomBar {
        composeBar(hub: hub)
          .frame(maxWidth: RNSLayout.threadWidth)
          .frame(maxWidth: .infinity)
          .rnsLegacyBarChrome()
          .rnsBarMaterial(.screenBottom)
      }
      .rnsCanvasBackground()
      // The Mac lists the rooms beside this one.
      #if os(iOS)
    .toolbarTitleMenu {
      ForEach(hub?.rooms.sorted() ?? [], id: \.self) { r in
        Button {
          room = r
        } label: {
          if r == room {
            Label("#\(r)", systemImage: "checkmark")
          } else if hub?.unreadRooms.contains(r) == true {
            Label("#\(r)", systemImage: "circle.fill")
          } else {
            Text("#\(r)")
          }
        }
      }
    }
      #endif
      .rrcHubStatus(hub)
      .toolbar {
        ToolbarItem(placement: .rnsTrailing) {
          Button {
            showMembers.toggle()
          } label: {
            Label("\(members.count)", systemImage: "person.2")
              .labelStyle(.titleAndIcon)
          }
          .accessibilityLabel("Members, \(members.count)")
        }
      }
      .rnsDetailTitle("#\(room)", subtitle: hub?.plainStatus)
      .inspector(isPresented: $showMembers) {
        RoomMembersList(hub: hub, room: room, members: members)
          .presentationDetents([.medium, .large])
      }
      .alert(
        "Send Error",
        isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(sendError ?? "")
      }
      .onAppear { activate(hub) }
      .onChange(of: room) { old, _ in
        nomadNet.discardRoomEvents(channelHash: channelHash, room: old)
        window = MessageWindow()
        activate(hub)
      }
      .onDisappear {
        if let hub { nomadNet.rrcManager?.setActive(hub: hub, room: nil) }
        nomadNet.discardRoomEvents(channelHash: channelHash, room: room)
      }
  }

  // MARK: - Compose bar

  private func composeBar(hub: RRCHub?) -> some View {
    let empty = composeDraft.trimmingCharacters(in: .whitespaces).isEmpty
    return HStack(spacing: 8) {
      TextField("Message #\(room)", text: $composeDraft, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...4)

      Button {
        send(on: hub)
      } label: {
        Image(systemName: "arrow.up.circle.fill")
          .font(.system(size: 28))
          .foregroundStyle(empty ? Color.secondary : Color.rnsAccent)
      }
      // Ensure the 44x44pt minimum hit region around the 28pt glyph.
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
      .buttonStyle(.plain)
      .disabled(empty)
      .keyboardShortcut(.return, modifiers: .command)
      .accessibilityLabel("Send message")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  // MARK: - Actions

  /// Marks the room read and active, so messages arriving while it is open stay read.
  private func activate(_ hub: RRCHub?) {
    nomadNet.clearUnread(channelHash: channelHash)
    guard let hub else { return }
    if hub.status == .disconnected || hub.status == .failed { hub.connect() }
    nomadNet.rrcManager?.setActive(hub: hub, room: room)
  }

  private func send(on hub: RRCHub?) {
    let text = composeDraft.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, let hub else { return }
    do {
      let next = try nomadNet.send(text, in: room, on: hub)
      composeDraft = ""
      guard next != room else { return }
      if let onChangeRoom {
        onChangeRoom(next)
      } else if let next {
        room = next
      } else {
        dismiss()
      }
    } catch {
      sendError = error.localizedDescription
    }
  }
}

// MARK: - RoomMessageList

struct RoomMessageList: View {
  let channelHash: String
  let connecting: Bool
  @Environment(NomadNetController.self) private var nomadNet
  @Binding var window: MessageWindow
  @Query private var chat: [ChannelMessageEntity]
  @Query private var events: [ChannelMessageEntity]

  init(channelHash: String, room: String, window: Binding<MessageWindow>, connecting: Bool) {
    self.channelHash = channelHash
    self.connecting = connecting
    _window = window
    let r: String? = room
    _chat = Query(
      Self.descriptor(channelHash: channelHash, room: room, window: window.wrappedValue))
    _events = Query(
      filter: #Predicate<ChannelMessageEntity> {
        $0.channelHash == channelHash && $0.room == r && $0.senderHash == ""
      },
      sort: \ChannelMessageEntity.timestamp)
  }

  /// The room's messages in `window`, without its hub events.
  static func descriptor(
    channelHash: String, room: String, window: MessageWindow
  ) -> FetchDescriptor<ChannelMessageEntity> {
    let r: String? = room
    let start = window.start ?? .distantPast
    var descriptor = FetchDescriptor<ChannelMessageEntity>(
      predicate: #Predicate {
        $0.channelHash == channelHash && $0.room == r && $0.senderHash != ""
          && $0.timestamp >= start
      },
      sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
    if window.start == nil { descriptor.fetchLimit = window.limit }
    return descriptor
  }

  var body: some View {
    VStack(spacing: 0) {
      // Room events (joins, parts, notices) sit in their own strip above the chat.
      if !events.isEmpty {
        RoomEventFeed(events: events)
        Divider()
      }
      chatList
    }
    .onChange(of: chat) { _, _ in
      // Messages arriving while the room is open must not leave the hub's badge lit.
      nomadNet.clearUnread(channelHash: channelHash)
    }
    .onChange(of: window.start == nil, initial: true) { _, unsettled in
      if unsettled { window.settle(count: chat.count, oldest: chat.last?.timestamp) }
    }
  }

  private var chatList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 6) {
        if window.start ?? .distantPast > .distantPast, let oldest = chat.last {
          EarlierMessagesButton(
            window: $window, count: chat.count, oldest: oldest.persistentModelID
          )
          .frame(maxWidth: .infinity)
        }
        ForEach(chat.reversed(), id: \.persistentModelID) { msg in
          ChannelMessageBubble(message: msg)
        }
      }
      .scrollTargetLayout()
      .padding()
      .frame(maxWidth: RNSLayout.threadWidth)
      .frame(maxWidth: .infinity)
    }
    .overlay {
      if chat.isEmpty {
        RNSEmptyState(
          title: "No Messages Yet",
          systemImage: "bubble.left.and.bubble.right",
          description: connecting
            ? "Connecting to hub…" : "Messages posted to this room will appear here.")
      }
    }
    .rnsBottomScrollAnchor(keeping: window.top)
    .scrollDismissesKeyboard(.interactively)
  }
}

// MARK: - RoomEventFeed

/// The room's events, pinned above the chat: three lines tall, or eight while the latest is a
/// longer reply, scrolling on its own for the rest. `ChannelRoomView` discards them when the room
/// closes.
private struct RoomEventFeed: View {
  let events: [ChannelMessageEntity]
  /// One `SystemLine`: a caption line plus its vertical padding.
  @ScaledMetric(relativeTo: .caption) private var lineHeight: CGFloat = 20

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(events) { SystemLine(message: $0) }
      }
      .padding(.horizontal)
      .frame(maxWidth: RNSLayout.threadWidth)
      .frame(maxWidth: .infinity)
    }
    .frame(maxHeight: lineHeight * (events.last?.content.contains("\n") == true ? 8 : 3))
    .fixedSize(horizontal: false, vertical: true)
    .rnsBottomScrollAnchor()
  }
}

// MARK: - RoomMembersList

private struct RoomMembersList: View {
  let hub: RRCHub?
  let room: String
  let members: [Data]
  @Environment(NomadNetController.self) private var nomadNet

  var body: some View {
    let own = nomadNet.rrcManager?.identity?.hash
    let rows =
      members
      .map { (peer: $0, name: hub?.displayNameFor($0) ?? $0.hexString) }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    List {
      Section {
        ForEach(rows, id: \.peer) { row in
          HStack {
            Text(row.name)
            if let own, row.peer == own || own.starts(with: row.peer) {
              Text("You").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(row.peer.hexString.prefix(12))
              .font(.caption.monospaced())
              .foregroundStyle(.tertiary)
              .textSelection(.enabled)
          }
        }
      } header: {
        Text(members.count == 1 ? "1 member in #\(room)" : "\(members.count) members in #\(room)")
      } footer: {
        if members.isEmpty {
          Text("The hub hasn't reported who is here yet.")
        }
      }
    }
    .rnsContentListStyle()
  }
}

// MARK: - SystemLine

/// A room event such as "alice joined", shown centered.
private struct SystemLine: View {
  let message: ChannelMessageEntity

  var body: some View {
    HStack(spacing: 4) {
      Text(message.content)
        .textSelection(.enabled)
      Text(message.timestamp, style: .time)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 2)
  }
}

// MARK: - ChannelMessageBubble

private struct ChannelMessageBubble: View {
  let message: ChannelMessageEntity

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(message.displaySender)
          .font(.caption.weight(.semibold))
          .foregroundStyle(Color.rnsAccent)
        Spacer()
        Text(message.timestamp, style: .time)
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
      Text(message.content)
        .font(.body)
        .textSelection(.enabled)
    }
    .padding(.vertical, 4)
  }
}
