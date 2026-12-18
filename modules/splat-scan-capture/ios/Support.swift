import ARKit
import AVFoundation
import Foundation
import UIKit

// MARK: - Filesystem helpers

enum FileSystemHelper {
  static var documentsURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  static var capturesRoot: URL {
    documentsURL.appendingPathComponent("Captures", isDirectory: true)
  }

  static func ensureCapturesRoot() throws {
    if !FileManager.default.fileExists(atPath: capturesRoot.path) {
      try FileManager.default.createDirectory(at: capturesRoot, withIntermediateDirectories: true)
    }
  }

  static func freeDiskSpace() -> (free: Int64, total: Int64) {
    do {
      let values = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      let free = (values[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
      let total = (values[.systemSize] as? NSNumber)?.int64Value ?? 0
      return (free, total)
    } catch {
      return (0, 0)
    }
  }

  static func directorySize(_ url: URL) -> Int64 {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
            values.isRegularFile ?? false else { continue }
      total += Int64(values.fileSize ?? 0)
    }
    return total
  }

  static func makeSessionDirectory(name: String) throws -> (id: String, url: URL) {
    try ensureCapturesRoot()
    let id = SessionStore.newId()
    let dir = capturesRoot.appendingPathComponent("Capture_\(id)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (id, dir)
  }
}

// MARK: - Camera permission

enum AVCaptureHelper {
  static func requestCameraPermission(_ completion: @escaping (Bool) -> Void) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      completion(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async { completion(granted) }
      }
    default:
      completion(false)
    }
  }
}

// MARK: - Device facts

enum DeviceFacts {
  static var model: String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let mirror = Mirror(reflecting: systemInfo.machine)
    return mirror.children.reduce(into: "") { result, element in
      guard let value = element.value as? Int8, value != 0 else { return }
      result += String(UnicodeScalar(UInt8(value)))
    }
  }

  static var humanModel: String {
    // map known identifiers; fall back to the raw machine id
    let map: [String: String] = [
      "iPhone14,2": "iPhone 14 Pro",
      "iPhone14,3": "iPhone 14 Pro Max",
      "iPhone14,4": "iPhone 14 Plus",
      "iPhone14,5": "iPhone 14",
      "iPhone14,7": "iPhone 13",
      "iPhone14,8": "iPhone 13 Pro Max",
      "iPhone14,6": "iPhone 13 mini",
      "iPhone15,2": "iPhone 14 Pro", // not used, kept for safety
      "iPhone15,3": "iPhone 15 Pro Max",
      "iPhone15,4": "iPhone 15",
      "iPhone15,5": "iPhone 15 Plus",
      "iPhone16,1": "iPhone 15 Pro",
      "iPhone16,2": "iPhone 15 Pro Max",
    ]
    let raw = model
    if raw.hasPrefix("iPhone") { return map[raw] ?? raw.replacingOccurrences(of: ",", with: "") }
    return raw
  }

  static func snapshot() -> [String: Any] {
    var hasLidar = false
    if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { hasLidar = true }
    let uw = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInUltraWideCamera], mediaType: .video, position: .back
    ).devices.first
    return [
      "model": DeviceFacts.model,
      "humanModel": DeviceFacts.humanModel,
      "iosVersion": UIDevice.current.systemVersion,
      "sceneDepth": hasLidar,
      "hasUltraWide": uw != nil,
    ]
  }
}

// MARK: - Binary writers (little endian)

enum BinaryWriter {
  static func uint16LE(_ v: UInt16, into data: inout Data) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
  }

  static func uint32LE(_ v: UInt32, into data: inout Data) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
    data.append(UInt8((v >> 16) & 0xFF))
    data.append(UInt8((v >> 24) & 0xFF))
  }

  static func uint64LE(_ v: UInt64, into data: inout Data) {
    for shift in stride(from: 0, to: 64, by: 8) {
      data.append(UInt8((v >> UInt64(shift)) & 0xFF))
    }
  }
}

// MARK: - CRC32 (for the ZIP writer)

enum CRC32 {
  static let table: [UInt32] = {
    (0..<256).map { i -> UInt32 in
      var c = UInt32(i)
      for _ in 0..<8 {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
      }
      return c
    }
  }()

  static func update(_ crc: UInt32, with bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
    var c = crc
    for b in bytes {
      c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
    }
    return c
  }

  static func of(data: Data) -> UInt32 {
    var c: UInt32 = 0xFFFFFFFF
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let buf = raw.bindMemory(to: UInt8.self)
      c = update(c, with: buf)
    }
    return c ^ 0xFFFFFFFF
  }
}

// MARK: - Small JSON helpers

enum JsonFile {
  static func read(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  static func write(_ object: Any, to url: URL, pretty: Bool = true) throws {
    let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : []
    let data = try JSONSerialization.data(withJSONObject: object, options: options)
    try data.write(to: url, options: .atomic)
  }
}
