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

// MARK: - ChannelsView

/// The RRC tab: joined hubs, and hubs discovered from `rrc.hub` announces.
///
/// Laid out like Messages and Calls: a pinned title whose + opens the join sheet, over a
/// section picker whose second segment lists what the mesh has announced.
struct ChannelsView: View {
  @Environment(NomadNetController.self) private var nomadNet
  @Environment(NotificationManager.self) private var notifs
  @State private var section: RRCSection = .hubs
  @State private var showJoinSheet = false
  @State private var path = NavigationPath()
  /// The hub or room open beside the Mac's list.
  @State private var openPage: ChannelPage?

  var body: some View {
    RNSListDetail(path: $path) {
      Group {
        switch section {
        case .hubs: ChannelsContent(openPage: $openPage) { showJoinSheet = true }
        case .discovered: DiscoveredHubsContent { section = .hubs }
        }
      }
      .rnsSectionPicker(
        [("Hubs", RRCSection.hubs), ("Discovered", RRCSection.discovered)],
        selection: $section, inList: true
      )
      .rnsPinnedTitle("RRC") {
        Button {
          showJoinSheet = true
        } label: {
          Image(systemName: "plus")
        }
        .accessibilityLabel("Join Hub")
      }
      .sheet(isPresented: $showJoinSheet) {
        JoinChannelSheet()
          .environment(nomadNet)
      }
      .navigationDestination(for: ChannelPage.self) { screen(for: $0) }
      // `initial`: the link sets the page before this view may exist.
      .onChange(of: notifs.openChannel, initial: true) { _, page in
        guard let page else { return }
        section = .hubs
        #if os(macOS)
        path = NavigationPath()
        openPage = page
        #else
        path = NavigationPath([page])
        #endif
        notifs.openChannel = nil
      }
      // Another row replaces whatever the open one pushed.
      .onChange(of: openPage) { _, _ in path = NavigationPath() }
    } detail: {
      if let openPage {
        screen(for: openPage).id(openPage)
      } else {
        RNSEmptyState(
          title: "No Room Selected",
          systemImage: "bubble.left.and.bubble.right",
          description: "Choose a hub or room from the list."
        )
        // Keeps the list's button over the list: without an item here it moves to the far edge.
        .rnsDetailTitle("")
      }
    }
  }

  @ViewBuilder
  private func screen(for page: ChannelPage) -> some View {
    if let room = page.room {
      ChannelRoomView(
        channelHash: page.channelHash, destName: page.destName, room: room,
        onChangeRoom: openPage == nil
          ? nil
          : { next in
            openPage = next.map {
              ChannelPage(channelHash: page.channelHash, destName: page.destName, room: $0)
            }
          }
      )
      .environment(nomadNet)
    } else {
      HubRoomsView(
        channelHash: page.channelHash,
        channelName: nomadNet.hub(channelHash: page.channelHash, destName: page.destName)?
          .name ?? String(page.channelHash.prefix(8)),
        destName: page.destName
      )
      .environment(nomadNet)
    }
  }
}

/// An RRC hub, or a room on it, to push in the RRC tab.
struct ChannelPage: Hashable {
  let channelHash: String
  let destName: String
  let room: String?
}

extension ChannelPage {
  init(_ link: MicronLinkAction.RRCLink) {
    self.init(
      channelHash: link.hub.hexString, destName: link.destName ?? RRC.defaultDestName,
      room: link.room)
  }
}

private enum RRCSection: Hashable { case hubs, discovered }

// MARK: - ChannelsContent

/// Joined hubs.
///
/// Inner content, no NavigationStack, so `ChannelsView` owns the one stack.
struct ChannelsContent: View {
  @Environment(NomadNetController.self) private var nomadNet
  @Query(sort: \ChannelEntity.lastActivity, order: .reverse)
  private var channels: [ChannelEntity]
  @State private var leaveTarget: ChannelEntity?
  @Binding var openPage: ChannelPage?
  let onJoin: () -> Void

  var body: some View {
    // Row subtitles list each hub's joined rooms, which only this counter refreshes.
    let _ = nomadNet.rrcRevision
    Group {
      if channels.isEmpty {
        emptyState
      } else {
        channelList
      }
    }
    .rnsCanvasBackground()
    .confirmationDialog(
      "Leave \"\(leaveTarget?.displayName ?? "channel")\"?",
      isPresented: Binding(
        get: { leaveTarget != nil },
        set: { if !$0 { leaveTarget = nil } }),
      titleVisibility: .visible
    ) {
      Button("Leave", role: .destructive) {
        if let c = leaveTarget {
          nomadNet.leaveChannel(channelHash: c.channelHash)
          if openPage?.channelHash == c.channelHash { openPage = nil }
        }
        leaveTarget = nil
      }
      Button("Cancel", role: .cancel) { leaveTarget = nil }
    } message: {
      Text("You will stop receiving messages and the history will be removed.")
    }
  }

