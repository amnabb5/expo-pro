import Foundation
import ImageIO
import AVFoundation
import CoreGraphics
import UniformTypeIdentifiers
import simd

/// Picks export frames by parallax (camera translation / view rotation) and
/// image quality, never by fixed time steps.
enum FrameSelector {
  struct Params {
    var minBaselineM: Double = 0.10
    var minRotationDeg: Double = 4.0
    var maxImages: Int = 120
  }

  struct Result {
    var kept: [PoseRecord]
    var rejectedBlur = 0
    var rejectedDark = 0
    var rejectedTracking = 0
    var spanM = 0.0
    var warnings: [String] = []
  }

  static func select(poses: [PoseRecord], params: Params) -> Result {
    var res = Result(kept: [])

    guard !poses.isEmpty else {
      res.warnings.append("No poses recorded")
      return res
    }

    // quality statistics over tracked frames
    let tracked = poses.filter { $0.trk == "normal" }
    let medianSharp = Geometry.median(tracked.map { $0.sharp })
    let blurFloor = max(0.05, medianSharp * 0.40)
    let darkFloor = 0.05
    let brightCeil = 0.97

    var eligible: [PoseRecord] = []
    for p in poses {
      if p.trk != "normal" { res.rejectedTracking += 1; continue }
      if p.sharp < blurFloor { res.rejectedBlur += 1; continue }
      if p.bright < darkFloor || p.bright > brightCeil { res.rejectedDark += 1; continue }
      eligible.append(p)
    }

    guard !eligible.isEmpty else {
      res.warnings.append("All frames were rejected (tracking, blur or exposure). Capture again with slower motion and better light.")
      return res
    }

    // greedy parallax walk
    var kept: [PoseRecord] = [eligible[0]]
    var last = eligible[0]
    for p in eligible.dropFirst() {
      let d = simd_length(p.position - last.position)
      let f1 = last.forward
      let f2 = p.forward
      let dot = max(-1.0, min(1.0, simd_dot(f1, f2)))
      let angleDeg = Double(acos(dot)) * 180.0 / .pi
      if d >= Float(params.minBaselineM) || angleDeg >= params.minRotationDeg {
        kept.append(p)
        last = p
      }
    }

    // always keep the final eligible frame
    if let lastEl = eligible.last, let lastKept = kept.last, lastKept.index != lastEl.index {
      kept.append(lastEl)
    }

    // cap to maxImages by even decimation (never removes first/last)
    if kept.count > params.maxImages {
      var decimated: [PoseRecord] = [kept[0]]
      let stride = Double(kept.count - 1) / Double(params.maxImages - 1)
      for i in 1..<(params.maxImages - 1) {
        decimated.append(kept[Int(round(Double(i) * stride))])
      }
      decimated.append(kept[kept.count - 1])
      res.warnings.append("Selected \(kept.count) frames, capped to \(params.maxImages) by even decimation.")
      kept = decimated
    }

    // coverage span (bounding box diagonal of camera positions)
    if kept.count > 1 {
      var mn = kept[0].position
      var mx = kept[0].position
      for p in kept {
        mn = simd_min(mn, p.position)
        mx = simd_max(mx, p.position)
      }
      res.spanM = Double(simd_length(mx - mn))
    }
    if res.spanM < 0.3 {
      res.warnings.append("Camera moved very little (\(String(format: "%.2f", res.spanM)) m). Results improve with more parallax.")
    }

    res.kept = kept
    return res
  }
}

/// Builds the full training dataset from a capture session.
final class Exporter {
  enum ExportError: Error, LocalizedError {
    case sessionNotFound
    case noVideo
    case noPoses
    case interruptedCapture

    var errorDescription: String? {
      switch self {
      case .sessionNotFound: return "Capture session not found."
      case .noVideo: return "video.mp4 is missing; the capture recorded no video."
      case .noPoses: return "poses.jsonl is missing."
      case .interruptedCapture: return "Capture was interrupted; dataset not analyzed."
      }
    }
  }

  let sessionId: String
  private var params = FrameSelector.Params()
  private var jpegQuality = 0.9
  private var exportDepth = true
  private var maxPoints = 350_000

