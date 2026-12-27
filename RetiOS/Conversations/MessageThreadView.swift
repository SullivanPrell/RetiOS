//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct MessageThreadView: View {
  let peerHash: String
  @Environment(StackController.self) private var stack
  @Environment(\.modelContext) private var context
  @State private var window = MessageWindow()
  @Query private var unread: [MessageEntity]
  @Query private var peers: [PeerEntity]
  // Changes only on send. The draft lives in ComposeBar, so typing invalidates ComposeBar.body and
  // not the message list.
  @State private var errorMessage: String?
  // Bumped on a successful send / failed send to drive haptic feedback.
  @State private var sentTick = 0
  @State private var failTick = 0
  // Bumped when the peer is saved as a contact; drives both the haptic and the
  // transient confirmation below.
  @State private var contactAddedTick = 0
  @State private var showContactAdded = false

  init(peerHash: String) {
    self.peerHash = peerHash
    // Its own query, because an unread message can be older than the ones the list holds.
    _unread = Query(
      filter: #Predicate<MessageEntity> { $0.conversationHash == peerHash && !$0.isRead })
    _peers = Query(filter: #Predicate<PeerEntity> { $0.destinationHash == peerHash })
  }

  var body: some View {
    ScrollView {
      ThreadMessages(peerHash: peerHash, window: $window, resend: resend)
        .padding(.horizontal)
        .padding(.vertical, 8)
        // iPad / Mac: this renders in a NavigationSplitView detail column
        // ~1000 pt wide, and an unconstrained thread turns every message
        // into one 130-character line. The compose bar below takes the same
        // cap so the bar never spans wider than the content it separates.
        // The outer .infinity frame re-centers the capped column instead of
        // leaving it flush leading.
        .frame(maxWidth: RNSLayout.threadWidth)
        .frame(maxWidth: .infinity)
    }
    // Holds the bottom through the first layout, the keyboard and compose-field growth.
    .rnsBottomScrollAnchor(keeping: window.top)
    // Messages-style: drag the list down and the keyboard follows the
    // finger. With the anchor in place this now stays glued to the newest
    // message throughout the interactive dismissal instead of jumping at
    // the end of it.
    .scrollDismissesKeyboard(.interactively)
    .onChange(of: unread.count) { _, _ in markRead() }
    .onAppear {
      markRead()
      NotificationManager.shared.visibleConversationHash = peerHash
    }
    .onDisappear {
      if NotificationManager.shared.visibleConversationHash == peerHash {
        NotificationManager.shared.visibleConversationHash = nil
      }
    }
    // `rnsBottomBar` (safeAreaBar on 26) instead of safeAreaInset: it also extends the scroll
    // view's bottom edge effect, so bubbles fade out under the bar.
    .rnsBottomBar { composeBar }
    .rnsCanvasBackground()
    // Transient confirmation. A button that vanishes on tap can read as a mis-tap, and nothing else
    // on this screen changes.
    .overlay(alignment: .top) {
      if showContactAdded {
        Label("Added to Contacts", systemImage: "person.crop.circle.badge.checkmark")
          .font(.caption.weight(.medium))
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.thinMaterial, in: Capsule())
          .padding(.top, 8)
          .transition(.move(edge: .top).combined(with: .opacity))
          // The state change is the announcement; the capsule itself
          // isn't a control and shouldn't be a VoiceOver stop.
          .accessibilityHidden(true)
      }
    }
    .toolbar {
      // Present only while the peer is *not* a contact. `peers` is a live
      // @Query on this hash, so flipping isContact (or inserting the row in
      // the no-announce case) removes this item on the next render without
      // any extra state.
      if !isContact {
        ToolbarItem(placement: .rnsTrailing) {
          // Image rather than Label: a Label in a nav-bar button
          // renders titleAndIcon, putting the words "Add Contact"
          // beside the peer's name in the title bar. Icon + an
          // accessibility label is this app's toolbar idiom.
          Button(action: addContact) {
            Image(systemName: "person.crop.circle.badge.plus")
          }
          .accessibilityLabel("Add Contact")
          .help("Add Contact")
        }
      }
    }
    .rnsDetailTitle(peerDisplayName)
    // Tied to the tick, because `.task(id:)` is cancelled when the user navigates away.
    .task(id: contactAddedTick) {
      guard contactAddedTick > 0 else { return }
      withAnimation { showContactAdded = true }
      try? await Task.sleep(for: .seconds(2))
      withAnimation { showContactAdded = false }
    }
    .rnsFeedback(.success, trigger: sentTick)
    .rnsFeedback(.error, trigger: failTick)
    .rnsFeedback(.success, trigger: contactAddedTick)
  }

  /// The bottom bar: an optional error line, then the compose row.
  ///
  /// Glass stays on the container, as HIG ▸ Virtual keyboards asks. `.screenBottom` makes the bar's
  /// bottom corners follow the display's radius.
  ///
  /// There's no `Divider()` on version 26, where `rnsBottomBar` extends the scroll edge effect into
  /// the inset. `rnsLegacyBarChrome` draws the hairline on earlier versions.
  private var composeBar: some View {
    VStack(spacing: 0) {
      if let err = errorMessage {
        Text(err)
          .font(.caption)
          .foregroundStyle(Color.rnsError)
          .frame(maxWidth: .infinity, alignment: .leading)
          // Matches ComposeBar's own horizontal padding below, so the
          // error lines up with the field it refers to.
          .padding(.horizontal)
          .padding(.top, 6)
      }
      ComposeBar(onSend: sendMessage, onDraftChanged: { errorMessage = nil })
    }
    // Same cap as the thread above, so the bar and the content it separates
    // share one edge on iPad and Mac.
    .frame(maxWidth: RNSLayout.threadWidth)
    .frame(maxWidth: .infinity)
    .rnsLegacyBarChrome()
    .rnsBarMaterial(.screenBottom)
  }

  private var peerDisplayName: String {
    peers.first?.label ?? "<\(String(peerHash.prefix(8)))>"
  }

  /// No PeerEntity at all means the thread was opened for a hash that has never
  /// announced (compose-to-hash), which is likewise "not a
  /// contact"—so the add action is offered in both cases.
  private var isContact: Bool {
    peers.first?.isContact == true
  }

  /// Save this thread's peer to the address book.
  ///
  /// Deliberately re-fetches rather than trusting `peers.first`: announce
  /// ingest runs on a background context and merges into this one
  /// asynchronously (see LXMFPeerAnnounceHandler), so the @Query snapshot this
  /// body was built from can be a beat behind. Inserting on a stale "no row"
  /// reading would violate the `@Attribute(.unique)` on `destinationHash`.
  /// Same fetch-then-upsert idiom as AddContactSheet.save().
  private func addContact() {
    let hash = peerHash
    let descriptor = FetchDescriptor<PeerEntity>(
      predicate: #Predicate { $0.destinationHash == hash }
    )
    if let existing = try? context.fetch(descriptor).first {
      existing.isContact = true
    } else {
      // Never announced. Insert the row the announce handler would have
      // created; a later announce upserts by hash and fills in the display
      // name instead of colliding. No displayName is invented here—the
      // list falls back to `<shorthash>` via PeerEntity.label, and a made-up
      // name would be indistinguishable from an announced one.
      context.insert(PeerEntity(destinationHash: hash, isContact: true))
    }
    try? context.save()
    contactAddedTick += 1
  }

  /// Clear the unread flag on everything in this thread—called when the
  /// thread is opened and whenever new messages arrive while it's visible.
  private func markRead() {
    guard !unread.isEmpty else { return }
    for msg in unread { msg.isRead = true }
    try? context.save()
  }

  private func resend(_ message: MessageEntity) {
    Task {
      do {
        try await stack.resendWithFreshPath(message, context: context)
        errorMessage = nil
        sentTick += 1
      } catch {
        errorMessage = error.localizedDescription
        failTick += 1
      }
    }
  }

  // `text` is trimmed; ComposeBar calls only with text or attachments.
  /// Returns whether the message was queued, so the bar keeps the draft when it wasn't.
  private func sendMessage(_ text: String, _ attachments: MessageAttachments?) -> Bool {
    guard let peerData = Data(hexString: peerHash) else { return false }
    do {
      try stack.send(content: text, attachments: attachments, to: peerData, context: context)
      errorMessage = nil
      sentTick += 1
      return true
    } catch {
      errorMessage = error.localizedDescription
      failTick += 1
      return false
    }
  }
}

