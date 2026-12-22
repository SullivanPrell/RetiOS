//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import CoreGraphics
import ImageIO
import LXMF
import ReticulumSwift
import UniformTypeIdentifiers
import XCTest

@testable import RetiOS

/// Images and files a sent message carries in its LXMF fields.
final class OutboundAttachmentsTests: XCTestCase {
  private func packed(_ attachments: MessageAttachments) throws -> Data {
    let source = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf",
      aspects: ["delivery"])
    let destination = try Destination(
      identity: Identity(), direction: .in, kind: .single, appName: "lxmf",
      aspects: ["delivery"])
    let message = LXMessage(
      destination: destination, source: source, content: "see attached",
      fields: attachments.fields)
    try message.pack()
    return try XCTUnwrap(message.packed)
  }

  private let sample = MessageAttachments(
    image: .init(type: "jpg", data: Data([0xFF, 0xD8, 1, 2, 3])),
    files: [
      .init(name: "notes.txt", data: Data("hello".utf8)), .init(name: "b.bin", data: Data([9])),
    ])

  func testAnImageAndFilesSurviveAPackedMessage() throws {
    let decoded = try XCTUnwrap(MessageAttachments.decode(from: try packed(sample)))
    XCTAssertEqual(decoded.image, sample.image)
    XCTAssertEqual(decoded.files, sample.files)
  }

  /// Python peers pack names and image types as `str` (MeshChatX `meshchat.py:10979-10991`), and
  /// Sideband writes the name into a path, so they must not arrive as `bytes`.
  func testNamesAndTypesPackAsStrings() throws {
    let fields = try LXMessage.unpack(try packed(sample)).fields
    let image = try XCTUnwrap(fields[Int(Field.image.rawValue)] as? [Any])
    XCTAssertEqual(image.first as? String, "jpg")
    let files = try XCTUnwrap(fields[Int(Field.fileAttachments.rawValue)] as? [Any])
    let first = try XCTUnwrap(files.first as? [Any])
    XCTAssertEqual(first.first as? String, "notes.txt")
  }

  func testNoAttachmentsMeansNoFields() {
    XCTAssertTrue(MessageAttachments().fields.isEmpty)
  }

  func testAPickedImageIsDownscaledToJPEG() throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
    let png = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let image = try XCTUnwrap(MessageAttachments.ImageAttachment(picked: png as Data))
    XCTAssertEqual(image.type, "jpg")
    let source = try XCTUnwrap(CGImageSourceCreateWithData(image.data as CFData, nil))
    XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
    let properties = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1280)
    XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 853)
  }

  func testBytesThatAreNoImageAreRefused() {
    XCTAssertNil(MessageAttachments.ImageAttachment(picked: Data("not an image".utf8)))
  }

  /// A recipient refuses a transfer over its `delivery_per_transfer_limit`, 1000 KB by default
  /// (`LXMRouter.py:73`, `:2319`).
  func testAttachmentsOverTheDeliveryLimitAreFlagged() {
    let limit = MessageAttachments.deliveryLimit
    XCTAssertEqual(limit, 1_000_000)
    XCTAssertFalse(
      MessageAttachments(files: [.init(name: "a", data: Data(count: limit - 10_000))])
        .exceedsDeliveryLimit)
    XCTAssertTrue(
      MessageAttachments(
        image: .init(type: "jpg", data: Data(count: 600_000)),
        files: [.init(name: "a", data: Data(count: 400_001))]
      ).exceedsDeliveryLimit)
  }

  func testASendRequestCarriesItsAttachmentsToTheBackgroundNode() throws {
    let request = BackgroundMessaging.Request.send(
      destination: Data([1]), title: "", content: "x", attachments: sample)
    let data = try JSONEncoder().encode(request)
    XCTAssertEqual(try JSONDecoder().decode(BackgroundMessaging.Request.self, from: data), request)
  }

  /// A send the background node fails or never answers leaves only the app's bubble, which a
  /// resend reads the attachments from.
  @MainActor
  func testABubbleWaitingOnTheBackgroundNodeHoldsItsAttachments() throws {
    let bubble = try StackController.pendingMessage(
      content: "see attached", title: "", attachments: sample, from: Identity(), to: Identity())
    XCTAssertTrue(bubble.hasAttachments)
    let decoded = bubble.packedMessage.flatMap(MessageAttachments.decode(from:))
    XCTAssertEqual(decoded?.image, sample.image)
    XCTAssertEqual(decoded?.files, sample.files)
  }
}
