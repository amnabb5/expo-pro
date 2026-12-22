import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// End-of-export validation: every image has a pose, no NaN anywhere,
/// sane scale, depth/PLY consistency. Returns a pass/fail report.
final class ExportValidator {
  let sessionId: String

  init(sessionId: String) {
    self.sessionId = sessionId
  }

  var exportDir: URL {
    FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(sessionId)", isDirectory: true)
      .appendingPathComponent("export", isDirectory: true)
  }

  var sessionDir: URL {
    FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(sessionId)", isDirectory: true)
  }

  struct Check {
    var name: String
    var pass: Bool
    var detail: String
  }

  func validate() throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: exportDir.path) else {
      throw NSError(domain: "SplatScan", code: 400,
                    userInfo: [NSLocalizedDescriptionKey: "No export found. Run Analyze first."])
    }

    var checks: [Check] = []
    var warnings: [String] = []

    // ---- transforms.json ----
    guard let tsJson = JsonFile.read(exportDir.appendingPathComponent("transforms.json")) else {
      checks.append(Check(name: "transforms.json", pass: false, detail: "missing or unreadable"))
      return report(checks: checks, warnings: warnings)
    }
    checks.append(Check(name: "transforms.json", pass: true, detail: "parsed"))

    guard let frames = tsJson["frames"] as? [[String: Any]], !frames.isEmpty else {
      checks.append(Check(name: "frames", pass: false, detail: "no frames in transforms.json"))
      return report(checks: checks, warnings: warnings)
    }

    // ---- every image has a pose, every pose has an image ----
    let imagesDir = exportDir.appendingPathComponent("images")
    let imageFiles = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path))?
      .filter { $0.hasSuffix(".jpg") }.sorted() ?? []
    var poseOk = true
    var missingImages = 0
    var nanPoses = 0
    for f in frames {
      let path = f["file_path"] as? String ?? ""
      let file = (path as NSString).lastPathComponent
      if !FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(file).path) {
        missingImages += 1
        poseOk = false
      }
      guard let m = f["transform_matrix"] as? [[Double]], m.count == 4, m.allSatisfy({ $0.count == 4 }) else {
        poseOk = false
        continue
      }
      if m.contains(where: { row in row.contains(where: { $0.isNaN || $0.isInfinite }) }) {
        nanPoses += 1
        poseOk = false
      }
    }
    if imageFiles.count != frames.count {
      poseOk = false
      warnings.append("images/ has \(imageFiles.count) files but transforms.json lists \(frames.count).")
    }
    checks.append(Check(
      name: "image/pose pairing",
      pass: poseOk && missingImages == 0 && nanPoses == 0,
      detail: "\(frames.count) frames, \(imageFiles.count) images on disk" +
        (missingImages > 0 ? ", \(missingImages) missing files" : "") +
        (nanPoses > 0 ? ", \(nanPoses) NaN/Inf poses" : "")
    ))

    // ---- depth consistency ----
    let depthsDir = exportDir.appendingPathComponent("depths")
    let depthFiles = (try? FileManager.default.contentsOfDirectory(atPath: depthsDir.path))?
      .filter { $0.hasSuffix(".png") }.sorted() ?? []
    let framesWithDepth = frames.filter { ($0["depth_file_path"] as? String) != nil }.count
    let depthConsistent = depthFiles.count == framesWithDepth
    checks.append(Check(
      name: "depth maps",
      pass: depthConsistent,
      detail: "\(framesWithDepth) frames with depth_file_path, \(depthFiles.count) PNGs in depths/" +
        (depthConsistent ? "" : " - mismatch") +
        ((tsJson["depth_unit_scale_factor"] as? Double) == 0.001 ? " (16-bit PNG, mm)" : "")
    ))

    // ---- camera scale sanity ----
    var positions: [SIMD3<Double>] = []
    for f in frames {
      if let m = f["transform_matrix"] as? [[Double]], m.count == 4 {
        positions.append(SIMD3<Double>(m[0][3], m[1][3], m[2][3]))
      }
    }
    var span = 0.0
    var minSep = Double.infinity
    if positions.count > 1 {
      for a in positions {
        for b in positions {
          let d = Double(simd_length(a - b))
          span = max(span, d)
          if a != b { minSep = min(minSep, d) }
        }
      }
    }
    let scaleOk = span >= 0.3 && span < 200.0 && (minSep > 0.01 || positions.count < 2)
    checks.append(Check(
      name: "scale sanity",
      pass: scaleOk,
      detail: String(format: "camera span %.2f m, min camera separation %.3f m", span, minSep.isFinite ? minSep : 0)
    ))
    if !scaleOk {
      warnings.append("Unusual camera span (\(String(format: "%.2f", span)) m). Capture more parallax or verify tracking.")
    }

    // ---- COLMAP files ----
    let colmapDir = exportDir.appendingPathComponent("sparse/0")
    let colmapImages = try? String(contentsOf: colmapDir.appendingPathComponent("images.txt"), encoding: .utf8)
    let colmapCameras = try? String(contentsOf: colmapDir.appendingPathComponent("cameras.txt"), encoding: .utf8)
    let imgLines = (colmapImages ?? "").split(separator: "\n").filter {
      !$0.isEmpty && !$0.hasPrefix("#") && $0.split(separator: " ").count >= 10
    }
    var quatOk = true
    for line in imgLines {
      let parts = line.split(separator: " ").map(String.init)
      guard parts.count >= 8,
            let qw = Double(parts[1]), let qx = Double(parts[2]), let qy = Double(parts[3]), let qz = Double(parts[4]) else {
        quatOk = false
        continue
      }
      let norm = sqrt(qw * qw + qx * qx + qy * qy + qz * qz)
      if abs(norm - 1.0) > 0.01 || [qw, qx, qy, qz, Double(parts[5]) ?? .nan, Double(parts[6]) ?? .nan, Double(parts[7]) ?? .nan]
        .contains(where: { $0.isNaN || $0.isInfinite }) {
        quatOk = false
      }
    }
    checks.append(Check(
      name: "COLMAP images.txt",
      pass: quatOk && imgLines.count == frames.count,
      detail: "\(imgLines.count) camera lines for \(frames.count) frames, quaternions \(quatOk ? "unit" : "invalid")"
    ))
    let camOk = (colmapCameras ?? "").contains("PINHOLE")
    checks.append(Check(name: "COLMAP cameras.txt", pass: camOk,
                        detail: camOk ? "PINHOLE camera present" : "missing"))

    // ---- point cloud ----
    let plyURL = exportDir.appendingPathComponent("pointcloud.ply")
    var plyPass = false
    var plyCount = 0
    if let plyHead = try? String(contentsOf: plyURL, encoding: .utf8).prefix(512) {
      for line in plyHead.split(separator: "\n") {
        if line.hasPrefix("element vertex") {
          plyCount = Int(line.split(separator: " ").last ?? "0") ?? 0
        }
        if line.hasPrefix("end_header") { plyPass = true }
      }
      let attrs = try? FileManager.default.attributesOfItem(atPath: plyURL.path)
      let plySize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
      let expected = Int64(plyCount) * 15 + 200
      plyPass = plyPass && plyCount > 100 && plySize >= expected
    }
    checks.append(Check(name: "pointcloud.ply", pass: plyPass,
                        detail: "\(plyCount) points, binary little-endian" + (plyPass ? "" : " - check failed")))

    // ---- video + metadata ----
    let videoOk = FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("video.mp4").path)
    checks.append(Check(name: "original video.mp4", pass: videoOk, detail: videoOk ? "present" : "missing"))
    let metaOk = FileManager.default.fileExists(atPath: exportDir.appendingPathComponent("metadata.json").path)
    checks.append(Check(name: "metadata.json", pass: metaOk, detail: metaOk ? "present" : "missing"))

    // ---- warnings that are informational ----
    warnings.append("Lens distortion: ARKit does not expose distortion coefficients; PINHOLE is used. Wide-camera residual distortion is uncorrected.")
    warnings.append("Depth PNGs are in millimeters (depth_unit_scale_factor 0.001). Confidence maps are in depth_conf/ (0 low, 1 medium, 2 high).")

    let pass = checks.allSatisfy { $0.pass }
    SessionStore.shared.update(id: sessionId) { entry in
      entry["status"] = pass ? "validated" : "failed"
    }

    return report(checks: checks, warnings: warnings, pass: pass)
  }

  private func report(checks: [Check], warnings: [String], pass: Bool) -> [String: Any] {
    return [
      "pass": pass,
      "checks": checks.map { ["name": $0.name, "pass": $0.pass, "detail": $0.detail] },
      "warnings": warnings,
    ]
  }

  private func report(checks: [Check], warnings: [String]) -> [String: Any] {
    report(checks: checks, warnings: warnings, pass: false)
  }
}