/// How much of a thread or room its list holds.
///
/// Every peer save re-runs a visible list's query on the main thread, so a list holds only its
/// newest messages until the user asks for more.
struct MessageWindow {
  static let page = 100
  var limit = page
  /// The oldest message held, or nil until the newest `limit` are read.
  ///
  /// A date and not a count: with a count, each arrival drops the oldest row, which moves the
  /// rows a reader has scrolled up to.
  var start: Date?
  /// The top row when the user last asked for more.
  var top: PersistentIdentifier?

  mutating func settle(count: Int, oldest: Date?) {
    start = count < limit ? .distantPast : oldest
  }
}

struct EarlierMessagesButton: View {
  @Binding var window: MessageWindow
  let count: Int
  let oldest: PersistentIdentifier

  var body: some View {
    Button("Show Earlier Messages") {
      window = MessageWindow(limit: count + MessageWindow.page, top: oldest)
    }
    .font(.footnote)
    .frame(minHeight: 44)
  }
}

/// The rows of a thread, from its newest messages.
struct ThreadMessages: View {
  @Binding var window: MessageWindow
  let resend: (MessageEntity) -> Void
  @Query private var messages: [MessageEntity]

  init(
    peerHash: String, window: Binding<MessageWindow>, resend: @escaping (MessageEntity) -> Void
  ) {
    _window = window
    self.resend = resend
    _messages = Query(Self.descriptor(peerHash: peerHash, window: window.wrappedValue))
  }

