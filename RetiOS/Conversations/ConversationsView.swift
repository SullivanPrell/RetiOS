//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import SwiftData
import SwiftUI

// MARK: - Messages container

/// Top-level Messages tab—segmented into Conversations and LXMF Peers.
struct ConversationsView: View {
  @Environment(StackController.self) private var stack
  @Environment(NotificationManager.self) private var notifs
  @Environment(\.modelContext) private var context
  @State private var section: MessagesSection = .conversations
  @State private var showCompose = false
  @State private var showAddContact = false
  /// NavigationPath drives both user taps (via NavigationLink(value:)) and
  /// programmatic deep links from notification taps.
  @State private var navPath = NavigationPath()
  /// The peer whose thread or contact page is open beside the Mac's list.
  @State private var openPeer: String?

  /// The lists' selection, which iOS leaves off because its rows push.
  private var selection: Binding<String?>? {
    #if os(macOS)
    $openPeer
    #else
    nil
    #endif
  }

  var body: some View {
    RNSListDetail(path: $navPath) {
      // Only the section picker + list scroll below the pinned title.
      // The picker sits inline on iOS and in the window toolbar on Mac—see
      // `rnsSectionPicker`.
      Group {
        switch section {
        case .conversations:
          ConversationListContent(selection: selection)
        case .contacts:
          ContactsContent(selection: selection)
        case .peers:
          LXMFPeersContent(selection: selection)
        }
      }
      .rnsSectionPicker(
        [
          ("Messages", MessagesSection.conversations),
          ("Contacts", MessagesSection.contacts),
          ("Peers", MessagesSection.peers),
        ], selection: $section, inList: true
      )
      // Flush pinned title with the compose / add-contact action in the
      // header's trailing slot beside the title—matching the Calls tab.
      // (rnsPinnedTitle sizes/tints the action and hides the empty iOS
      // nav bar; pushed thread views set their own nav bar / back button.)
      .rnsPinnedTitle("Messages") {
        headerActionButton
      }
      // ConversationListContent and LXMFPeersContent push String (peerHash) values to a
      // thread; ContactsContent pushes ContactPage, whose Message row pushes the thread.
      .navigationDestination(for: String.self) { hash in
        MessageThreadView(peerHash: hash)
      }
      .navigationDestination(for: ContactPage.self) { ContactDetailView(hash: $0.hash) }
      .sheet(isPresented: $showCompose) {
        ComposeView()
          .environment(stack)
          .environment(\.modelContext, context)
      }
      .sheet(isPresented: $showAddContact) {
        AddContactSheet()
          .environment(\.modelContext, context)
      }
      // Deep link from notification tap: switch to conversations section
      // and push directly to the relevant thread.
      // `initial`: a NomadNet `lxmf@` link sets the hash before this view may exist.
      .onChange(of: notifs.openConversationHash, initial: true) { _, hash in
        guard let hash else { return }
        section = .conversations
        // Replace, not append: the thread may already be open.
        #if os(macOS)
        navPath = NavigationPath()
        openPeer = hash
        #else
        navPath = NavigationPath([hash])
        #endif
        notifs.openConversationHash = nil
      }
      // Menu-bar "File ▸ New Message" (⌘N).
      .onChange(of: notifs.requestCompose) { _, _ in showCompose = true }
      // Menu-bar "File ▸ New Contact" (⌃⌘N)—switch to the Contacts
      // section and open the add-by-hash sheet.
      .onChange(of: notifs.requestAddContact) { _, _ in
        section = .contacts
        showAddContact = true
      }
      // Another row replaces whatever the open one pushed.
      .onChange(of: openPeer) { _, _ in navPath = NavigationPath() }
    } detail: {
      openPeerScreen
        .navigationDestination(for: String.self) { MessageThreadView(peerHash: $0) }
    }
  }