/// Builds export.zip from the export folder (+ raw extras).
enum ExportZipper {
  static func buildZip(sessionId: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let dir = FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(sessionId)")
        let exportDir = dir.appendingPathComponent("export")
        guard FileManager.default.fileExists(atPath: exportDir.path) else {
          throw NSError(domain: "SplatScan", code: 500,
                        userInfo: [NSLocalizedDescriptionKey: "No export found. Run Analyze first."])
        }

        var files: [(URL, String)] = []
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: exportDir, includingPropertiesForKeys: nil)
        while let element = enumerator?.nextObject() as? URL {
          var isDir: ObjCBool = false
          fm.fileExists(atPath: element.path, isDirectory: &isDir)
          if isDir.boolValue { continue }
          let rel = element.path.replacingOccurrences(of: exportDir.path + "/", with: "")
          files.append((element, rel))
        }

        let extras: [(URL, String)] = [
          (dir.appendingPathComponent("video.mp4"), "video.mp4"),
          (dir.appendingPathComponent("capture_meta.json"), "capture_meta.json"),
          (dir.appendingPathComponent("poses.jsonl"), "poses_raw.jsonl"),
          (dir.appendingPathComponent("imu_poses.jsonl"), "imu_poses.jsonl"),
        ]
        for (u, n) in extras where fm.fileExists(atPath: u.path) {
          files.append((u, n))
        }