  // MARK: - Subviews

  #if os(macOS)
  /// Each hub with its joined rooms under it, so a room is one click away.
  private var channelList: some View {
    List(selection: $openPage) {
      ForEach(channels) { channel in
        let hub = nomadNet.hub(channelHash: channel.channelHash, destName: channel.destName)
        ChannelRowView(channel: channel, rooms: [])
          .tag(
            ChannelPage(channelHash: channel.channelHash, destName: channel.destName, room: nil)
          )
          .contextMenu {
            Button("Leave Hub…", systemImage: "xmark.circle", role: .destructive) {
              leaveTarget = channel
            }
          }
        if let hub {
          ForEach(hub.rooms.sorted(), id: \.self) { room in
            let page = ChannelPage(
              channelHash: channel.channelHash, destName: channel.destName, room: room)
            JoinedRoomRow(room: room, hub: hub)
              .padding(.leading, 24)
              .tag(page)
              .contextMenu {
                LeaveRoomButton {
                  nomadNet.leaveRoom(room, on: hub)
                  if openPage == page { openPage = nil }
                }
              }
          }
        }
      }
    }
    .rnsContentListStyle()
    .rnsScreenBackground()
  }
  #else
  private var channelList: some View {
    List {
      ForEach(channels) { channel in
        NavigationLink {
          HubRoomsView(
            channelHash: channel.channelHash,
            channelName: channel.displayName,
            destName: channel.destName
          )
          .environment(nomadNet)
        } label: {
          ChannelRowView(
            channel: channel,
            rooms: nomadNet.hub(channelHash: channel.channelHash, destName: channel.destName)?
              .rooms.sorted() ?? [])
        }
        .swipeActions(edge: .trailing) {
          Button(role: .destructive) {
            leaveTarget = channel
          } label: {
            Label("Leave", systemImage: "xmark.circle.fill")
          }
        }
      }
    }
    .rnsContentListStyle()
    .rnsScreenBackground()
  }
  #endif

  private var emptyState: some View {
    #if os(macOS)
    VStack(spacing: 14) {
      Image(systemName: "bubble.left.and.bubble.right")
        .font(.system(size: 48))
        .foregroundStyle(Color.rnsTextMuted)
      Text("No Channels")
        .font(.title2.weight(.semibold))
        .foregroundStyle(Color.rnsTextPrimary)
      Text("Use + to join an RRC hub by hash, or browse a NomadNet node that hosts a channel.")
        .font(.callout)
        .foregroundStyle(Color.rnsTextSecondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 340)
      Button("Join a Channel", action: onJoin)
        .buttonStyle(.bordered)
        .padding(.top, 4)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .rnsCanvasBackground()
    #else
    ContentUnavailableView {
      Label("No Channels", systemImage: "bubble.left.and.bubble.right")
    } description: {
      Text("Use + to join an RRC hub by hash, or browse a NomadNet node that hosts a channel.")
    } actions: {
      Button("Join a Channel", action: onJoin)
        .buttonStyle(.bordered)
    }
    #endif
  }
}

// MARK: - DiscoveredHubsContent

/// Hubs heard on `rrc.hub` announces, like the Peers lists of Messages, Calls and NomadNet.
private struct DiscoveredHubsContent: View {
  @Environment(NomadNetController.self) private var nomadNet
  @State private var searchText = ""
  let onJoined: () -> Void

  private var filtered: [DiscoveredHub] {
    guard let q = RNSSearch.query(searchText) else { return nomadNet.discoveredHubs }
    return nomadNet.discoveredHubs.filter {
      RNSSearch.matches(q, name: $0.name, hash: $0.hash.hexString)
    }
  }