  static func descriptor(
    peerHash: String, window: MessageWindow
  ) -> FetchDescriptor<MessageEntity> {
    let start = window.start ?? .distantPast
    var descriptor = FetchDescriptor<MessageEntity>(
      predicate: #Predicate { $0.conversationHash == peerHash && $0.timestamp >= start },
      sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
    if window.start == nil { descriptor.fetchLimit = window.limit }
    return descriptor
  }

  var body: some View {
    LazyVStack(spacing: 8) {
      if window.start ?? .distantPast > .distantPast, let oldest = messages.last {
        EarlierMessagesButton(
          window: $window, count: messages.count, oldest: oldest.persistentModelID)
      }
      ForEach(messages.reversed(), id: \.persistentModelID) { msg in
        MessageBubble(
          message: msg, onResend: msg.canResendWithFreshPath ? { resend(msg) } : nil)
      }
    }
    .scrollTargetLayout()
    .onChange(of: window.start == nil, initial: true) { _, unsettled in
      if unsettled { window.settle(count: messages.count, oldest: messages.last?.timestamp) }
    }
  }
}

// MARK: - Compose bar
//
// Owns `draft` as private @State so keystrokes only re-evaluate ComposeBar.body—not
// the ScrollView + message list in the parent. The parent receives text only
// when the user actually taps Send (or submits via keyboard).

private struct ComposeBar: View {
  /// Called with trimmed text and any attachments when the user sends; false keeps the draft.
  let onSend: (String, MessageAttachments?) -> Bool
  /// Called when the user edits the draft.
  ///
  /// The parent uses it to clear a stale send error.
  let onDraftChanged: () -> Void
  @State private var draft = ""
  @FocusState private var isFocused: Bool
  /// Set while `submit()` clears the field, so the reset isn't reported as a user edit.
  ///
  /// A failed send sets `errorMessage` before `submit()` clears the draft. Without this flag the
  /// draft's `.onChange` would clear the error before it's drawn.
  @State private var isResettingDraft = false
  @State private var attachments = MessageAttachments()
  @State private var showPhotos = false
  @State private var photo: PhotosPickerItem?
  @State private var showFiles = false
  @State private var attachError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !attachments.isEmpty || attachError != nil { pendingAttachments }
      inputRow
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
    .onChange(of: photo) { _, item in
      guard let item else { return }
      photo = nil
      Task {
        let data = try? await item.loadTransferable(type: Data.self)
        if let image = data.flatMap(MessageAttachments.ImageAttachment.init(picked:)) {
          attachments.image = image
          attachError = nil
        } else {
          attachError = "That photo couldn't be read."
        }
      }
    }
    .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item]) { result in
      guard case .success(let url) = result else { return }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      if let data = try? Data(contentsOf: url) {
        attachments.files.append(.init(name: url.lastPathComponent, data: data))
        attachError = nil
      } else {
        attachError = "That file couldn't be read."
      }
    }
  }

  private var pendingAttachments: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let image = attachments.image {
        pendingChip(icon: "photo", title: "Photo", bytes: image.data.count) {
          attachments.image = nil
        }
      }
      ForEach(Array(attachments.files.enumerated()), id: \.offset) { index, file in
        pendingChip(icon: "doc", title: file.name, bytes: file.data.count) {
          attachments.files.remove(at: index)
        }
      }
      if let attachError {
        Text(attachError).font(.caption).foregroundStyle(Color.rnsError)
      } else if attachments.exceedsDeliveryLimit {
        Text("Recipients accept up to 1000 KB. Remove an attachment to send.")
          .font(.caption)
          .foregroundStyle(Color.rnsError)
      }
    }
  }

  private func pendingChip(
    icon: String, title: String, bytes: Int, remove: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon).foregroundStyle(.secondary)
      Text(title).font(.caption).lineLimit(1).truncationMode(.middle)
      Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        .font(.caption)
        .foregroundStyle(.secondary)
      Button(action: remove) {
        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
      .accessibilityLabel("Remove \(title)")
    }
  }

  private var inputRow: some View {
    HStack(spacing: 8) {
      Menu {
        Button {
          showPhotos = true
        } label: {
          Label("Photo", systemImage: "photo")
        }
        Button {
          showFiles = true
        } label: {
          Label("File", systemImage: "doc")
        }
      } label: {
        Image(systemName: "paperclip")
          .font(.title3)
          .foregroundStyle(Color.rnsAccent)
      }
      .menuIndicator(.hidden)
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
      .accessibilityLabel("Attach")

      // NOTE: no `.onSubmit` here. This is a multiline (`axis: .vertical`)
      // field, so Return inserts a newline and `.onSubmit` never fires on
      // iOS—attaching it only misleads. Sending is via the button (and,
      // on macOS, the ⌘Return keyboard shortcut on that button).
      TextField("Message", text: $draft, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...5)
        .focused($isFocused)
        .onChange(of: draft) { _, _ in
          if isResettingDraft { isResettingDraft = false } else { onDraftChanged() }
        }

      Button(action: submit) {
        Image(systemName: "arrow.up.circle.fill")
          .font(.title2)
          .foregroundStyle(canSend ? Color.rnsAccent : Color.secondary)
      }
      // The glyph is only ~22pt; give the button the 44x44pt minimum hit
      // region (contentShape so the whole frame is tappable, not the glyph).
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
      .disabled(!canSend)
      .keyboardShortcut(.return, modifiers: .command)
      .accessibilityLabel("Send message")
    }
  }

  private var canSend: Bool {
    if attachments.exceedsDeliveryLimit { return false }
    return !attachments.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func submit() {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canSend, onSend(text, attachments.isEmpty ? nil : attachments) else { return }
    attachments = MessageAttachments()
    attachError = nil
    guard !draft.isEmpty else { return }
    isResettingDraft = true
    draft = ""
  }
}

