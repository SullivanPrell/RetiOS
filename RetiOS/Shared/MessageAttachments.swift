//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation
import ImageIO
import LXMF
import ReticulumSwift
import UniformTypeIdentifiers

/// Renderable view of the LXMF `fields` carried by an inbound message.
///
/// LXMF messages can carry structured attachments alongside their text, keyed
/// by the `Field` IDs (mirrors `LXMF/LXMF.py`). Until the C1 fix, inbound
/// `fields` were dropped on `unpack`; now they survive, so RetiOS can surface
/// them. They are decoded lazily from the stored packed bytes rather than holding
/// a second copy of the (loosely typed) `[Int: Any]` dictionary in SwiftData.
///
/// Field value shapes (after `LXMessage.unpack`, see `decodeFieldValue`):
///   - `FIELD_IMAGE`            (0x06): `[image_type, image_bytes]`
///   - `FIELD_FILE_ATTACHMENTS` (0x05): `[[file_name, file_bytes], …]`
///   - `FIELD_AUDIO`            (0x07): `[audio_mode, audio_bytes]`
///   - `FIELD_TELEMETRY`        (0x02): msgpacked telemetry blob (opaque here)
struct MessageAttachments: Codable, Equatable {
  struct ImageAttachment: Codable, Equatable {
    let type: String
    let data: Data
  }
  struct FileAttachment: Codable, Equatable {
    let name: String
    let data: Data
  }
  struct AudioAttachment: Codable, Equatable {
    let mode: Int
    let data: Data
  }

  var image: ImageAttachment?
  var files: [FileAttachment] = []
  var audio: AudioAttachment?
  /// Size in bytes of a telemetry blob, if present (the
  /// Sideband-specific telemetry payload is acknowledged, not parsed).
  var telemetryBytes: Int?

  /// True when the message carried nothing beyond text this view can display.
  var isEmpty: Bool {
    image == nil && files.isEmpty && audio == nil && telemetryBytes == nil
  }

  /// The largest transfer a recipient accepts by default: Python's `DELIVERY_LIMIT` of 1000 KB
  /// (`LXMRouter.py:73`), which it compares in bytes as `limit*1000` (`LXMRouter.py:2319`).
  static let deliveryLimit = 1000 * 1000

  /// Whether the image and files alone pass the recipient's default limit.
  var exceedsDeliveryLimit: Bool {
    (image?.data.count ?? 0) + files.reduce(0) { $0 + $1.data.count } > Self.deliveryLimit
  }

  /// The LXMF fields that carry the image and files of an outbound message.
  ///
  /// Names and image types pack as msgpack `str`, as Python peers write them; `LXMessage` packs a
  /// Swift `String` as `bin`. Audio and telemetry aren't sent.
  var fields: [Int: Any] {
    var fields: [Int: Any] = [:]
    if let image {
      fields[Int(Field.image.rawValue)] = [MsgPack.Value.string(image.type), image.data] as [Any]
    }
    if !files.isEmpty {
      fields[Int(Field.fileAttachments.rawValue)] =
        files.map {
          [MsgPack.Value.string($0.name), $0.data] as [Any]
        } as [Any]
    }
    return fields
  }

  /// Decode the attachments from a message's raw packed bytes.
  ///
  /// Returns `nil`
  /// when the bytes can't be unpacked or carry no recognized attachment.
  static func decode(from packed: Data) -> MessageAttachments? {
    guard let msg = try? LXMessage.unpack(packed) else { return nil }
    let fields = msg.fields
    guard !fields.isEmpty else { return nil }

    var result = MessageAttachments()

    // FIELD_IMAGE: [type, bytes]
    if let raw = fields[Int(Field.image.rawValue)], case let pair as [Any] = raw,
      pair.count >= 2, let data = asData(pair[1])
    {
      result.image = ImageAttachment(type: asString(pair[0]) ?? "image", data: data)
    }

    // FIELD_FILE_ATTACHMENTS: [[name, bytes], …]
    if let raw = fields[Int(Field.fileAttachments.rawValue)], case let list as [Any] = raw {
      for entry in list {
        guard case let pair as [Any] = entry, pair.count >= 2,
          let data = asData(pair[1])
        else { continue }
        let name = asString(pair[0]) ?? "attachment"
        result.files.append(FileAttachment(name: name, data: data))
      }
    }

    // FIELD_AUDIO: [mode, bytes]
    if let raw = fields[Int(Field.audio.rawValue)], case let pair as [Any] = raw,
      pair.count >= 2, let data = asData(pair[1])
    {
      result.audio = AudioAttachment(mode: asInt(pair[0]) ?? 0, data: data)
    }

    // FIELD_TELEMETRY: opaque blob—record its presence/size only.
    if let raw = fields[Int(Field.telemetry.rawValue)], let data = asData(raw) {
      result.telemetryBytes = data.count
    }

    return result.isEmpty ? nil : result
  }

  // MARK: - Loose value coercion
  //
  // Field values come back as `Data` (msgpack bin), `String` (msgpack str),
  // or `Int`. Different senders pack names/types as either str or bin, so both
  // are accepted throughout.

  private static func asData(_ v: Any) -> Data? {
    if let d = v as? Data { return d }
    if let s = v as? String { return s.data(using: .utf8) }
    return nil
  }

  private static func asString(_ v: Any) -> String? {
    if let s = v as? String { return s }
    if let d = v as? Data { return String(data: d, encoding: .utf8) }
    return nil
  }

  private static func asInt(_ v: Any) -> Int? {
    if let i = v as? Int { return i }
    if let u = v as? UInt64 { return Int(exactly: u) }
    return nil
  }
}

extension MessageAttachments.ImageAttachment {
  /// The longest side, in pixels, of an image a message sends.
  static let maxPixelSize = 1280

  /// A JPEG of a picked image, scaled down to `maxPixelSize` with its orientation applied, or
  /// `nil` when the bytes aren't an image.
  init?(picked data: Data) {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Self.maxPixelSize,
    ]
    let jpeg = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let destination = CGImageDestinationCreateWithData(
        jpeg, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    self.init(type: "jpg", data: jpeg as Data)
  }
}