  var body: some View {
    // A hub's Joined state comes from `RRCManager`, which only this counter refreshes.
    let _ = nomadNet.rrcRevision
    if nomadNet.discoveredHubs.isEmpty {
      RNSEmptyState(
        title: "No Hubs Heard Yet",
        systemImage: "dot.radiowaves.left.and.right",
        description:
          "RRC hubs appear here as their announces arrive across the mesh. Use + to join one by hash."
      )
    } else {
      List(filtered) { hub in
        HStack(spacing: 12) {
          PeerIdentityView(
            name: hub.name, hash: hub.hash.hexString, lastSeen: hub.lastHeard)
          Spacer()
          if nomadNet.rrcManager?.findHub(hash: hub.hash) != nil {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(Color.rnsSuccess)
              .accessibilityLabel("Joined")
          } else {
            Button("Join") {
              nomadNet.joinChannel(hubHash: hub.hash, name: hub.name)
              onJoined()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.rnsAccent)
            .accessibilityLabel("Join \(hub.name ?? "hub")")
          }
        }
        .padding(.vertical, 2)
      }
      .rnsContentListStyle()
      .rnsScreenBackground()
      .overlay {
        if filtered.isEmpty && !searchText.isEmpty {
          ContentUnavailableView.search(text: searchText)
        }
      }
      .rnsInlineSearch(text: $searchText)
    }
  }
}

// MARK: - ChannelRowView

private struct ChannelRowView: View {
  let channel: ChannelEntity
  let rooms: [String]

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      ZStack {
        Circle()
          .fill(Color.rnsAccent.opacity(0.15))
          .frame(width: 40, height: 40)
        Image(systemName: "bubble.left.and.bubble.right.fill")
          .foregroundStyle(Color.rnsAccent)
          .font(.system(size: 18))
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(channel.displayName)
          .font(.body.weight(.medium))
        if rooms.isEmpty {
          Text(channel.shortHash)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        } else {
          Text(rooms.map { "#\($0)" }.joined(separator: "  "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer()

      VStack(alignment: .trailing, spacing: 4) {
        Text(RNSDate.listTimestamp(channel.lastActivity))
          .font(.caption2)
          .foregroundStyle(.tertiary)
        if channel.unreadCount > 0 {
          Text("\(channel.unreadCount)")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.rnsAccentFill, in: Capsule())
        }
      }
    }
    .padding(.vertical, 4)
  }
}

// MARK: - JoinChannelSheet

struct JoinChannelSheet: View {
  @Environment(NomadNetController.self) private var nomadNet
  @Environment(\.dismiss) private var dismiss

  @State private var hashInput = ""
  @State private var nameInput = ""
  @State private var destInput = RRC.defaultDestName
  @State private var validError: String?

  private var isValid: Bool {
    hashInput.filter(\.isHexDigit).count == 32
  }

  var body: some View {
    NavigationStack {
      Form {
        let nearby = nomadNet.discoveredHubs.filter {
          nomadNet.rrcManager?.findHub(hash: $0.hash) == nil
        }
        if !nearby.isEmpty {
          Section {
            ForEach(nearby) { hub in
              Button {
                nomadNet.joinChannel(hubHash: hub.hash, name: hub.name)
                dismiss()
              } label: {
                VStack(alignment: .leading, spacing: 2) {
                  Text(hub.name ?? "<\(hub.hash.hexString.prefix(8))>")
                    .foregroundStyle(Color.primary)
                  Text(
                    "\(hub.hash.hexString.prefix(16))…  heard \(hub.lastHeard, style: .relative) ago"
                  )
                  .font(.caption.monospaced())
                  .foregroundStyle(.secondary)
                }
              }
              .accessibilityHint("Joins this hub")
            }
          } header: {
            Text("Nearby Hubs")
          } footer: {
            Text("Hubs that announced themselves on the network.")
          }
        }

        Section {
          TextField("Hub hash (32 hex chars)", text: $hashInput)
            .rnsHashFieldStyle()
            .onChange(of: hashInput) { _, _ in
              hashInput = String(hashInput.filter(\.isHexDigit).prefix(32))
              validError = nil
            }
        } header: {
          Text("Hub Destination Hash")
        } footer: {
          if let err = validError {
            Text(err).foregroundStyle(Color.rnsError)
          } else {
            Text("\(hashInput.count)/32 hex characters")
              .foregroundStyle(isValid ? Color.rnsSuccess : .secondary)
          }
        }

        Section("Optional") {
          TextField("Name", text: $nameInput)
            .autocorrectionDisabled()

          TextField("Dest name", text: $destInput)
            .autocorrectionDisabled()
            .rnsNoAutocapitalization()
            .font(.caption.monospaced())
        }
      }
      // macOS's automatic style is `.columns`, and a sheet doesn't inherit one set higher up.
      .formStyle(.grouped)
      .rnsScreenBackground()
      .navigationTitle("Join Channel")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Join") { join() }
            .disabled(!isValid)
        }
      }
    }
  }

  private func join() {
    let hex = hashInput.filter(\.isHexDigit)
    guard hex.count == 32, let hashData = Data(hexString: hex) else {
      validError = "Invalid hash — must be exactly 32 hex characters."
      return
    }
    let dn =
      destInput.trimmingCharacters(in: .whitespaces).isEmpty
      ? RRC.defaultDestName
      : destInput.trimmingCharacters(in: .whitespaces)
    let name = nameInput.trimmingCharacters(in: .whitespaces)
    nomadNet.joinChannel(
      hubHash: hashData,
      destName: dn,
      name: name.isEmpty ? nil : name)
    dismiss()
  }
}
