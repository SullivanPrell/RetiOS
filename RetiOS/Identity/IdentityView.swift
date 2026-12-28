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
import UniformTypeIdentifiers

struct IdentityView: View {
  @Environment(StackController.self) private var stack
  @Environment(CallsController.self) private var calls
  @State private var draftName: String = ""
  // RRC chat nickname: read live by RRCManager.getNickname() via the
  // NomadNetAppAdapter, so saving here takes effect on the next message.
  @AppStorage("rrcNickname") private var rrcNickname: String = ""
  // Read by the controllers' announce timers on every tick, so a change applies at once.
  @AppStorage(AnnounceSchedule.intervalKey) private var announceInterval =
    AnnounceSchedule.defaultInterval
  @FocusState private var nameFocused: Bool
  @State private var exportBytes: Data?
  @State private var showExporter = false
  @State private var showImporter = false
  @State private var importBytes: Data?
  @State private var importedHash: Data?
  @State private var transferError: String?

  private var nameIsDirty: Bool {
    draftName.trimmingCharacters(in: .whitespacesAndNewlines) != stack.nodeDisplayName
  }

  var body: some View {
    Form {
      addressesSection
      announceIntervalSection
      displayNameSection
      chatNicknameSection
      backupSection
    }
    // macOS's automatic `Form` style is `.columns`.
    .formStyle(.grouped)
    .fileExporter(
      isPresented: $showExporter, item: exportBytes, contentTypes: [.data],
      defaultFilename: "identity-\(stack.identity?.hexHash.prefix(8) ?? "")"
    ) { result in
      if case .failure(let error) = result { transferError = error.localizedDescription }
    }
    .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item]) { result in
      guard case .success(let url) = result else { return }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      guard let bytes = try? Data(contentsOf: url), Identity.fromBytes(bytes) != nil else {
        transferError = StackController.IdentityTransferError.notAnIdentity.localizedDescription
        return
      }
      importBytes = bytes
    }
    .confirmationDialog(
      "Replace this device's identity?",
      isPresented: Binding(get: { importBytes != nil }, set: { if !$0 { importBytes = nil } }),
      titleVisibility: .visible
    ) {
      Button("Replace at Next Start", role: .destructive) {
        guard let bytes = importBytes else { return }
        do {
          importedHash = try stack.stageIdentityImport(bytes)
        } catch {
          transferError = error.localizedDescription
        }
      }
    } message: {
      Text(
        "Your current addresses stop working on this device. Export the current identity first if you want to keep it."
      )
    }
    .alert(
      "Identity imported",
      isPresented: Binding(get: { importedHash != nil }, set: { if !$0 { importedHash = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(
        "Quit and reopen RetiOS to start as \(importedHash.map { String($0.hexString.prefix(16)) } ?? "")."
      )
    }
    .alert(
      "Identity",
      isPresented: Binding(get: { transferError != nil }, set: { if !$0 { transferError = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(transferError ?? "")
    }
    .rnsScreenBackground()
    .navigationTitle("Identity")
    .rnsInlineNavigationTitle()
    .onAppear { draftName = stack.nodeDisplayName }
  }

  // MARK: - Sections

  private var displayNameSection: some View {
    Section {
      TextField("Your name (shown to peers)", text: $draftName)
        .focused($nameFocused)
        .autocorrectionDisabled()
        .onSubmit { commitName() }
        // `.keyboard` placement is iOS-only (it targets the software
        // keyboard's accessory bar); on macOS it would misfile into the
        // Touch Bar. Guard so the Mac build stays clean.
        #if os(iOS)
      .toolbar {
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") { commitName() }
          .bold()
        }
      }
        #endif

      if nameIsDirty {
        Button(action: commitName) {
          Label("Save Name", systemImage: "checkmark.circle.fill")
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.rnsAccentFill)
        .controlSize(.regular)
      }
    } header: {
      Text("Display name")
    } footer: {
      Text(
        "This name is included in your LXMF announces. Peers see it instead of your raw hash. Leave blank to announce anonymously."
      )
    }
  }

  private var backupSection: some View {
    Section {
      Button {
        guard let identity = stack.identity else { return }
        do {
          exportBytes = try StackController.identityExport(identity)
          showExporter = true
        } catch {
          transferError = error.localizedDescription
        }
      } label: {
        Label("Export Identity", systemImage: "square.and.arrow.up")
      }
      .disabled(stack.identity == nil)
      Button {
        showImporter = true
      } label: {
        Label("Import Identity", systemImage: "square.and.arrow.down")
      }
      .disabled(stack.storageURL == nil)
    } header: {
      Text("Backup")
    } footer: {
      Text(
        "The file is your private key, in the format rnid reads. Anyone who has it can read your messages and use your addresses, so keep it private. An imported identity takes over when RetiOS next starts."
      )
    }
  }

  private var chatNicknameSection: some View {
    Section {
      TextField("Nickname in RRC channels", text: $rrcNickname)
        .autocorrectionDisabled()
        .rnsNoAutocapitalization()
    } header: {
      Text("Chat nickname")
    } footer: {
      Text("Shown next to your messages in NomadNet channels (RRC). Leave blank to appear by hash.")
    }
  }

  private var addressesSection: some View {
    Section {
      LabeledContent("Stack") {
        Text(stack.isRunning ? "Running" : "Idle")
      }
      if let hex = stack.identity?.hexHash {
        AddressActionRow(label: "Identity", fullHex: hex, isRunning: stack.isRunning)
      }
      if let hash = stack.lxmfDeliveryHash {
        Toggle(
          "Announce messaging address",
          isOn: Binding(get: { stack.lxmfAnnounceEnabled }, set: { stack.setLXMFAnnounce($0) })
        )
        .disabled(!stack.isRunning)
        AddressActionRow(
          label: "LXMF messaging", fullHex: hash.hexString, isRunning: stack.isRunning,
          lastAnnounced: stack.lastLXMFAnnounce, onAnnounce: { stack.announceLXMFNow() })
      }
      if let hash = calls.lxstCallHash {
        Toggle(
          "Announce call address",
          isOn: Binding(get: { calls.lxstAnnounceEnabled }, set: { calls.setLXSTAnnounce($0) })
        )
        .disabled(!stack.isRunning)
        AddressActionRow(
          label: "LXST calls", fullHex: hash.hexString, isRunning: stack.isRunning,
          lastAnnounced: calls.lastLXSTAnnounce, onAnnounce: { calls.announceLXSTNow() })
      }
    } header: {
      Text("Addresses")
    } footer: {
      Text(
        "Share an address or its QR code so others can reach you. RRC hubs and NomadNet nodes you identify to see your identity hash; it is never announced on its own."
      )
    }
  }

  private var announceIntervalSection: some View {
    Section {
      Picker(
        "Announce every",
        selection: Binding(
          get: { AnnounceSchedule.clamp(announceInterval) },
          set: { announceInterval = AnnounceSchedule.clamp($0) })
      ) {
        ForEach(AnnounceSchedule.presets, id: \.seconds) { preset in
          Text(preset.label).tag(preset.seconds)
        }
      }
    } header: {
      Text("Announce interval")
    } footer: {
      Text(
        "Announced addresses go out at launch and again after this interval. Five minutes is the shortest, to keep the network quiet."
      )
    }
  }

  // MARK: - Actions

  private func commitName() {
    stack.setNodeDisplayName(draftName)
    nameFocused = false
  }
}

#if os(iOS)
/// Opens Identity in a sheet from an iPhone tab's pinned title.
///
/// Regular width reaches Identity from the sidebar, so the button hides there.
struct IdentityButton: View {
  @Environment(StackController.self) private var stack
  @Environment(CallsController.self) private var calls
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var isPresented = false

  var body: some View {
    if sizeClass == .compact {
      Button {
        isPresented = true
      } label: {
        Image(systemName: "person.crop.circle")
      }
      .accessibilityLabel("Identity")
      .sheet(isPresented: $isPresented) {
        NavigationStack {
          IdentityView()
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { isPresented = false }
              }
            }
        }
        .environment(stack)
        .environment(calls)
      }
    }
  }
}
#endif
