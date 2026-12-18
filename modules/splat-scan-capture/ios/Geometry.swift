import Foundation
import simd

/// One parsed line of poses.jsonl.
struct PoseRecord {
  var index: Int
  var ts: Double
  var depthIndex: Int // raw .bin file index in depth/ (-1 = none)
  var exportDepthIndex: Int // position in the exported dataset (-1 = none)
  var px, py, pz: Double
  var qx, qy, qz, qw: Double
  var fx, fy, cx, cy: Double
  var w, h: Int
  var trk: String
  var sharp: Double
  var bright: Double

  var position: SIMD3<Float> {
    SIMD3(Float(px), Float(py), Float(pz))
  }

  /// camera-to-world matrix, ARKit/OpenGL convention (camera looks -Z, Y up)
  var c2w: simd_float4x4 {
    let q = simd_quatf(ix: Float(qx), iy: Float(qy), iz: Float(qz), iw: Float(qw))
    let r = simd_float4x4(q)
    var m = matrix_identity_float4x4
    m.columns.0 = r.columns.0
    m.columns.1 = r.columns.1
    m.columns.2 = r.columns.2
    m.columns.3 = SIMD4(Float(px), Float(py), Float(pz), 1)
    return m
  }

  /// unit forward vector in world space (camera looks -Z)
  var forward: SIMD3<Float> {
    let q = simd_quatf(ix: Float(qx), iy: Float(qy), iz: Float(qz), iw: Float(qw))
    return q.act(SIMD3<Float>(0, 0, -1))
  }
}

enum PoseFile {
  static func load(_ url: URL) throws -> [PoseRecord] {
    guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
      throw NSError(domain: "SplatScan", code: 100,
                    userInfo: [NSLocalizedDescriptionKey: "poses.jsonl missing or unreadable"])
    }
    var out: [PoseRecord] = []
    for lineRaw in raw.split(separator: "\n") {
      let line = lineRaw.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty,
            let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
      let r = PoseRecord(
        index: obj["i"] as? Int ?? 0,
        ts: obj["t"] as? Double ?? 0,
        depthIndex: obj["di"] as? Int ?? -1,
        exportDepthIndex: -1,
        px: obj["px"] as? Double ?? 0,
        py: obj["py"] as? Double ?? 0,
        pz: obj["pz"] as? Double ?? 0,
        qx: obj["qx"] as? Double ?? 0,
        qy: obj["qy"] as? Double ?? 0,
        qz: obj["qz"] as? Double ?? 0,
        qw: obj["qw"] as? Double ?? 0,
        fx: obj["fx"] as? Double ?? 0,
        fy: obj["fy"] as? Double ?? 0,
        cx: obj["cx"] as? Double ?? 0,
        cy: obj["cy"] as? Double ?? 0,
        w: obj["w"] as? Int ?? 0,
        h: obj["h"] as? Int ?? 0,
        trk: obj["trk"] as? String ?? "",
        sharp: obj["sh"] as? Double ?? 0,
        bright: obj["br"] as? Double ?? 0
      )
      if r.w > 0 && r.fx > 0 { out.append(r) }
    }
    return out
  }
}

enum Geometry {
  /**
   * ARKit -> COLMAP conversion.
   *
   * ARKit camera frame:  +X right, +Y up, -Z forward (OpenGL style).
   * COLMAP camera frame: +X right, +Y down, +Z forward (OpenCV style).
   * Change of basis in camera coordinates: F = diag(1, -1, -1).
   *
   *   x_arkit_cam  = R_a * X_world + t_a            (world-to-camera, ARKit)
   *   x_colmap_cam = F * x_arkit_cam
   *   =>  R_colmap = F * R_a,   t_colmap = F * t_a
   *
   * COLMAP world axes = ARKit world axes (gravity aligned, +Y up); no extra
   * world rotation. Nerfstudio transforms.json uses the ARKit camera-to-world
   * matrix directly (both are OpenGL, camera looks -Z).
   */
  static let arkitToColmapCamera = simd_double3x3(diagonal: SIMD3<Double>(1, -1, -1))

  /// Returns the COLMAP world-to-camera rotation and translation for a pose.
  static func worldToCameraColmap(c2w: simd_float4x4) -> (q: simd_quatd, t: SIMD3<Double>) {
    let inv = simd_inverse(c2w)
    var ra = simd_double3x3()
    for c in 0..<3 {
      let col = inv.columns[c] // SIMD4<Float>
      ra.columns[c] = SIMD3<Double>(Double(col.x), Double(col.y), Double(col.z))
    }
    let ta = SIMD3<Double>(Double(inv.columns.3.x), Double(inv.columns.3.y), Double(inv.columns.3.z))
    let rc = arkitToColmapCamera * ra
    let tc = arkitToColmapCamera * ta
    return (matToQuat(rc), tc)
  }

  /// Rotation matrix -> quaternion, Shepperd's method, normalized.
  /// Element (r, c) of m is m.columns.c[r] (SIMD column-major).
  static func matToQuat(_ m: simd_double3x3) -> simd_quatd {
    // convenience accessors R[r][c]
    func R(_ r: Int, _ c: Int) -> Double {
      let col = m.columns[c]
      return r == 0 ? Double(col.x) : (r == 1 ? Double(col.y) : Double(col.z))
    }
    let tr = R(0, 0) + R(1, 1) + R(2, 2)
    var qw = 0.0, qx = 0.0, qy = 0.0, qz = 0.0
    if tr > 0 {
      let s = sqrt(tr + 1.0) * 2
      qw = 0.25 * s
      qx = (R(2, 1) - R(1, 2)) / s
      qy = (R(0, 2) - R(2, 0)) / s
      qz = (R(1, 0) - R(0, 1)) / s
    } else if R(0, 0) > R(1, 1) && R(0, 0) > R(2, 2) {
      let s = sqrt(1.0 + R(0, 0) - R(1, 1) - R(2, 2)) * 2
      qw = (R(2, 1) - R(1, 2)) / s
      qx = 0.25 * s
      qy = (R(0, 1) + R(1, 0)) / s
      qz = (R(0, 2) + R(2, 0)) / s
    } else if R(1, 1) > R(2, 2) {
      let s = sqrt(1.0 + R(1, 1) - R(0, 0) - R(2, 2)) * 2
      qw = (R(0, 2) - R(2, 0)) / s
      qx = (R(0, 1) + R(1, 0)) / s
      qy = 0.25 * s
      qz = (R(1, 2) + R(2, 1)) / s
    } else {
      let s = sqrt(1.0 + R(2, 2) - R(0, 0) - R(1, 1)) * 2
      qw = (R(1, 0) - R(0, 1)) / s
      qx = (R(0, 2) + R(2, 0)) / s
      qy = (R(1, 2) + R(2, 1)) / s
      qz = 0.25 * s
    }
    let n = sqrt(qw * qw + qx * qx + qy * qy + qz * qz)
    if n < 1e-12 { return simd_quatd(ix: 0, iy: 0, iz: 0, iw: 1) }
    return simd_quatd(ix: qx / n, iy: qy / n, iz: qz / n, iw: qw / n)
  }

  /// Median of a list (used for blur thresholds).
  static func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
  }
}
