import ARKit
import AVFoundation
import Foundation
import simd
import UIKit

/**
 * CaptureEngine
 *
 * Mode B (the working approach on iPhone 14 Pro and every LiDAR iPhone):
 *   one ARSession with world tracking + sceneDepth provides, per ARFrame:
 *     - capturedImage  (wide camera, 1920x1440 on iPhone 14 Pro, sensor orientation)
 *     - sceneDepth     (LiDAR depth 256x192 float32 meters + confidence, aligned to the camera image)
 *     - camera.transform / intrinsics / trackingState
 *   Every value shares the same ARKit timestamp (one monotonic clock), so video,
 *   depth and poses are perfectly synchronized by construction.
 *
 * Apple does not support using the ultra-wide camera while an ARSession runs
 * (Apple Developer Forums, ARKit team). Mode A is only a diagnostic +
 * an optional experimental side recording; the training dataset is always Mode B.
 */
final class CaptureEngine: NSObject, ARSessionDelegate {
  static let shared = CaptureEngine()

  enum State: String {
    case idle, preparing, capturing, finalizing, finished, failed
  }

  private(set) var state: State = .idle
  private(set) var sessionId: String?
  private(set) var sessionDir: URL?
  private(set) var arSession = ARSession()

  var eventSink: (([String: Any]) -> Void)?

  // config
  private var depthStride = 1
  private var recordUWSide = false

  // file handles
  private var poseHandle: FileHandle?
  private var writer: AVAssetWriter?
  private var writerInput: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

  // counters / clock
  private var firstTs: Double?
  private var startedWall: Date?
  private var frameIndex = 0
  private var depthIndex = 0
  private var wroteVideoFrames = 0
  private var droppedVideoFrames = 0
  private var capturedDepthCount = 0

  // metrics ring
  private var recentSharp: [Double] = []
  private var recentBright: [Double] = []
  private var recentTs: [Double] = []
  private var lastSharp = 0.0
  private var lastBright = 0.0

  // path samples for coverage map
  private var pendingPath: [[String: Any]] = []
  private var pathHistory: [[String: Any]] = []
  private var lastPathTs: Double = 0
  private var lastEventTs: Double = 0
  private var emittedPath: [[String: Any]] = []

  // tracking
  private var trackingName = "initializing"
  private var interruptionSeen = false
  private var lowLightFrames = 0

  // timers/observers
  private var resignObserver: NSObjectProtocol?
  private var thermalObserver: NSObjectProtocol?

  // experimental ultra-wide side recorder
  private var uwRecorder: UWSideRecorder?
  private var cameraLocked = false

  private let ioQueue = DispatchQueue(label: "splatscan.io", qos: .utility)
  private let finalizeQueue = DispatchQueue(label: "splatscan.finalize")

  // MARK: lifecycle