// MARK: - Delivery icon

/// The message's transport state.
///
/// `.delivered` means the recipient proved receipt. `.sending` means in flight and not yet proved,
/// which can last a while. `.outbound` means queued, including for a retry after a delivery
/// timeout, and it has its own icon so the user can see the retry.
private func deliveryIcon(state: Int16) -> some View {
  Group {
    switch state {
    case 0x08:  // delivered—the recipient proved it
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(Color.rnsSuccess)
        .accessibilityLabel("Delivered")
    case 0x04:  // sent (opportunistic: handed off, no proof possible)
      Image(systemName: "checkmark")
        .foregroundStyle(.secondary)
        .accessibilityLabel("Sent")
    case 0x02:  // sending—in flight, awaiting the recipient's proof
      Image(systemName: "arrow.up.circle")
        .foregroundStyle(.secondary)
        .accessibilityLabel("Sending")
    case 0x01:  // outbound—queued, or returned here by a delivery timeout
      Image(systemName: "clock.arrow.circlepath")
        .foregroundStyle(.secondary)
        .accessibilityLabel("Queued for delivery")
    case 0xFF:  // failed
      Image(systemName: "exclamationmark.circle")
        .foregroundStyle(Color.rnsError)
        .accessibilityLabel("Failed to send")
    default:
      Image(systemName: "clock")
        .foregroundStyle(.secondary)
        .accessibilityLabel("Pending")
    }
  }
  .font(.caption2)
}

// MARK: - Bubble

private struct MessageBubble: View {
  let message: MessageEntity
  /// Set for an outbound message that didn't deliver.
  var onResend: (() -> Void)?

  /// Lazily decode LXMF attachments from the stored packed bytes.
  private var attachments: MessageAttachments? {
    guard message.hasAttachments, let packed = message.packedMessage else { return nil }
    return MessageAttachments.decode(from: packed)
  }

