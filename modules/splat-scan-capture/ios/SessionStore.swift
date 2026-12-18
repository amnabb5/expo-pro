import Foundation

/// Tracks capture sessions in `Documents/Captures/index.json`.
/// The native side is the single source of truth; JS only reads lists.
final class SessionStore {
  static let shared = SessionStore()

  private let indexURL: URL
  private let queue = DispatchQueue(label: "splatscan.sessionstore")
  private var index: [[String: Any]]

  private init() {
    indexURL = FileSystemHelper.capturesRoot.appendingPathComponent("index.json")
    if let raw = JsonFile.read(indexURL), let list = raw["sessions"] as? [[String: Any]] {
      index = list
    } else {
      index = []
    }
  }

  static func newId() -> String {
    let chars = "abcdefghijklmnopqrstuvwxyz0123456789"
    let suffix = String((0..<6).map { _ in chars.randomElement()! })
    let stamp = Int(Date().timeIntervalSince1970)
    return "\(stamp)_\(suffix)"
  }

  func save() {
    let copy = index
    try? JsonFile.write(["sessions": copy], to: indexURL)
  }

  func upsert(_ entry: [String: Any]) {
    queue.sync {
      let id = entry["id"] as? String
      if let pos = index.firstIndex(where: { ($0["id"] as? String) == id }) {
        index[pos] = entry
      } else {
        index.insert(entry, at: 0)
      }
      save()
    }
  }

  func entry(id: String) -> [String: Any]? {
    queue.sync {
      index.first(where: { ($0["id"] as? String) == id })
    }
  }

  func update(id: String, _ mutate: (inout [String: Any]) -> Void) {
    queue.sync {
      guard let pos = index.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
      var entry = index[pos]
      mutate(&entry)
      index[pos] = entry
      save()
    }
  }

  func remove(id: String) {
    queue.sync {
      index.removeAll { ($0["id"] as? String) == id }
      save()
    }
  }

  func list(_ completion: @escaping ([[String: Any]]) -> Void) {
    queue.async {
      // refresh sizes cheaply
      var copy = self.index
      for i in copy.indices {
        guard let id = copy[i]["id"] as? String else { continue }
        let dir = FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(id)")
        if FileManager.default.fileExists(atPath: dir.path) {
          copy[i]["sizeBytes"] = FileSystemHelper.directorySize(dir)
        }
      }
      self.index = copy
      self.save()
      completion(copy)
    }
  }

  func rename(id: String, name: String) throws -> [String: Any] {
    guard let entry = entry(id: id) else {
      throw NSError(domain: "SplatScan", code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Capture not found: \(id)"])
    }
    var updated = entry
    updated["name"] = name
    upsert(updated)
    return updated
  }

  func delete(id: String) throws {
    let dir = FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(id)")
    if FileManager.default.fileExists(atPath: dir.path) {
      try FileManager.default.removeItem(at: dir)
    }
    remove(id: id)
  }
}