  func prepare() throws {
    guard state == .idle || state == .finished || state == .failed else { return }
    guard ARWorldTrackingConfiguration.isSupported else {
      throw NSError(domain: "SplatScan", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "ARKit world tracking is not supported on this device."])
    }
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      throw NSError(domain: "SplatScan", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Camera permission not granted."])
    }
    state = .preparing
    runARSession()
    installObservers()
  }

  private func runARSession() {
    let config = ARWorldTrackingConfiguration()
    config.worldAlignment = .gravity // Y up, gravity aligned - documented in every export
    config.planeDetection = []
    config.environmentTexturing = .none
    config.isLightEstimationEnabled = false
    if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
      config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
    } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
      config.frameSemantics = [.sceneDepth]
    }
    arSession.delegateQueue = DispatchQueue(label: "splatscan.ar", qos: .userInteractive)
    arSession.delegate = self
    arSession.run(config, options: [.resetTracking, .removeExistingAnchors])
  }

  func start(depthStride: Int, recordUltraWideSideVideo: Bool) throws -> [String: Any] {
    guard state == .preparing else {
      throw NSError(domain: "SplatScan", code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Capture is not prepared. Start the camera preview first."])
    }
    self.depthStride = max(1, depthStride)
    self.recordUWSide = recordUltraWideSideVideo

    let (id, dir) = try FileSystemHelper.makeSessionDirectory(name: "")
    sessionId = id
    sessionDir = dir
    firstTs = nil
    frameIndex = 0
    depthIndex = 0
    wroteVideoFrames = 0
    droppedVideoFrames = 0
    capturedDepthCount = 0
    interruptionSeen = false
    recentSharp.removeAll(); recentBright.removeAll(); recentTs.removeAll()
    pendingPath.removeAll(); emittedPath.removeAll(); pathHistory.removeAll()
    startedWall = Date()

    let poseURL = dir.appendingPathComponent("poses.jsonl")
    FileManager.default.createFile(atPath: poseURL.path, contents: nil)
    poseHandle = try FileHandle(forWritingTo: poseURL)

    state = .capturing
    lockCameraExposureAndWB()

    if recordUWSide {
      let rec = UWSideRecorder(outputDir: dir)
      rec.start()
      uwRecorder = rec
    }

    let info = currentSessionInfo(status: .raw, endReason: "")
    SessionStore.shared.upsert(info)
    return info
  }

  /// Stop the preview ARSession without recording (Capture screen unmount).
  func cancelPreview() {
    guard state == .preparing else { return }
    unlockCameraExposureAndWB()
    state = .idle
    arSession.pause()
  }

  /// Safely lock exposure, white balance, and focus at capture start to prevent
  /// brightness/color flicker and focus breathing (which create floaters in GSplat).
  private func lockCameraExposureAndWB() {
    guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
      cameraLocked = false
      return
    }
    do {
      try dev.lockForConfiguration()
      if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
      if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
      if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
      dev.unlockForConfiguration()
      cameraLocked = true
    } catch {
      cameraLocked = false
    }
  }

  private func unlockCameraExposureAndWB() {
    guard cameraLocked,
          let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
      return
    }
    do {
      try dev.lockForConfiguration()
      if dev.isExposureModeSupported(.continuousAutoExposure) {
        dev.exposureMode = .continuousAutoExposure
      }
      if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
        dev.whiteBalanceMode = .continuousAutoWhiteBalance
      }
      if dev.isFocusModeSupported(.continuousAutoFocus) {
        dev.focusMode = .continuousAutoFocus
      }
      dev.unlockForConfiguration()
    } catch {
      // ignore unlock errors
    }
    cameraLocked = false
  }

  func finalize(reason: String, completion: (([String: Any]) -> Void)? = nil) {
    guard state == .capturing || state == .preparing else {
      completion?(currentSessionInfo(status: .raw, endReason: reason))
      return
    }
    // never recorded anything: just wind down and resolve immediately
    if state == .preparing || sessionDir == nil {
      state = .idle
      arSession.pause()
      DispatchQueue.main.async {
        completion?([
          "id": "", "name": "", "createdAt": 0, "durationMs": 0,
          "frameCount": 0, "depthCount": 0, "videoFrames": 0, "droppedVideoFrames": 0,
          "keptImages": 0, "pointCount": 0, "sizeBytes": 0, "zipBytes": 0,
          "status": "raw", "endReason": reason, "deviceModel": DeviceFacts.humanModel,
        ])
      }
      return
    }
    let wasCapturing = state == .capturing
    state = .finalizing

    if let obs = resignObserver { NotificationCenter.default.removeObserver(obs); resignObserver = nil }
    if let obs = thermalObserver { NotificationCenter.default.removeObserver(obs); thermalObserver = nil }

    uwRecorder?.stop()
    uwRecorder = nil

    let dir = sessionDir
    let id = sessionId
    let lockedAtCapture = cameraLocked
    unlockCameraExposureAndWB()
    arSession.pause()

    finalizeQueue.async { [weak self] in
      guard let self = self, let dir = dir, let id = id else { return }

      if wasCapturing {
        self.poseHandle?.closeFile()
        self.poseHandle = nil
        self.finishWriter()
      }

      let durationMs = self.startedWall.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
      let meta: [String: Any] = [
        "id": id,
        "end_reason": reason,
        "interrupted": reason == "interrupted",
        "started_at": (self.startedWall ?? Date()).timeIntervalSince1970 * 1000,
        "ended_at": Date().timeIntervalSince1970 * 1000,
        "duration_ms": durationMs,
        "mode": "B",
        "mode_description": "ARKit wide camera + LiDAR sceneDepth + ARKit poses (single clock)",
        "device_model": DeviceFacts.model,
        "device_human": DeviceFacts.humanModel,
        "ios_version": UIDevice.current.systemVersion,
        "frame_count": self.frameIndex,
        "depth_count": self.capturedDepthCount,
        "depth_stride": self.depthStride,
        "video_frames": self.wroteVideoFrames,
        "dropped_video_frames": self.droppedVideoFrames,
        "world_alignment": "gravity",
        "clock": "ARKit frame.timestamp seconds, monotonic (CMClock hostTimeClock); video, depth and poses share it",
        "first_frame_ts": self.firstTs ?? 0,
        "camera_locked": lockedAtCapture,
        "smoothed_depth": ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth),
        "path_samples": self.pathHistory,
        "ultra_wide_side_video": self.uwRecorder?.summary() ?? [:],
      ]
      try? JsonFile.write(meta, to: dir.appendingPathComponent("capture_meta.json"))

      self.state = .finished
      let info = self.currentSessionInfo(status: .raw, endReason: reason)
      SessionStore.shared.upsert(info)
      DispatchQueue.main.async { completion?(info) }
    }
  }

  private func finishWriter() {
    guard let input = writerInput, let w = writer else { return }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    if w.status == .writing {
      w.finishWriting { sem.signal() }
      sem.wait()
    }
    writerInput = nil
    adaptor = nil
    writer = nil
  }

  private func installObservers() {
    resignObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self = self, self.state == .capturing else { return }
      self.finalize(reason: "interrupted")
    }
    thermalObserver = NotificationCenter.default.addObserver(
      forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      let t = ProcessInfo.processInfo.thermalState
      if self.state == .capturing && (t == .serious || t == .critical) {
        self.finalize(reason: "thermal")
      }
    }
  }

  // MARK: ARSessionDelegate

  func session(_ session: ARSession, didUpdate frame: ARFrame) {
    switch state {
    case .preparing:
      updateMetrics(frame: frame)
      emitEvents(frame: frame, recording: false)
      return
    case .capturing:
      break
    default:
      return
    }

    let ts = frame.timestamp

    if firstTs == nil {
      firstTs = ts
      startWriterIfNeeded(firstFrameTs: ts, resolution: frame.camera.imageResolution,
                          bufferSize: CGSize(width: CGFloat(CVPixelBufferGetWidth(frame.capturedImage)),
                                             height: CGFloat(CVPixelBufferGetHeight(frame.capturedImage))))
    }

    frameIndex += 1
    updateMetrics(frame: frame)

    let activeDepth = frame.smoothedSceneDepth ?? frame.sceneDepth

    // pose line
    if let handle = poseHandle {
      let t4 = frame.camera.transform
      let q = simd_quatf(t4)
      let p = t4.columns.3
      let intr = frame.camera.intrinsics
      let res = frame.camera.imageResolution
      let di = (frameIndex % depthStride == 0 && activeDepth?.confidenceMap != nil) ? depthIndex : -1 // depth file this frame maps to
      let line = String(
        format: "{\"i\":%d,\"t\":%.6f,\"di\":%d,\"px\":%.6f,\"py\":%.6f,\"pz\":%.6f," +
          "\"qx\":%.7f,\"qy\":%.7f,\"qz\":%.7f,\"qw\":%.7f," +
          "\"fx\":%.3f,\"fy\":%.3f,\"cx\":%.3f,\"cy\":%.3f,\"w\":%d,\"h\":%d," +
          "\"trk\":\"%@\",\"sh\":%.4f,\"br\":%.4f}\n",
        frameIndex, ts, di,
        Double(p.x), Double(p.y), Double(p.z),
        Double(q.vector.x), Double(q.vector.y), Double(q.vector.z), Double(q.vector.w),
        Double(intr.columns.0.x), Double(intr.columns.1.y), Double(intr.columns.2.x), Double(intr.columns.2.y),
        Int(res.width), Int(res.height),
        trackingName, lastSharp, lastBright
      )
      handle.write(line.data(using: .utf8)!)
    }

    // depth (prefer temporally smoothed LiDAR depth to reduce flicker & holes)
    if frameIndex % depthStride == 0, let depth = activeDepth, depth.confidenceMap != nil {
      writeDepth(depth, ts: ts)
      depthIndex += 1
      capturedDepthCount += 1
    }

    // video
    appendVideo(frame.capturedImage, ts: ts)

    // coverage path sample (max ~2 Hz)
    if ts - lastPathTs > 0.5 {
      lastPathTs = ts
      let p = frame.camera.transform.columns.3
      let sample = ["x": Double(p.x), "y": Double(p.y), "z": Double(p.z)]
      pendingPath.append(sample)
      pathHistory.append(sample)
      if pathHistory.count > 1500 {
        pathHistory.removeFirst(pathHistory.count - 1500)
      }
    }

    // storage guard
    if frameIndex % 90 == 0 {
      let (free, _) = FileSystemHelper.freeDiskSpace()
      if free < 400 * 1024 * 1024 {
        finalize(reason: "low-storage")
        return
      }
    }

    emitEvents(frame: frame, recording: true)
  }

  func sessionWasInterrupted(_ session: ARSession) {
    interruptionSeen = true
    if state == .capturing {
      finalize(reason: "interrupted")
    }
  }

  // MARK: metrics

  private func updateMetrics(frame: ARFrame) {
    // tracking
    switch frame.camera.trackingState {
    case .normal:
      trackingName = "normal"
    case .notAvailable:
      trackingName = "not-available"
    case .limited(let reason):
      switch reason {
      case .excessiveMotion: trackingName = "excessive-motion"
      case .insufficientFeatures: trackingName = "insufficient-features"
      case .initializing: trackingName = "initializing"
      case .relocalizing: trackingName = "relocalizing"
      @unknown default: trackingName = "limited"
      }
    }

    // luma sampling on the Y plane
    let pb = frame.capturedImage
    guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
      lastSharp = 0; lastBright = 0; return
    }
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
    let w = CVPixelBufferGetWidthOfPlane(pb, 0)
    let h = CVPixelBufferGetHeightOfPlane(pb, 0)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let p0 = base.assumingMemoryBound(to: UInt8.self)
    let step = 16
    var sum = 0.0
    var gradSum = 0.0
    var count = 0
    var y = step
    while y < h - step {
      var x = step
      let row = y * stride
      while x < w - step {
        let v = Double(p0[row + x])
        let v2 = Double(p0[row + x + step])
        sum += v
        gradSum += abs(v2 - v)
        count += 1
        x += step * 2
      }
      y += step
    }
    if count > 0 {
      lastBright = (sum / Double(count)) / 255.0
      let raw = gradSum / Double(count) / 255.0
      lastSharp = min(1.0, raw * 8.0)
    }
    recentSharp.append(lastSharp); recentBright.append(lastBright); recentTs.append(frame.timestamp)
    if recentSharp.count > 90 { recentSharp.removeFirst() }
    if recentBright.count > 90 { recentBright.removeFirst() }
    if recentTs.count > 120 { recentTs.removeFirst() }
  }

  // MARK: depth

  private func writeDepth(_ depth: ARDepthData, ts: Double) {
    let map = depth.depthMap
    guard let conf = depth.confidenceMap else { return }
    let w = CVPixelBufferGetWidth(map)
    let h = CVPixelBufferGetHeight(map)
    CVPixelBufferLockBaseAddress(map, .readOnly)
    CVPixelBufferLockBaseAddress(conf, .readOnly)
    defer {
      CVPixelBufferUnlockBaseAddress(map, .readOnly)
      CVPixelBufferUnlockBaseAddress(conf, .readOnly)
    }
    guard let dBase = CVPixelBufferGetBaseAddress(map),
          let cBase = CVPixelBufferGetBaseAddress(conf) else { return }
    let dRowBytes = CVPixelBufferGetBytesPerRow(map)
    let cRowBytes = CVPixelBufferGetBytesPerRow(conf)

    // Copy tightly row-by-row (respecting CVPixelBuffer bytesPerRow padding)
    var dTight = [Float32](repeating: 0, count: w * h)
    var cTight = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
      let srcD = dBase.advanced(by: y * dRowBytes).assumingMemoryBound(to: Float32.self)
      let srcC = cBase.advanced(by: y * cRowBytes).assumingMemoryBound(to: UInt8.self)
      for x in 0..<w {
        dTight[y * w + x] = srcD[x]
        cTight[y * w + x] = srcC[x]
      }
    }

    let dir = sessionDir
    let index = depthIndex
    ioQueue.async { [weak self] in
      guard self != nil, let dir = dir else { return }
      // convert float32 meters -> uint16 millimeters (0 = invalid)
      var out = Data(capacity: w * h * 3)
      var buf = [UInt16](repeating: 0, count: w * h)
      for i in 0..<(w * h) {
        let v = dTight[i]
        if v.isFinite && v > 0 {
          buf[i] = UInt16(max(1, min(65_000, (v * 1000.0).rounded())))
        }
      }
      // iOS is little-endian, so the in-memory uint16 layout is already LE
      buf.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        out.append(contentsOf: bytes)
      }
      out.append(contentsOf: cTight)
      let depthDir = dir.appendingPathComponent("depth")
      if !FileManager.default.fileExists(atPath: depthDir.path) {
        try? FileManager.default.createDirectory(at: depthDir, withIntermediateDirectories: true)
      }
      let url = depthDir.appendingPathComponent(String(format: "%06d.bin", index))
      try? out.write(to: url, options: .atomic)
    }
  }

  // MARK: video

  private func startWriterIfNeeded(firstFrameTs: Double, resolution: CGSize, bufferSize: CGSize) {
    guard let dir = sessionDir else { return }
    let url = dir.appendingPathComponent("video.mp4")
    do {
      writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    } catch {
      writer = nil
      return
    }
    let w = Int(bufferSize.width) / 2 * 2
    let h = Int(bufferSize.height) / 2 * 2
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: w,
      AVVideoHeightKey: h,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 45_000_000,
        AVVideoExpectedSourceFrameRateKey: 30,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = true
    let attrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      kCVPixelBufferWidthKey as String: w,
      kCVPixelBufferHeightKey as String: h,
    ]
    let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
    if let writer = writer {
      writer.add(input)
      writer.startWriting()
      writer.startSession(atSourceTime: CMTime(seconds: firstFrameTs, preferredTimescale: 10_000))
    }
    writerInput = input
    adaptor = ad
  }

  private func appendVideo(_ pb: CVPixelBuffer, ts: Double) {
    guard let input = writerInput, let ad = adaptor, let w = writer, w.status == .writing else { return }
    let cmTime = CMTime(seconds: ts, preferredTimescale: 10_000)
    if input.isReadyForMoreMediaData, ad.append(pb, withPresentationTime: cmTime) {
      wroteVideoFrames += 1
    } else {
      droppedVideoFrames += 1
    }
  }

  // MARK: events

  private func emitEvents(frame: ARFrame, recording: Bool) {
    let ts = frame.timestamp
    guard ts - lastEventTs > 0.45 else { return }
    lastEventTs = ts

    // fps over the last ~2s
    var fps = 0.0
    if recentTs.count > 4 {
      let span = recentTs[recentTs.count - 1] - recentTs[0]
      if span > 0 { fps = Double(recentTs.count - 1) / span }
    }

    // incremental path
    emittedPath = pendingPath
    pendingPath.removeAll()

    let thermalName: String
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: thermalName = "nominal"
    case .fair: thermalName = "fair"
    case .serious: thermalName = "serious"
    case .critical: thermalName = "critical"
    @unknown default: thermalName = "nominal"
    }

    let (free, _) = FileSystemHelper.freeDiskSpace()

    var warning: String?
    if !recording {
      warning = nil
    } else if trackingName != "normal" {
      warning = trackingWarningText(trackingName)
    } else if lowLightFrames > 45 {
      warning = "Low light - splat quality will suffer"
    } else if lastSharp < 0.08 {
      warning = "Possible motion blur - move slower"
    }

    if lastBright < 0.06 { lowLightFrames += 1 } else { lowLightFrames = 0 }

    let body: [String: Any] = [
      "frameCount": recording ? frameIndex : 0,
      "depthCount": recording ? capturedDepthCount : 0,
      "videoFrames": recording ? wroteVideoFrames : 0,
      "droppedVideoFrames": recording ? droppedVideoFrames : 0,
      "fps": fps,
      "depthFps": recording ? Double(capturedDepthCount) / max(0.001, ts - (firstTs ?? ts)) : 0,
      "tracking": trackingName,
      "thermal": thermalName,
      "freeBytes": free,
      "brightness": lastBright,
      "sharpness": lastSharp,
      "elapsedMs": recording ? Int((ts - (firstTs ?? ts)) * 1000) : 0,
      "path": emittedPath,
      "warning": warning.map { $0 as Any } ?? NSNull(),
    ]
    eventSink?(body)
  }

  private func trackingWarningText(_ t: String) -> String {
    switch t {
    case "initializing": return "Tracking initializing"
    case "excessive-motion": return "Tracking limited - excessive motion"
    case "insufficient-features": return "Tracking limited - low texture"
    case "relocalizing": return "Tracking relocalizing"
    case "not-available": return "Tracking lost"
    default: return "Tracking limited"
    }
  }

  // MARK: info dict (SessionInfo shape consumed by JS)

  enum Status: String {
    case raw, analyzed, validated, zipped, failed
  }

  func currentSessionInfo(status: Status, endReason: String) -> [String: Any] {
    var duration = 0
    if let s = startedWall {
      duration = Int(Date().timeIntervalSince(s) * 1000)
    }
    var info: [String: Any] = [
      "id": sessionId ?? "",
      "name": defaultName(),
      "createdAt": (startedWall ?? Date()).timeIntervalSince1970 * 1000,
      "durationMs": duration,
      "frameCount": frameIndex,
      "depthCount": capturedDepthCount,
      "videoFrames": wroteVideoFrames,
      "droppedVideoFrames": droppedVideoFrames,
      "keptImages": 0,
      "pointCount": 0,
      "sizeBytes": 0,
      "zipBytes": 0,
      "status": status.rawValue,
      "endReason": endReason,
      "deviceModel": DeviceFacts.humanModel,
    ]
    if let dir = sessionDir {
      info["sizeBytes"] = FileSystemHelper.directorySize(dir)
    }
    return info
  }

  private func defaultName() -> String {
    let fmt = DateFormatter()
    fmt.dateFormat = "MMM d HH:mm"
    return "Capture \(fmt.string(from: startedWall ?? Date()))"
  }
}

