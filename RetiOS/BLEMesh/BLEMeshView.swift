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

#if os(iOS)
import UIKit
#endif

// MARK: - BLEMeshView

/// Status and control screen for the BLE mesh radio.
///
/// There's nothing to pair with, so it's one toggle, the current state (on, off, unavailable or
/// failed) and a live peer count.
struct BLEMeshView: View {
  @Environment(StackController.self) private var stack
  // Owned at the app level (see `RetiOSApp`), because the radio keeps running when the user leaves
  // this screen.
  @Environment(BLEMeshController.self) private var controller

  var body: some View {
    rnsSettingsContainer {
      statusSection
      if controller.state.isOnline {
        meshSection
      }
      aboutSection
    }
    .rnsScreenBackground()
    .navigationTitle("BLE Mesh")
    // Inline title (flush, no large-title dead space). Matches the other pushed
    // detail screens (Interfaces, Logs, Identity).
    .rnsInlineNavigationTitle()
    .onAppear {
      if let t = stack.transport { controller.setup(transport: t) }
    }
  }

  // MARK: - Status section

  private var statusSection: some View {
    Section {
      HStack(spacing: 10) {
        stateIcon
        VStack(alignment: .leading, spacing: 2) {
          Text(controller.state.label)
            .font(.body)
          if controller.state.isOnline {
            Text(peerSummary)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Toggle("", isOn: meshEnabledBinding)
          .labelsHidden()
          .toggleStyle(.switch)
          .disabled(controller.state == .starting)
          .accessibilityLabel("BLE Mesh")
      }
      .padding(.vertical, 2)

      Toggle(
        "Enable on start",
        isOn: Binding(
          get: { controller.enableOnStart },
          set: { controller.setEnableOnStart($0) }
        ))
    } header: {
      Text("Status")
    } footer: {
      if controller.state == .bluetoothUnavailable {
        VStack(alignment: .leading, spacing: 4) {
          Text(
            "Bluetooth is unavailable or not authorized. Allow it in Settings to mesh with nearby devices."
          )
          .foregroundStyle(Color.rnsError)
          if let settingsURL = Self.bluetoothSettingsURL {
            Link("Open Settings", destination: settingsURL)
          }
        }
      }
    }
  }

  private var peerSummary: String {
    switch controller.peerCount {
    case 0: return "Searching for nearby devices…"
    case 1: return "1 peer in range"
    default: return "\(controller.peerCount) peers in range"
    }
  }

  #if os(iOS)
  private static let bluetoothSettingsURL = URL(string: UIApplication.openSettingsURLString)
  #else
  private static let bluetoothSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
  #endif

  private var meshEnabledBinding: Binding<Bool> {
    Binding(
      get: { [.online, .starting, .waitingForBluetooth].contains(controller.state) },
      set: { isOn in
        if isOn {
          let name = stack.nodeDisplayName.isEmpty ? "RetiOS" : stack.nodeDisplayName
          controller.enable(localName: name)
        } else {
          controller.disable()
        }
      }
    )
  }

  @ViewBuilder
  private var stateIcon: some View {
    // SF Symbols has no Bluetooth glyph, and a missing name renders nothing. `personalhotspot` is
    // the closest, and it's distinct from the antenna icon that the LoRa radio uses. Like
    // `RNodeView`, filled while active and outlined while idle.
    switch controller.state {
    case .online:
      Image(systemName: "personalhotspot.circle.fill")
        .foregroundStyle(Color.rnsSuccess)
        .font(.title2)
    case .failed:
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(Color.rnsError)
        .font(.title2)
    case .bluetoothUnavailable:
      Image(systemName: "personalhotspot.slash")
        .foregroundStyle(Color.rnsError)
        .font(.title2)
    case .waitingForBluetooth:
      Image(systemName: "personalhotspot.slash")
        .foregroundStyle(Color.rnsWarning)
        .font(.title2)
    case .starting:
      ProgressView()
        .controlSize(.regular)
    case .idle:
      Image(systemName: "personalhotspot.circle")
        .foregroundStyle(Color.secondary)
        .font(.title2)
    }
  }

  // MARK: - Mesh readout (shown when online)

  private var meshSection: some View {
    Section("Mesh") {
      LabeledContent("Connected peers") {
        Text("\(controller.peerCount)")
          .foregroundStyle(.secondary)
          .font(.caption.monospaced())
      }
      // Read the controller's mirrored counters, not the interface's own.
      // `BLEMeshInterface` is not observable, so reading it here would
      // register no dependency and the rows would never refresh.
      if controller.meshInterface != nil {
        LabeledContent("Sent") {
          Text(prettyCount(controller.txPackets, bytes: controller.txBytes))
            .foregroundStyle(.secondary)
            .font(.caption.monospaced())
        }
        LabeledContent("Received") {
          Text(prettyCount(controller.rxPackets, bytes: controller.rxBytes))
            .foregroundStyle(.secondary)
            .font(.caption.monospaced())
        }
      }
    }
  }

  private func prettyCount(_ packets: Int, bytes: Int) -> String {
    "\(packets) pkt\(packets == 1 ? "" : "s") · \(prettyByteCount(bytes))"
  }

  private func prettyByteCount(_ bytes: Int) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .binary
    formatter.allowedUnits = [.useBytes, .useKB, .useMB]
    return formatter.string(fromByteCount: Int64(bytes))
  }

  // MARK: - About section

  private var aboutSection: some View {
    Section {
      Text(
        "BLE Mesh lets this device mesh directly with nearby devices over Bluetooth Low Energy: RetiOS, Columba, and other ble-reticulum nodes — no RNode hardware, router, or internet connection required. Every device that joins extends the reach of the mesh for everyone nearby."
      )
      .font(.footnote)
      .foregroundStyle(.secondary)
    } header: {
      Text("About")
    } footer: {
      Text(
        "Uses Bluetooth Low Energy. Range is short — typically tens of meters indoors. Keeping the mesh on increases battery use."
      )
    }
  }
}