  private var progress: (String, Double, String) -> Void = { _, _, _ in }

  init(sessionId: String, options: AnalyzeOptions) {
    self.sessionId = sessionId
    if let v = options.minBaselineM { params.minBaselineM = v }
    if let v = options.minRotationDeg { params.minRotationDeg = v }
    if let v = options.maxImages { params.maxImages = max(8, min(600, v)) }
    if let v = options.jpegQuality { jpegQuality = max(0.5, min(0.98, v)) }
    if let v = options.exportDepth { exportDepth = v }
    if let v = options.maxPoints { maxPoints = max(10_000, min(2_000_000, v)) }
  }

  var sessionDir: URL {
    FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(sessionId)", isDirectory: true)
  }
  var exportDir: URL { sessionDir.appendingPathComponent("export", isDirectory: true) }

  func run(_ progress: @escaping (String, Double, String) -> Void,
           completion: @escaping (Result<[String: Any], Error>) -> Void) {
    self.progress = progress
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let stats = try self.execute()
        completion(.success(stats))
      } catch {
        completion(.failure(error))
      }
    }
  }

  // MARK: pipeline

  private func execute() throws -> [String: Any] {
    let fm = FileManager.default
    guard fm.fileExists(atPath: sessionDir.path) else { throw ExportError.sessionNotFound }
    let meta = JsonFile.read(sessionDir.appendingPathComponent("capture_meta.json")) ?? [:]
    if (meta["interrupted"] as? Bool) == true {
      // interrupted captures are still exportable; warn rather than fail
    }

    progress("select", 0.0, "Loading poses")
    let poses = try PoseFile.load(sessionDir.appendingPathComponent("poses.jsonl"))
    guard !poses.isEmpty else { throw ExportError.noPoses }

    let videoURL = sessionDir.appendingPathComponent("video.mp4")
    guard fm.fileExists(atPath: videoURL.path) else { throw ExportError.noVideo }

    // fresh export dir
    if fm.fileExists(atPath: exportDir.path) {
      try fm.removeItem(at: exportDir)
    }
    try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
    for sub in ["images", "depths", "depth_conf", "sparse/0"] {
      try fm.createDirectory(at: exportDir.appendingPathComponent(sub), withIntermediateDirectories: true)
    }

    let selection = FrameSelector.select(poses: poses, params: params)
    guard !selection.kept.isEmpty else {
      throw NSError(domain: "SplatScan", code: 200,
                    userInfo: [NSLocalizedDescriptionKey: selection.warnings.joined(separator: " ")])
    }

    // AVAssetWriter starts video.mp4 at t=0 even though ARFrame.timestamp is
    // monotonic system uptime (thousands of seconds). Subtract videoStartTs so
    // every pose decodes its real matching video frame instead of clamping to the end.
    let videoStartTs = (meta["first_frame_ts"] as? Double) ?? poses[0].ts

    // decode video frames at exact timestamps
    progress("images", 0.1, "Decoding \(selection.kept.count) frames from video")
    let asset = AVURLAsset(url: videoURL)
    let duration = CMTimeGetSeconds(asset.duration)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = false
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero

    // depth timestamp index: depth file index -> timestamp
    var depthTs: [Int: Double] = [:]
    for p in poses where p.depthIndex >= 0 { depthTs[p.depthIndex] = p.ts }

    var imagesDir = exportDir.appendingPathComponent("images")
    let depthsDir = exportDir.appendingPathComponent("depths")
    let confDir = exportDir.appendingPathComponent("depth_conf")

    var keptPoses: [PoseRecord] = []
    var depthUsed = 0
    var depthMissing = 0
    let total = selection.kept.count

    for (i, pose) in selection.kept.enumerated() {
      // exact video frame (relative to video start, not raw system uptime)
      let t = min(max(pose.ts - videoStartTs, 0), max(duration - 0.002, 0))
      let cgImage = try generator.copyCGImage(
        at: CMTime(seconds: t, preferredTimescale: 10_000), actualTime: nil
      )
      let name = String(format: "%04d.jpg", i)
      try writeJPEG(cgImage, to: imagesDir.appendingPathComponent(name), quality: jpegQuality)

      var poseOut = pose
      poseOut.exportDepthIndex = -1
      if exportDepth {
        // nearest recorded depth within 66 ms
        var bestDi = -1
        var bestDt = 0.066
        for (di, ts) in depthTs {
          let dt = abs(ts - pose.ts)
          if dt < bestDt { bestDt = dt; bestDi = di }
        }
        if bestDi >= 0 {
          let binURL = sessionDir.appendingPathComponent("depth")
            .appendingPathComponent(String(format: "%06d.bin", bestDi))
          if let data = try? Data(contentsOf: binURL),
             let (dw, dh) = Exporter.depthDims(from: data, expectedW: 256, expectedH: 192) {
            let mm = data.subdata(in: 0..<(dw * dh * 2))
            let conf = data.subdata(in: (dw * dh * 2)..<((dw * dh * 2) + dw * dh))
            let depthName = String(format: "%04d.png", i)
            try write16BitPNG(bytes: mm, width: dw, height: dh, to: depthsDir.appendingPathComponent(depthName))
            try write8BitPNG(bytes: conf, width: dw, height: dh, to: confDir.appendingPathComponent(depthName))
            poseOut.exportDepthIndex = i
            depthUsed += 1
          } else {
            depthMissing += 1
          }
        } else {
          depthMissing += 1
        }
      }
      keptPoses.append(poseOut)
      progress("images", 0.1 + 0.5 * Double(i + 1) / Double(total),
               "Frame \(i + 1)/\(total)")
    }

    // point cloud from LiDAR depth + video color
    progress("cloud", 0.62, "Building LiDAR point cloud")
    var cloudPoints: [(SIMD3<Float>, (UInt8, UInt8, UInt8))] = []
    if exportDepth {
      cloudPoints = try buildCloud(keptPoses: keptPoses, generator: generator,
                                   duration: duration, videoStartTs: videoStartTs)
    }

    progress("cloud", 0.7, "Writing pointcloud.ply (\(cloudPoints.count) points)")
    try writePLY(points: cloudPoints, to: exportDir.appendingPathComponent("pointcloud.ply"))

    progress("colmap", 0.76, "Writing transforms.json + COLMAP")
    try writeTransforms(keptPoses: keptPoses, selection: selection)
    try writeColmap(keptPoses: keptPoses, cloudPoints: cloudPoints)

    progress("colmap", 0.86, "Writing metadata.json")
    try writeMetadata(meta: meta, selection: selection, keptPoses: keptPoses,
                      depthUsed: depthUsed, depthMissing: depthMissing,
                      pointCount: cloudPoints.count)

    // session updates
    SessionStore.shared.update(id: sessionId) { entry in
      entry["keptImages"] = keptPoses.count
      entry["pointCount"] = cloudPoints.count
      entry["status"] = "analyzed"
    }

    // collect warnings
    var warnings = selection.warnings
    if (meta["interrupted"] as? Bool) == true {
      warnings.append("Capture ended because of an interruption (call, app switch). Check coverage before training.")
    }
    if depthMissing > 0 && exportDepth {
      warnings.append("\(depthMissing) selected frames have no LiDAR depth within 66 ms.")
    }

    return [
      "keptImages": keptPoses.count,
      "depthImages": depthUsed,
      "points": cloudPoints.count,
      "coverageSpanM": selection.spanM,
      "imageW": keptPoses.first?.w ?? 0,
      "imageH": keptPoses.first?.h ?? 0,
      "warnings": warnings,
    ]
  }

  // MARK: writers

  private func writeJPEG(_ image: CGImage, to url: URL, quality: Double) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
      throw NSError(domain: "SplatScan", code: 300,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot create JPEG: \(url.lastPathComponent)"])
    }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, image, opts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(domain: "SplatScan", code: 301,
                    userInfo: [NSLocalizedDescriptionKey: "JPEG encode failed: \(url.lastPathComponent)"])
    }
  }

  /// .bin = uint16 LE millimeters (W*H) followed by uint8 confidence (W*H)
  static func depthDims(from data: Data, expectedW: Int, expectedH: Int) -> (Int, Int)? {
    let px = expectedW * expectedH
    guard data.count >= px * 3 else { return nil }
    return (expectedW, expectedH)
  }

  private func write16BitPNG(bytes: Data, width: Int, height: Int, to url: URL) throws {
    let cs = CGColorSpaceCreateDeviceGray()
    guard let ctx = CGContext(
      data: nil, width: width, height: height,
      bitsPerComponent: 16, bytesPerRow: width * 2, space: cs,
      bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
    ) else {
      throw NSError(domain: "SplatScan", code: 310,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot allocate depth context"])
    }
    guard let dst = ctx.data else {
      throw NSError(domain: "SplatScan", code: 310,
                    userInfo: [NSLocalizedDescriptionKey: "Depth context has no backing memory"])
    }
    bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      if let base = raw.baseAddress {
        memcpy(dst, base, width * height * 2)
      }
    }
    guard let cg = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
      throw NSError(domain: "SplatScan", code: 311,
                    userInfo: [NSLocalizedDescriptionKey: "Depth PNG encode failed"])
    }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(domain: "SplatScan", code: 312,
                    userInfo: [NSLocalizedDescriptionKey: "Depth PNG finalize failed"])
    }
  }

  private func write8BitPNG(bytes: Data, width: Int, height: Int, to url: URL) throws {
    let cs = CGColorSpaceCreateDeviceGray()
    guard let ctx = CGContext(
      data: nil, width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: width, space: cs,
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
      throw NSError(domain: "SplatScan", code: 320,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot allocate confidence context"])
    }
    guard let dst = ctx.data else {
      throw NSError(domain: "SplatScan", code: 320,
                    userInfo: [NSLocalizedDescriptionKey: "Confidence context has no backing memory"])
    }
    bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      if let base = raw.baseAddress {
        memcpy(dst, base, width * height)
      }
    }
    guard let cg = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
      throw NSError(domain: "SplatScan", code: 321,
                    userInfo: [NSLocalizedDescriptionKey: "Confidence PNG encode failed"])
    }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(domain: "SplatScan", code: 322,
                    userInfo: [NSLocalizedDescriptionKey: "Confidence PNG finalize failed"])
    }
  }

  /// Back-project LiDAR depth of selected frames into ARKit world space,
  /// colored by sampling the matching video frame.
  private func buildCloud(keptPoses: [PoseRecord], generator: AVAssetImageGenerator,
                          duration: Double, videoStartTs: Double) throws -> [(SIMD3<Float>, (UInt8, UInt8, UInt8))] {
    struct Out { var pts: [(SIMD3<Float>, (UInt8, UInt8, UInt8))] = [] }
    var out = Out()
    let dw = 256, dh = 192
    let scale = 2 // sample every 2nd pixel: 128x96 per frame
    let perFrameBudget = max(1, maxPoints / max(1, keptPoses.count))

    for pose in keptPoses {
      guard pose.depthIndex >= 0 else { continue }
      let binURL = sessionDir.appendingPathComponent("depth")
        .appendingPathComponent(String(format: "%06d.bin", pose.depthIndex))
      guard let data = try? Data(contentsOf: binURL), data.count >= dw * dh * 3 else { continue }
      let mm = data.subdata(in: 0..<(dw * dh * 2)).withUnsafeBytes { raw -> [UInt16] in
        Array(raw.bindMemory(to: UInt16.self))
      }
      let conf = Array(data.subdata(in: (dw * dh * 2)..<(dw * dh * 3)))

      // decode the color frame at depth resolution for sampling
      let t = min(max(pose.ts - videoStartTs, 0), max(duration - 0.002, 0))
      guard let cg = try? generator.copyCGImage(
        at: CMTime(seconds: t, preferredTimescale: 10_000), actualTime: nil) else { continue }
      guard let ctx = CGContext(
        data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { continue }
      ctx.interpolationQuality = .medium
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dw, height: dh))
      guard let pix = ctx.data else { continue }
      let rgb = pix.assumingMemoryBound(to: UInt8.self)

      let c2w = pose.c2w
      let fx = Float(pose.fx) * Float(dw) / Float(pose.w)
      let fy = Float(pose.fy) * Float(dh) / Float(pose.h)
      let cx = Float(pose.cx) * Float(dw) / Float(pose.w)
      let cy = Float(pose.cy) * Float(dh) / Float(pose.h)

      var accepted = 0
      var step = scale
      // adapt stride so we stay inside the per-frame budget
      while (dw / step) * (dh / step) > perFrameBudget { step += 1 }

      var v = 1
      while v < dh - 1 {
        var u = 1
        while u < dw - 1 {
          let idx = v * dw + u
          let dmm = mm[idx]
          // Reliable iPhone 14 Pro LiDAR range: 0.2 m - 5.0 m, medium or high confidence
          if dmm >= 200, dmm <= 5000, conf[idx] >= 1 {
            // Skip silhouette "flying pixels" where depth jumps steeply vs neighbors
            let dF = Float(dmm)
            let edgeLimit = dF * 0.08
            let nL = mm[idx - 1], nR = mm[idx + 1]
            let nU = mm[idx - dw], nD = mm[idx + dw]
            let edgeOk =
              nL > 0 && abs(Float(nL) - dF) <= edgeLimit &&
              nR > 0 && abs(Float(nR) - dF) <= edgeLimit &&
              nU > 0 && abs(Float(nU) - dF) <= edgeLimit &&
              nD > 0 && abs(Float(nD) - dF) <= edgeLimit
            if edgeOk {
              let d = dF / 1000.0
              let uc = Float(u) + 0.5
              let vc = Float(v) + 0.5
              // OpenGL-style camera: image y down, camera y up, looks -Z
              let xc = (uc - cx) * d / fx
              let yc = -(vc - cy) * d / fy
              let zc = -d
              let cam = SIMD4<Float>(xc, yc, zc, 1)
              let world4 = c2w * cam
              let world = SIMD3<Float>(world4.x, world4.y, world4.z)
              if world.x.isFinite && world.y.isFinite && world.z.isFinite && simd_length(world) < 500 {
                // CGBitmapContext memory row 0 is the TOP row of the drawn image
                let pi = (v * dw + u) * 4
                out.pts.append((world, (rgb[pi], rgb[pi + 1], rgb[pi + 2])))
                accepted += 1
                if accepted >= perFrameBudget { break }
              }
            }
          }
          u += step
        }
        if accepted >= perFrameBudget { break }
        v += step
      }
      progress("cloud", 0.62, "LiDAR cloud: frame \(pose.depthIndex) -> \(accepted) pts")
    }
    return out.pts
  }

  private func writePLY(points: [(SIMD3<Float>, (UInt8, UInt8, UInt8))], to url: URL) throws {
    var header = ""
    header += "ply\n"
    header += "format binary_little_endian 1.0\n"
    header += "element vertex \(points.count)\n"
    header += "property float x\n"
    header += "property float y\n"
    header += "property float z\n"
    header += "property uchar red\n"
    header += "property uchar green\n"
    header += "property uchar blue\n"
    header += "end_header\n"
    var data = Data(header.utf8)
    data.reserveCapacity(data.count + points.count * 15)
    for (p, c) in points {
      var value = Float(p.x)
      withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
      value = Float(p.y)
      withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
      value = Float(p.z)
      withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
      data.append(c.0); data.append(c.1); data.append(c.2)
    }
    try data.write(to: url, options: .atomic)
  }

  /// Nerfstudio transforms.json.
  /// Poses are camera-to-world in the ARKit/OpenGL convention (camera looks -Z,
  /// +Y up), which is exactly the Nerfstudio convention, so they are written
  /// unchanged. Spirula Studio reads `transforms.json` first when present.
  private func writeTransforms(keptPoses: [PoseRecord], selection: FrameSelector.Result) throws {
    // shared intrinsics: use the first pose; ARKit wide-camera intrinsics are
    // constant for a session; per-frame overrides are added when they drift
    let base = keptPoses[0]
    var intrinsicDrift = false
    for p in keptPoses {
      if abs(p.fx - base.fx) > 0.5 || abs(p.fy - base.fy) > 0.5 ||
          abs(p.cx - base.cx) > 0.5 || abs(p.cy - base.cy) > 0.5 {
        intrinsicDrift = true
      }
    }

    var frames: [[String: Any]] = []
    for (i, p) in keptPoses.enumerated() {
      let m = p.c2w
      let rows: [[Double]] = (0..<4).map { r in
        (0..<4).map { c in
          let col = m[c]
          return r == 0 ? Double(col.x) : (r == 1 ? Double(col.y) : (r == 2 ? Double(col.z) : Double(col.w)))
        }
      }
      var f: [String: Any] = [
        "file_path": String(format: "images/%04d.jpg", i),
        "transform_matrix": rows,
        "timestamp": p.ts,
      ]
      if p.exportDepthIndex >= 0 {
        f["depth_file_path"] = String(format: "depths/%04d.png", p.exportDepthIndex)
      }
      if intrinsicDrift {
        f["fl_x"] = p.fx; f["fl_y"] = p.fy; f["cx"] = p.cx; f["cy"] = p.cy
        f["w"] = p.w; f["h"] = p.h
      }
      frames.append(f)
    }

    var json: [String: Any] = [
      "camera_model": "PINHOLE",
      "w": base.w, "h": base.h,
      "fl_x": base.fx, "fl_y": base.fy,
      "cx": base.cx, "cy": base.cy,
      "depth_unit_scale_factor": 0.001, // 16-bit PNG depth is in millimeters
      "ply_file_path": "pointcloud.ply",
      "frames": frames,
    ]
    if intrinsicDrift {
      json["note_intrinsics"] = "per-frame intrinsics provided (drift detected during capture)"
    }
    try JsonFile.write(json, to: exportDir.appendingPathComponent("transforms.json"))
  }

  /// COLMAP text model (sparse/0) with the documented ARKit -> COLMAP
  /// axis conversion. Spirula Studio auto-detects this layout as a fallback
  /// when transforms.json is absent.
  private func writeColmap(keptPoses: [PoseRecord], cloudPoints: [(SIMD3<Float>, (UInt8, UInt8, UInt8))]) throws {
    let base = keptPoses[0]
    var cameras = ""
    cameras += "# Camera list: 1 PINHOLE camera (ARKit intrinsics; no lens distortion available - see metadata.json)\n"
    cameras += "# Camera list contains one line per camera: CAMERA_ID MODEL WIDTH HEIGHT PARAMS[]\n"
    cameras += "1 PINHOLE \(base.w) \(base.h) \(fmt(base.fx)) \(fmt(base.fy)) \(fmt(base.cx)) \(fmt(base.cy))\n"
    try cameras.write(to: exportDir.appendingPathComponent("sparse/0/cameras.txt"),
                      atomically: true, encoding: .utf8)

    var images = ""
    images += "# Camera poses converted from ARKit: R_colmap = diag(1,-1,-1) * R_arkit_w2c; t_colmap = diag(1,-1,-1) * t_arkit_w2c\n"
    images += "# COLMAP world axes = ARKit world axes (gravity-aligned, +Y up). Camera looks +Z in COLMAP convention.\n"
    images += "# One line: IMAGE_ID QW QX QY QZ TX TY TZ CAMERA_ID NAME (world-to-camera), then an empty points2D line.\n"
    for (i, p) in keptPoses.enumerated() {
      let (q, t) = Geometry.worldToCameraColmap(c2w: p.c2w)
      images += "\(i + 1) \(fmt(q.vector.w, 9)) \(fmt(q.vector.x, 9)) \(fmt(q.vector.y, 9)) \(fmt(q.vector.z, 9)) " +
        "\(fmt(t.x, 9)) \(fmt(t.y, 9)) \(fmt(t.z, 9)) 1 \(String(format: "%04d.jpg", i))\n"
      images += "\n"
    }
    try images.write(to: exportDir.appendingPathComponent("sparse/0/images.txt"),
                     atomically: true, encoding: .utf8)

    var pts = ""
    pts += "# LiDAR point cloud in ARKit world coordinates (= COLMAP world here). Tracks are empty; ERROR is 0.\n"
    let cap = min(cloudPoints.count, 150_000)
    let stride = cap > 0 ? max(1, cloudPoints.count / cap) : 1
    var id = 0
    var idx = 0
    while idx < cloudPoints.count {
      let (p, c) = cloudPoints[idx]
      id += 1
      pts += "\(id) \(fmt(Double(p.x), 6)) \(fmt(Double(p.y), 6)) \(fmt(Double(p.z), 6)) \(c.0) \(c.1) \(c.2) 0\n"
      idx += stride
    }
    try pts.write(to: exportDir.appendingPathComponent("sparse/0/points3D.txt"),
                  atomically: true, encoding: .utf8)
  }

  private func fmt(_ v: Double, _ digits: Int = 6) -> String {
    if v.isNaN || v.isInfinite { return "0" }
    return String(format: "%.\(digits)f", v)
  }

  private func writeMetadata(meta: [String: Any], selection: FrameSelector.Result,
                             keptPoses: [PoseRecord], depthUsed: Int, depthMissing: Int,
                             pointCount: Int) throws {
    let base = keptPoses.first
    let metadata: [String: Any] = [
      "app": "SplatScan 1.0.0",
      "target_trainer": "Spirula Studio (github.com/harry7557558/spirula-studio)",
      "primary_format": "Nerfstudio (transforms.json + images/ + depths/ + pointcloud.ply); COLMAP sparse/0 included as fallback",
      "capture": meta,
      "image_resolution": ["w": base?.w ?? 0, "h": base?.h ?? 0],
      "image_orientation": "sensor landscape (as captured by ARKit); width x height as listed",
      "intrinsics": [
        "fx": base?.fx ?? 0, "fy": base?.fy ?? 0, "cx": base?.cx ?? 0, "cy": base?.cy ?? 0,
        "note": "ARKit camera intrinsics for the captured image resolution",
      ],
      "lens_distortion": [
        "available": false,
        "note": "ARKit does not expose lens distortion coefficients. Images are the raw wide-camera feed; PINHOLE is assumed. The iPhone 14 Pro wide camera has small residual distortion; allow trainer-side intrinsics refinement if available.",
      ],
      "depth": [
        "source": "ARKit sceneDepth (LiDAR)",
        "resolution": ["w": 256, "h": 192],
        "storage": "16-bit PNG, millimeters, 0 = invalid; depth_unit_scale_factor 0.001 in transforms.json",
        "confidence": "depth_conf/*.png, uint8 0..2 (0=low, 1=medium, 2=high); training uses all depths, confidence is informational",
        "alignment": "LiDAR depth maps are aligned to the camera image by ARKit (scale factor 7.5 on iPhone 14 Pro)",
        "used": depthUsed,
        "missing": depthMissing,
      ],
      "coordinate_conventions": [
        "arkit_camera": "+X right, +Y up, -Z forward; world gravity-aligned +Y up",
        "nerfstudio": "camera-to-world (transform_matrix) OpenGL convention, identical to ARKit camera; written unchanged",
        "colmap": "world-to-camera (qw qx qy qz tx ty tz) OpenCV convention; R/t multiplied by diag(1,-1,-1) in camera coordinates",
        "colmap_world": "COLMAP world axes equal ARKit world axes",
      ],
      "frame_selection": [
        "strategy": "parallax walk: keep frame when translation >= minBaselineM or view rotation >= minRotationDeg; blur/dark/tracking-lost frames rejected first",
        "min_baseline_m": params.minBaselineM,
        "min_rotation_deg": params.minRotationDeg,
        "max_images": params.maxImages,
        "rejected_blur": selection.rejectedBlur,
        "rejected_dark": selection.rejectedDark,
        "rejected_tracking": selection.rejectedTracking,
        "kept": keptPoses.count,
        "coverage_span_m": selection.spanM,
      ],
      "point_cloud": [
        "file": "pointcloud.ply",
        "points": pointCount,
        "space": "ARKit world (meters), colors sampled from matching video frames",
        "confidence_filter": "medium and high-confidence (>= 1), clamped 0.2-5.0 m, 8% edge-jump filtered",
      ],
      "trainer_tips": [
        "In Spirula Studio open this dataset folder: transforms.json is detected first (Nerfstudio layout).",
        "The point cloud seeds training; SfM is not needed because poses come from ARKit.",
        "depths/ are optional: enable 'Use dataset depth maps' in Basic Options to supervise with them.",
      ],
    ]
    try JsonFile.write(metadata, to: exportDir.appendingPathComponent("metadata.json"))
  }
}