// MARK: - Experimental ultra-wide side recorder (Mode A evidence)

/**
 * Attempts to run an AVCaptureSession on the ultra-wide camera WHILE the
 * ARSession is running. On iPhone 14 Pro this is expected to fail (Apple does
 * not support concurrent ultra-wide + ARKit); the failure and any resulting
 * video are recorded as evidence. Output is NOT part of the training dataset.
 */
final class UWSideRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  private let outputDir: URL
  private let session = AVCaptureSession()
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var started = false
  private var frames = 0
  private var errorText = ""
  private let queue = DispatchQueue(label: "splatscan.uw")

  init(outputDir: URL) {
    self.outputDir = outputDir
    super.init()
  }

  func start() {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInUltraWideCamera], mediaType: .video, position: .back
    )
    guard let device = discovery.devices.first else {
      errorText = "no ultra-wide camera found"
      return
    }
    guard let deviceInput = try? AVCaptureDeviceInput(device: device) else {
      errorText = "cannot create ultra-wide device input"
      return
    }
    session.beginConfiguration()
    let canAdd = session.canAddInput(deviceInput)
    if canAdd { session.addInput(deviceInput) }
    let output = AVCaptureVideoDataOutput()
    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: queue)
    var canAddOut = false
    if canAdd { canAddOut = session.canAddOutput(output) }
    if canAddOut { session.addOutput(output) }
    session.commitConfiguration()
    if !canAdd || !canAddOut {
      errorText = "ultra-wide input/output could not be added while ARSession is running (expected: not supported)"
      return
    }
    queue.async { [weak self] in
      guard let self = self else { return }
      self.session.startRunning()
      if !self.session.isRunning {
        self.errorText = "AVCaptureSession failed to start while ARSession is running"
      } else {
        self.started = true
      }
    }
  }

  func stop() {
    queue.async { [weak self] in
      guard let self = self else { return }
      self.session.stopRunning()
      if let input = self.input { input.markAsFinished() }
      if let w = self.writer, w.status == .writing {
        let sem = DispatchSemaphore(value: 0)
        w.finishWriting { sem.signal() }
        sem.wait()
      }
    }
  }

  func summary() -> [String: Any] {
    return [
      "attempted": true,
      "running": started,
      "frames": frames,
      "error": errorText,
      "note": "experimental side recording; poses in poses.jsonl refer to the ARKit WIDE camera, not the ultra-wide",
    ]
  }

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard started else { return }
    frames += 1
    if frames == 1 {
      let url = outputDir.appendingPathComponent("video-ultrawide.mp4")
      guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
      let dims = CMVideoFormatDescriptionGetDimensions(CMSampleBufferGetFormatDescription(sampleBuffer)!)
      let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(dims.width),
        AVVideoHeightKey: Int(dims.height),
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000],
      ]
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      input.expectsMediaDataInRealTime = true
      let ad = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
      )
      w.add(input)
      w.startWriting()
      let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
      w.startSession(atSourceTime: pts)
      writer = w
      self.input = input
      adaptor = ad
    }
    if let ad = adaptor, let input = input, input.isReadyForMoreMediaData,
       let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
      let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
      ad.append(pb, withPresentationTime: pts)
    }
  }
}
