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
import XCTest

@testable import RetiOS

/// Exporting the identity, and importing one that the next start takes up.
@MainActor
final class IdentityTransferTests: XCTestCase {
  private var storage: URL!

  override func setUpWithError() throws {
    storage = FileManager.default.temporaryDirectory
      .appendingPathComponent("idxfer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: storage)
  }

  private var identityURL: URL { StorageInventory.url(.identity, storage: storage) }
  private var ratchetsURL: URL { StorageInventory.url(.identityRatchets, storage: storage) }

  /// The export is Python's identity file, the private key bytes `Identity.to_file` writes.
  func testTheExportIsTheIdentityFile() throws {
    let identity = Identity()
    try identity.write(toFile: identityURL)
    XCTAssertEqual(try StackController.identityExport(identity), try Data(contentsOf: identityURL))
  }

  func testAnImportReplacesTheIdentityAtTheNextStart() throws {
    try Identity().write(toFile: identityURL)
    try Data([1, 2, 3]).write(to: ratchetsURL)
    let imported = Identity()
    let hash = try StackController.stageIdentityImport(
      try StackController.identityExport(imported), storage: storage)
    XCTAssertEqual(hash, imported.hash)

    StackController.applyStagedIdentity(storage: storage)

    XCTAssertEqual(try Identity.read(fromFile: identityURL).hash, imported.hash)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: ratchetsURL.path),
      "the old identity's ratchets would be loaded into the new one")
    let reticulum = Reticulum(configuration: .init(storagePath: storage))
    XCTAssertEqual(try reticulum.loadOrCreateIdentity().hash, imported.hash)
  }

  func testNothingStagedLeavesTheIdentityAlone() throws {
    let identity = Identity()
    try identity.write(toFile: identityURL)
    try Data([1, 2, 3]).write(to: ratchetsURL)
    StackController.applyStagedIdentity(storage: storage)
    XCTAssertEqual(try Identity.read(fromFile: identityURL).hash, identity.hash)
    XCTAssertTrue(FileManager.default.fileExists(atPath: ratchetsURL.path))
  }

  func testBytesThatAreNoIdentityAreRefusedAndStageNothing() throws {
    let identity = Identity()
    try identity.write(toFile: identityURL)
    XCTAssertThrowsError(
      try StackController.stageIdentityImport(Data("not a key".utf8), storage: storage))
    StackController.applyStagedIdentity(storage: storage)
    XCTAssertEqual(try Identity.read(fromFile: identityURL).hash, identity.hash)
  }
}
