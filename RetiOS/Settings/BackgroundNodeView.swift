//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import SwiftUI

/// The shared instance in the packet tunnel (RI-09).
///
/// It keeps Reticulum running with the app closed, and shares the tunnel with the Yggdrasil
/// node but has its own setting.
struct BackgroundNodeView: View {
  @Environment(StackController.self) private var stack

  var body: some View {
    let vpn = stack.yggdrasilVPN
    rnsSettingsContainer {
      Section {
        Toggle(
          "Run in background",
          isOn: Binding(
            get: { stack.backgroundNodeEnabled },
            set: { enabled in Task { await stack.setBackgroundNode(enabled: enabled) } }))
      } footer: {
        Text(
          "Runs this device's Reticulum node in a network extension, so it keeps working while "
            + "the app is closed. To save battery it disconnects while this device sleeps, unless "
            + "an RRC room is set to stay connected: messages arrive when it wakes, and "
            + "calls can be missed. RetiOS connects "
            + "through it the next time it opens. The system shows it as a VPN, but it carries none of "
            + "your traffic. Yggdrasil peers and I2P need the app's own node.")
      }

      if stack.backgroundNodeEnabled {
        Section("Status") {
          LabeledContent("Extension", value: vpn.status.rawValue.capitalized)
          LabeledContent(
            "This app", value: stack.inBackgroundNode ? "Connected through it" : "Own connections")
          if let probe = vpn.instanceProbe {
            LabeledContent("Shared instance") {
              Text(probe).font(.caption.monospaced()).textSelection(.enabled)
            }
          }
        }
      }

      if let error = vpn.lastError {
        Section {
          Label(error, systemImage: "exclamationmark.triangle")
            .foregroundStyle(Color.rnsError)
        }
      }
    }
    .navigationTitle("Background Node")
    .rnsInlineNavigationTitle()
    .task {
      await vpn.refreshManager()
      await vpn.pollWhileVisible()
    }
  }
}
