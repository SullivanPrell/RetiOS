//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CoreBluetooth
import XCTest

@testable import RetiOS

/// CoreBluetooth state restoration for the RNode central.
///
/// The simulator has no Bluetooth and can't construct a `CBPeripheral`, so these tests drive
/// the decisions `RNodeScannerController` takes on a relaunch, not the radio.
@MainActor
final class RNodeRestorationTests: XCTestCase {

  /// iOS relaunches the app for a central's peripherals only when the central carries
  /// `CBCentralManagerOptionRestoreIdentifierKey`.
  func testCentralCarriesTheRestoreIdentifier() {
    let options = RNodeScannerController.centralOptions
    XCTAssertEqual(
      options[CBCentralManagerOptionRestoreIdentifierKey] as? String,
      RNodeScannerController.restoreIdentifier)
    XCTAssertFalse(RNodeScannerController.restoreIdentifier.isEmpty)
  }

  /// The relaunched process rebuilds the interface from the settings the link was opened with.
  func testRadioSettingsSurviveARelaunch() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
    defaults.removePersistentDomain(forName: #function)
    defer { defaults.removePersistentDomain(forName: #function) }

    XCTAssertNil(RNodeRadioSettings.saved(in: defaults))
    let radio = RNodeRadioSettings(
      frequency: 868_100_000, bandwidth: 250_000, spreadingFactor: 9, codingRate: 6, txPower: 14)
    radio.save(to: defaults)

    let restored = try XCTUnwrap(RNodeRadioSettings.saved(in: defaults))
    XCTAssertEqual(restored.frequency, 868_100_000)
    XCTAssertEqual(restored.bandwidth, 250_000)
    XCTAssertEqual(restored.spreadingFactor, 9)
    XCTAssertEqual(restored.codingRate, 6)
    XCTAssertEqual(restored.txPower, 14)
  }

  /// A restored link waits for both the powered-on central and the started stack, then
  /// resumes a live connection where it is or redials a pending one.
  func testRestoreStep() {
    let radio = RNodeRadioSettings(
      frequency: 868_100_000, bandwidth: 125_000, spreadingFactor: 8, codingRate: 5, txPower: 7)
    let cases:
      [(CBPeripheralState, Bool, Bool, RNodeRadioSettings?, RNodeScannerController.RestoreStep)] = [
        (.connected, true, true, radio, .discoverServices),
        (.connecting, true, true, radio, .connect),
        (.disconnected, true, true, radio, .connect),
        (.connected, false, true, radio, .wait),
        (.connected, true, false, radio, .wait),
        (.connected, true, true, nil, .drop),
        (.connected, false, false, nil, .drop),
      ]
    for (peripheral, poweredOn, stackReady, radio, expected) in cases {
      XCTAssertEqual(
        RNodeScannerController.restoreStep(
          peripheral: peripheral, poweredOn: poweredOn, stackReady: stackReady, radio: radio),
        expected, "\(peripheral.rawValue) poweredOn=\(poweredOn) stackReady=\(stackReady)")
    }
  }

}