        guard !files.isEmpty else {
          throw NSError(domain: "SplatScan", code: 501,
                        userInfo: [NSLocalizedDescriptionKey: "Export folder is empty."])
        }

        // sort: dataset files first, then extras (deterministic order)
        files.sort { a, b in
          let rankA = rank(a.1)
          let rankB = rank(b.1)
          if rankA != rankB { return rankA < rankB }
          return a.1 < b.1
        }

        let zipURL = dir.appendingPathComponent("export.zip")
        try? fm.removeItem(at: zipURL)
        try ZipWriter.write(files: files, to: zipURL) { frac in
          SplatScanCaptureModule.progressSink?("zip", 0.9 + 0.1 * frac, "Zipping dataset")
        }

        let zipAttrs = try? fm.attributesOfItem(atPath: zipURL.path)
        let zipBytes = (zipAttrs?[.size] as? NSNumber)?.int64Value ?? 0
        let size = FileSystemHelper.directorySize(dir)
        SessionStore.shared.update(id: sessionId) { entry in
          entry["status"] = "zipped"
          entry["sizeBytes"] = size
          entry["zipBytes"] = zipBytes
        }
        completion(.success(["zipPath": zipURL.path, "zipBytes": zipBytes]))
      } catch {
        completion(.failure(error))
      }
    }
  }

  private static func rank(_ arcPath: String) -> Int {
    if arcPath == "transforms.json" { return 0 }
    if arcPath == "pointcloud.ply" { return 1 }
    if arcPath.hasPrefix("images/") { return 2 }
    if arcPath.hasPrefix("depths/") { return 3 }
    if arcPath.hasPrefix("depth_conf/") { return 4 }
    if arcPath.hasPrefix("sparse/") { return 5 }
    if arcPath == "metadata.json" { return 6 }
    if arcPath == "video.mp4" { return 7 }
    return 8
  }
}