  @ViewBuilder
  private var openPeerScreen: some View {
    if let openPeer {
      Group {
        if section == .contacts {
          ContactDetailView(hash: openPeer)
        } else {
          MessageThreadView(peerHash: openPeer)
        }
      }
      .id(openPeer)
    } else {
      RNSEmptyState(
        title: section == .contacts ? "No Contact Selected" : "No Conversation Selected",
        systemImage: section == .contacts ? "person.crop.circle" : "message",
        description: "Choose one from the list."
      )
      // Keeps the list's button over the list: without an item here it moves to the far edge.
      .rnsDetailTitle("")
    }
  }

  /// Compose (or add-contact, in the Contacts section) action, shown in the
  /// pinned header's trailing slot beside the "Messages" title (the Calls-tab
  /// layout). `rnsPinnedTitle` handles its sizing and accent tint.
  @ViewBuilder
  private var headerActionButton: some View {
    if section == .contacts {
      Button {
        showAddContact = true
      } label: {
        Image(systemName: "person.badge.plus")
      }
      .accessibilityLabel("Add Contact")
    } else {
      Button {
        showCompose = true
      } label: {
        Image(systemName: "square.and.pencil")
      }
      .accessibilityLabel("New Message")
    }
  }
}

private enum MessagesSection: Hashable { case conversations, contacts, peers }

// Search on all three segments uses `rnsInlineSearch`, NOT `.searchable`—this
// is a tab root under `rnsPinnedTitle`, which hides the navigation bar the iOS
// search field would have to live in. See `rnsInlineSearch` for the full
// diagnosis; it fails silently, so it is worth knowing before "fixing" it back.

// MARK: - Conversation list

/// One row's worth of conversation state, fully resolved off the model objects.
///
/// A value type on purpose: it makes rows `Equatable`, so SwiftUI can skip
/// re-rendering rows that didn't change, and it keeps `@Model` references out of
/// the row views (reading a model property inside a row body would re-subscribe
/// that row to the object).
struct ConversationSummary: Identifiable, Equatable, Sendable {
  let peerHash: String
  let preview: String
  let timestamp: Date
  let unread: Int
  var id: String { peerHash }