  var body: some View {
    let att = attachments
    let hasText = !message.content.isEmpty
    return HStack {
      if message.isOutbound { Spacer(minLength: 40) }
      VStack(alignment: message.isOutbound ? .trailing : .leading, spacing: 4) {
        if !message.title.isEmpty {
          Text(message.title)
            .font(.caption.bold())
            .foregroundStyle(.secondary)
        }

        if let att {
          AttachmentsView(attachments: att, outbound: message.isOutbound)
            .contextMenu {
              if let onResend {
                Button(action: onResend) {
                  Label("Resend with Fresh Path", systemImage: "arrow.clockwise")
                }
              }
            }
        }

        // Show the text bubble when there's text, or as an "(empty)"
        // placeholder only when the message carries neither text nor
        // any attachment this view can render.
        if hasText || att == nil {
          Text(hasText ? message.content : "(empty)")
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            // Received bubble uses the secondary grouped surface (white in
            // Light, dark-gray in Dark) so it always contrasts with the
            // grouped page—tertiary would match the page exactly in Light.
            .background(message.isOutbound ? Color.rnsAccentFill : Color.rnsSurface)
            .foregroundStyle(message.isOutbound ? .white : .primary)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contextMenu {
              if hasText {
                Button {
                  rnsCopyToPasteboard(message.content)
                } label: {
                  Label("Copy", systemImage: "doc.on.doc")
                }
              }
              if let onResend {
                Button(action: onResend) {
                  Label("Resend with Fresh Path", systemImage: "arrow.clockwise")
                }
              }
            }
        }

        HStack(spacing: 4) {
          // The date too once the message isn't from today.
          Text(
            message.timestamp.formatted(
              date: Calendar.current.isDateInToday(message.timestamp) ? .omitted : .abbreviated,
              time: .shortened)
          )
          .font(.caption2)
          .foregroundStyle(.secondary)
          if message.isOutbound {
            deliveryIcon(state: message.deliveryState)
          }
        }
      }
      // `Spacer(minLength:)` alone only guarantees a 40 pt gutter—it does
      // not stop the bubble taking the other 950 pt of an iPad detail
      // column. Capping the bubble is what keeps a long message a
      // paragraph instead of one 130-character line, on the platform where
      // this view is widest.
      .frame(
        maxWidth: RNSLayout.bubbleWidth,
        alignment: message.isOutbound ? .trailing : .leading)
      if !message.isOutbound { Spacer(minLength: 40) }
    }
  }
}

// MARK: - Attachments

/// Renders the image, file, audio and telemetry attachments of an LXMF message.
///
/// Display only: it doesn't play audio or save files.
private struct AttachmentsView: View {
  let attachments: MessageAttachments
  let outbound: Bool

  var body: some View {
    VStack(alignment: outbound ? .trailing : .leading, spacing: 6) {
      if let image = attachments.image, let rendered = platformImage(image.data) {
        rendered
          .resizable()
          .scaledToFit()
          .frame(maxWidth: 240, maxHeight: 240)
          .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      } else if let image = attachments.image {
        // Bytes present but not decodable as an image on this platform.
        chip(
          icon: "photo", title: "Image", detail: "\(image.type) · \(byteLabel(image.data.count))")
      }

      ForEach(Array(attachments.files.enumerated()), id: \.offset) { _, file in
        chip(icon: "doc", title: file.name, detail: byteLabel(file.data.count))
      }

      if let audio = attachments.audio {
        chip(
          icon: "waveform", title: "Audio message",
          detail: "mode \(audio.mode) · \(byteLabel(audio.data.count))")
      }

      if let telemetry = attachments.telemetryBytes {
        chip(
          icon: "chart.bar.doc.horizontal", title: "Telemetry",
          detail: byteLabel(telemetry))
      }
    }
  }

  private func chip(icon: String, title: String, detail: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: icon)
        .foregroundStyle(Color.rnsAccent)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(.caption.weight(.medium))
          .lineLimit(1)
        Text(detail)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color.rnsSurface)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private func byteLabel(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
  }
}

// MARK: - Cross-platform image decode

#if canImport(UIKit)
import UIKit
func platformImage(_ data: Data) -> Image? {
  UIImage(data: data).map { Image(uiImage: $0) }
}
#elseif canImport(AppKit)
import AppKit
func platformImage(_ data: Data) -> Image? {
  NSImage(data: data).map { Image(nsImage: $0) }
}
#else
func platformImage(_ data: Data) -> Image? { nil }
#endif