  /// One entry per conversation: its latest message and unread count, newest first.
  ///
  /// Reads every message, so call it off the main thread.
  static func load(from container: ModelContainer) throws -> [ConversationSummary] {
    let messages = try ModelContext(container).fetch(
      FetchDescriptor<MessageEntity>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)]))
    var latest: [String: MessageEntity] = [:]
    var unread: [String: Int] = [:]
    for msg in messages {
      // `messages` is sorted newest-first, so the first sighting wins.
      if latest[msg.conversationHash] == nil { latest[msg.conversationHash] = msg }
      if !msg.isRead { unread[msg.conversationHash, default: 0] += 1 }
    }
    return latest.values
      .map { ConversationSummary(latest: $0, unread: unread[$0.conversationHash] ?? 0) }
      .sorted { $0.timestamp > $1.timestamp }
  }

  /// `current` with only the conversations of the `changed` messages read again.
  static func update(
    _ current: [ConversationSummary], changed: [PersistentIdentifier],
    from container: ModelContainer
  ) throws -> [ConversationSummary] {
    let context = ModelContext(container)
    let messages = try context.fetch(
      FetchDescriptor<MessageEntity>(
        predicate: #Predicate { changed.contains($0.persistentModelID) }))
    let peers = Set(messages.map(\.conversationHash))
    var summaries = current.filter { !peers.contains($0.peerHash) }
    for peer in peers {
      var newest = FetchDescriptor<MessageEntity>(
        predicate: #Predicate { $0.conversationHash == peer },
        sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
      newest.fetchLimit = 1
      guard let latest = try context.fetch(newest).first else { continue }
      let unread = try context.fetchCount(
        FetchDescriptor<MessageEntity>(
          predicate: #Predicate { $0.conversationHash == peer && !$0.isRead }))
      summaries.append(ConversationSummary(latest: latest, unread: unread))
    }
    return summaries.sorted { $0.timestamp > $1.timestamp }
  }

  /// The messages a `ModelContext.didSave` notification lists under `keys`.
  static func messages(
    in note: Notification, _ keys: ModelContext.NotificationKey...
  ) -> [PersistentIdentifier] {
    keys.flatMap { note.userInfo?[$0.rawValue] as? [PersistentIdentifier] ?? [] }
      .filter { $0.entityName == String(describing: MessageEntity.self) }
  }
}

extension ConversationSummary {
  fileprivate init(latest: MessageEntity, unread: Int) {
    self.init(
      peerHash: latest.conversationHash,
      preview: latest.content.isEmpty
        ? (latest.title.isEmpty ? "…" : latest.title) : latest.content,
      timestamp: latest.timestamp, unread: unread)
  }
}

/// Deduplicated list of conversations (latest message per peer), sorted newest-first.
///
/// Loads the summaries off the main thread once, then re-reads only the conversations a save
/// touches: with 20,000 messages, a full load takes about 650 ms of CPU and 110 MB.
///
/// An `@Query` over every message re-ran its fetch on every save in the app, including the
/// background peer save each announce makes. With 20,000 stored messages and one peer save a
/// second, that held the main thread for about 2.7 s of every 10 s while this tab sat behind
/// whatever screen was open.
private struct ConversationListContent: View {
  let selection: Binding<String?>?
  @Environment(\.modelContext) private var context
  /// `nil` until the first load, so the empty state doesn't flash at launch.
  @State private var summaries: [ConversationSummary]?

  var body: some View {
    Group {
      if let summaries {
        ConversationList(summaries: summaries, selection: selection)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task {
      // Observes before the first load and drops nothing: a missed save leaves a stale row.
      let saves = AsyncStream<[PersistentIdentifier]?> { continuation in
        nonisolated(unsafe) let token = NotificationCenter.default.addObserver(
          forName: ModelContext.didSave, object: nil, queue: nil
        ) { note in
          let changed = ConversationSummary.messages(
            in: note, .insertedIdentifiers, .updatedIdentifiers)
          if !ConversationSummary.messages(in: note, .deletedIdentifiers).isEmpty {
            continuation.yield(nil)
          } else if !changed.isEmpty {
            continuation.yield(changed)
          }
        }
        continuation.onTermination = { _ in NotificationCenter.default.removeObserver(token) }
      }
      await reload(changed: nil)
      for await changed in saves { await reload(changed: changed) }
    }
  }

  /// Reads the conversations of the `changed` messages again, or all of them for `nil`.
  ///
  /// A deleted message can't say which conversation it was in, so a deletion passes `nil`.
  private func reload(changed: [PersistentIdentifier]?) async {
    let container = context.container
    let current = summaries
    let loaded = await Task.detached(priority: .userInitiated) { () -> [ConversationSummary]? in
      if let current, let changed,
        let updated = try? ConversationSummary.update(current, changed: changed, from: container)
      {
        return updated
      }
      return try? ConversationSummary.load(from: container)
    }.value
    if let loaded { summaries = loaded }
  }
}

/// Renders the resolved conversation summaries, attaching display names.
///
/// Owns the `PeerEntity` query so that an announce invalidates *only* this view—rebuilding
/// a name map for the peers with conversations and diffing `Equatable` rows—instead of
/// re-scanning every message.
private struct ConversationList: View {
  let summaries: [ConversationSummary]
  let selection: Binding<String?>?
  @Environment(\.modelContext) private var context
  @Query private var peers: [PeerEntity]
  @State private var searchText = ""
  @State private var pendingDeletion: String?

  /// Fetches only the peers with conversations.
  ///
  /// An unfiltered query re-read every stored peer on each announce save, while this tab sat
  /// behind whatever screen was open.
  init(summaries: [ConversationSummary], selection: Binding<String?>?) {
    self.summaries = summaries
    self.selection = selection
    let wanted = summaries.map(\.peerHash)
    _peers = Query(filter: #Predicate<PeerEntity> { wanted.contains($0.destinationHash) })
  }

  var body: some View {
    if summaries.isEmpty {
      emptyState
    } else {
      let nameByHash = nameLookup()
      let visible = filtered(nameByHash)
      List(visible, selection: selection) { item in
        RNSDetailLink(value: item.peerHash) {
          ConversationRow(summary: item, displayName: nameByHash[item.peerHash])
        }
        .tag(item.peerHash)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            pendingDeletion = item.peerHash
          } label: {
            Label("Delete", systemImage: "trash")
          }
        }
        // Right-click / long-press equivalent of the swipe action—the
        // discoverable path on macOS, where swiping is hidden.
        .contextMenu {
          Button(role: .destructive) {
            pendingDeletion = item.peerHash
          } label: {
            Label("Delete Conversation", systemImage: "trash")
          }
        }
      }
      .rnsContentListStyle()
      .rnsScreenBackground()
      .overlay {
        if visible.isEmpty && !searchText.isEmpty {
          ContentUnavailableView.search(text: searchText)
        }
      }
      .rnsInlineSearch(text: $searchText)
      .confirmationDialog(
        "Delete Conversation",
        isPresented: Binding(
          get: { pendingDeletion != nil },
          set: { if !$0 { pendingDeletion = nil } }
        ),
        titleVisibility: .visible,
        presenting: pendingDeletion
      ) { peerHash in
        Button("Delete Conversation", role: .destructive) {
          deleteConversation(peerHash: peerHash)
          pendingDeletion = nil
        }
        Button("Cancel", role: .cancel) { pendingDeletion = nil }
      } message: { peerHash in
        Text(
          "Every message with “\(nameByHash[peerHash] ?? String(peerHash.prefix(8)))” will be deleted from this device. The mesh can't send them again."
        )
      }
    }
  }

  /// Same match rule as the sibling Peers and Contacts lists: display name or
  /// hash, case-insensitively.
  ///
  /// Matching on the hash matters more here than in
  /// those lists—a conversation with a peer that has never announced a name
  /// has no other handle to search by.
  private func filtered(_ names: [String: String]) -> [ConversationSummary] {
    guard let q = RNSSearch.query(searchText) else { return summaries }
    return summaries.filter { RNSSearch.matches(q, name: names[$0.peerHash], hash: $0.peerHash) }
  }

  /// Names for the peers that actually have conversations; `peers` holds only those.
  private func nameLookup() -> [String: String] {
    var out: [String: String] = [:]
    for p in peers {
      if let name = p.name { out[p.destinationHash] = name }
    }
    return out
  }

  /// Remove every message in a conversation.
  ///
  /// The peer/contact record is
  /// deliberately kept—deleting a thread shouldn't forget the person.
  private func deleteConversation(peerHash: String) {
    let descriptor = FetchDescriptor<MessageEntity>(
      predicate: #Predicate { $0.conversationHash == peerHash }
    )
    for message in (try? context.fetch(descriptor)) ?? [] { context.delete(message) }
    try? context.save()
    if selection?.wrappedValue == peerHash { selection?.wrappedValue = nil }
  }

  private var emptyState: some View {
    RNSEmptyState(
      title: "No Conversations",
      systemImage: "message.fill",
      description: "Send a message to a peer's destination hash to start a conversation."
    )
  }
}

// MARK: - Conversation row
// Takes a pre-resolved value summary + displayName from the parent, so it holds
// no `@Model` reference and no per-row @Query subscription.

private struct ConversationRow: View, Equatable {
  let summary: ConversationSummary
  let displayName: String?

  private var label: String {
    displayName ?? "<\(String(summary.peerHash.prefix(8)))>"
  }

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        RNSAdaptiveRow {
          Text(label)
            .font(summary.unread > 0 ? .headline.weight(.bold) : .headline)
          Spacer()
          Text(RNSDate.listTimestamp(summary.timestamp))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Text(summary.preview)
          .font(.subheadline)
          .foregroundStyle(summary.unread > 0 ? .primary : .secondary)
          .lineLimit(1)
      }
      if summary.unread > 0 {
        Text("\(summary.unread)")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.white)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.rnsAccentFill, in: Capsule())
          .accessibilityLabel("\(summary.unread) unread")
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - LXMF Peers list

/// LXMF peers from announce history, newest first.
struct LXMFPeersContent: View {
  let selection: Binding<String?>?
  @State private var searchText = ""

  /// The most peers the list holds.
  ///
  /// Every peer save re-runs the list's query on the main thread. Search reaches the rest.
  static let limit = 500

  /// The newest `limit` peers matching `search` by name or by hash prefix, case-insensitively,
  /// like the sibling lists.
  static func descriptor(search: String) -> FetchDescriptor<PeerEntity> {
    var descriptor = FetchDescriptor<PeerEntity>(
      sortBy: [SortDescriptor(\.lastSeen, order: .reverse)])
    if let q = RNSSearch.query(search) {
      descriptor.predicate = #Predicate {
        $0.destinationHash.starts(with: q)
          || ($0.nickname?.localizedStandardContains(q)
            ?? ($0.displayName?.localizedStandardContains(q) ?? false))
      }
    }
    descriptor.fetchLimit = limit
    return descriptor
  }

  var body: some View { LXMFPeersList(searchText: $searchText, selection: selection) }
}

private struct LXMFPeersList: View {
  @Environment(\.modelContext) private var context
  @Query private var peers: [PeerEntity]
  @Binding var searchText: String
  let selection: Binding<String?>?

  init(searchText: Binding<String>, selection: Binding<String?>?) {
    _searchText = searchText
    self.selection = selection
    _peers = Query(LXMFPeersContent.descriptor(search: searchText.wrappedValue))
  }

  var body: some View {
    if peers.isEmpty && RNSSearch.query(searchText) == nil {
      RNSEmptyState(
        title: "No Peers Yet",
        systemImage: "person.2.fill",
        description: "Peers appear as their LXMF announces arrive across the mesh."
      )
    } else {
      List(peers, selection: selection) { peer in
        RNSDetailLink(value: peer.destinationHash) {
          LXMFPeerRow(peer: peer)
        }
        .tag(peer.destinationHash)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
          Button {
            peer.isContact.toggle()
            try? context.save()
          } label: {
            Label(
              peer.isContact ? "Remove Contact" : "Add Contact",
              systemImage: peer.isContact
                ? "person.crop.circle.badge.minus" : "person.crop.circle.badge.plus")
          }
          .tint(peer.isContact ? Color.rnsWarning : Color.rnsAccent)
        }
        .contextMenu {
          Button {
            peer.isContact.toggle()
            try? context.save()
          } label: {
            Label(
              peer.isContact ? "Remove Contact" : "Add Contact",
              systemImage: peer.isContact
                ? "person.crop.circle.badge.minus" : "person.crop.circle.badge.plus")
          }
        }
      }
      .rnsContentListStyle()
      .rnsScreenBackground()
      .overlay {
        if peers.isEmpty {
          ContentUnavailableView.search(text: searchText)
        }
      }
      .rnsInlineSearch(text: $searchText)
    }
  }
}

private struct LXMFPeerRow: View {
  let peer: PeerEntity

  var body: some View {
    HStack(spacing: 10) {
      PeerIdentityView(
        name: peer.name ?? "Unknown Peer",
        hash: peer.destinationHash,
        lastSeen: peer.lastSeen)
      Spacer()
      if peer.isContact {
        Image(systemName: "person.crop.circle.badge.checkmark")
          .foregroundStyle(Color.rnsAccent)
          .accessibilityLabel("Contact")
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Contacts list

/// Peers the user has explicitly saved as contacts (manually added or pinned
/// from the discovered-peers list).
///
/// Distinct from the raw announce-derived
/// Peers list—contacts are a deliberate, user-curated address book.
private struct ContactsContent: View {
  let selection: Binding<String?>?
  @Environment(\.modelContext) private var context
  @Query(filter: #Predicate<PeerEntity> { $0.isContact == true })
  private var contacts: [PeerEntity]
  @State private var searchText = ""

  /// The user asked for search on the *peers* lists, but a contact list is the
  /// same shape and sits one segment away; omitting it here would be the more
  /// surprising inconsistency.
  ///
  /// Same match rule as the sibling lists. Sorted here rather than in the query:
  /// SwiftData can't sort by the computed `label`, and sorting by the announced
  /// name files a contact saved as "Mom" under whatever name she announces.
  private var filtered: [PeerEntity] {
    let sorted = contacts.sorted {
      $0.label.localizedStandardCompare($1.label) == .orderedAscending
    }
    guard let q = RNSSearch.query(searchText) else { return sorted }
    return sorted.filter { RNSSearch.matches(q, name: $0.name, hash: $0.destinationHash) }
  }

  var body: some View {
    if contacts.isEmpty {
      RNSEmptyState(
        title: "No Contacts",
        systemImage: "person.crop.circle.badge.plus",
        description: "Save a peer as a contact, or use + to add one by destination hash."
      )
    } else {
      List(filtered, selection: selection) { contact in
        RNSDetailLink(value: ContactPage(hash: contact.destinationHash)) {
          ContactRow(contact: contact)
        }
        .tag(contact.destinationHash)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
          Button(role: .destructive) {
            contact.isContact = false
            try? context.save()
          } label: {
            Label("Remove", systemImage: "person.crop.circle.badge.minus")
          }
        }
        // Right-click / long-press equivalent of the swipe action, so the
        // Remove action is discoverable on macOS (where swiping is hidden)
        //—matching the two sibling lists in this same Messages tab.
        .contextMenu {
          Button(role: .destructive) {
            contact.isContact = false
            try? context.save()
          } label: {
            Label("Remove Contact", systemImage: "person.crop.circle.badge.minus")
          }
        }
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

private struct ContactRow: View {
  let contact: PeerEntity

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "person.crop.circle.fill")
        .font(.title2)
        .foregroundStyle(Color.rnsAccent)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(contact.label)
          .font(.body.weight(.medium))
        Text(contact.destinationHash.truncatedHash)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Add contact sheet

/// Manually save a contact by destination hash, with an optional nickname.
///
/// Updates the existing PeerEntity if the peer has already announced, or
/// creates a new one (which future announces fill in).
struct AddContactSheet: View {
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss

  @State private var hashInput = ""
  @State private var nameInput = ""
  @FocusState private var hashFocused: Bool

  private var hashValid: Bool {
    hashInput.filter { $0.isHexDigit }.count == 32
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Destination") {
          TextField("Destination hash (32 hex chars)", text: $hashInput)
            .rnsHashFieldStyle()
            .focused($hashFocused)
            .onChange(of: hashInput) { _, new in
              // Lowercase to match ComposeView—otherwise an
              // uppercase-hex entry creates a case-mismatched
              // duplicate peer whose thread never links up.
              hashInput = String(new.filter { $0.isHexDigit }.prefix(32)).lowercased()
            }
          if !hashInput.isEmpty && !hashValid {
            Text("Must be a 32-character hex string (16 bytes).")
              .font(.caption)
              .foregroundStyle(Color.rnsError)
          }

        }

        Section("Name") {
          TextField("Nickname (optional)", text: $nameInput)
        }
      }
      // macOS's automatic style is `.columns`, and a sheet doesn't inherit one set higher up.
      .formStyle(.grouped)
      .rnsScreenBackground()
      .navigationTitle("Add Contact")
      .rnsInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { save() }
            .disabled(!hashValid)
        }
      }
      .onAppear { hashFocused = true }
    }
  }

  private func save() {
    let hash = hashInput
    let trimmedName = nameInput.trimmingCharacters(in: .whitespaces)
    let descriptor = FetchDescriptor<PeerEntity>(
      predicate: #Predicate { $0.destinationHash == hash })
    let peer: PeerEntity
    if let existing = try? context.fetch(descriptor).first {
      peer = existing
    } else {
      peer = PeerEntity(destinationHash: hash)
      context.insert(peer)
    }
    peer.isContact = true
    if !trimmedName.isEmpty { peer.nickname = trimmedName }
    try? context.save()
    dismiss()
  }
}
