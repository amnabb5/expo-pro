import AVFoundation
import CoreMotion
import Foundation
import simd
import UIKit

/**
 * UltraWideCaptureEngine
 *
 * Records 0.5x ultra-wide video (4K 30 fps when available) synchronized with
 * CoreMotion IMU orientation poses (100 Hz CMDeviceMotion).
 *
 * Note on iOS hardware limit: Apple does NOT allow running ARKit world tracking
 * (6-DoF position / LiDAR sceneDepth) simultaneously with the ultra-wide camera.
 * Therefore `poses.jsonl` records real orientation quaternions (qx, qy, qz, qw)
 * from CoreMotion with px=py=pz=0, plus full 100 Hz gyro/accel/gravity in
 * `imu_poses.jsonl`. Spirula Studio can run its SfM/SLAM on the crisp 4K video
 * or extracted frames.
 */
final class UltraWideCaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  static let shared = UltraWideCaptureEngine()

  enum State: String {
    case idle, preparing, capturing, finalizing, finished, failed
  }

  private(set) var state: State = .idle
  let captureSession = AVCaptureSession()
  private var videoDevice: AVCaptureDevice?
  private var sessionConfigured = false

  private let sessionQueue = DispatchQueue(label: "splatscan.uw.session")
  private let sampleQueue = DispatchQueue(label: "splatscan.uw.sample", qos: .userInteractive)
  private let finalizeQueue = DispatchQueue(label: "splatscan.uw.finalize")
  private let motionManager = CMMotionManager()
  private let motionQueue = OperationQueue()

  private var sessionId: String?
  private var sessionDir: URL?
  private var writer: AVAssetWriter?
  private var writerInput: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var poseHandle: FileHandle?
  private var imuHandle: FileHandle?

  private var firstTs: Double?
  private var startedWall: Date?
  private var frameIndex = 0
  private var wroteVideoFrames = 0
  private var droppedVideoFrames = 0
  private var imuSamples = 0
  private var lastEventTs: Double = 0
  private var recentTs: [Double] = []
  private var lastSharp = 0.0
  private var lastBright = 0.0
  private var videoWidth = 3840
  private var videoHeight = 2160
  private var fovDeg: Float = 110.0

  // Latest IMU reading (guarded by imuLock)
  private let imuLock = NSLock()
  private var latestQuat = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
  private var latestGyro = SIMD3<Double>(0, 0, 0)
  private var latestAccel = SIMD3<Double>(0, 0, 0)
  private var latestGravity = SIMD3<Double>(0, -1, 0)
  private var cameraLocked = false
  private var imuBuffer = Data()
  private var metricsTick = 0

  var eventSink: (([String: Any]) -> Void)?

  override init() {
    super.init()
    motionQueue.name = "splatscan.uw.motion"
    motionQueue.maxConcurrentOperationCount = 1
  }

  // MARK: - Preview lifecycle

  func prepare(completion: @escaping (Result<Void, Error>) -> Void) {
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      completion(.failure(NSError(domain: "SplatScan", code: 20,
                                  userInfo: [NSLocalizedDescriptionKey: "Camera permission not granted."])))
      return
    }
    sessionQueue.async { [weak self] in
      guard let self = self else { return }
      do {
        if !self.sessionConfigured {
          try self.configureSession()
        }
        if !self.captureSession.isRunning {
          self.captureSession.startRunning()
        }
        self.startMotionUpdates()
        self.state = .preparing
        DispatchQueue.main.async { completion(.success(())) }
      } catch {
        self.state = .failed
        DispatchQueue.main.async { completion(.failure(error)) }
      }
    }
  }

  func cancelPreview() {
    guard state == .preparing else { return }
    sessionQueue.async { [weak self] in
      guard let self = self else { return }
      self.unlockCamera()
      self.stopMotionUpdates()
      if self.captureSession.isRunning {
        self.captureSession.stopRunning()
      }
      self.state = .idle
    }
  }

  private func configureSession() throws {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInUltraWideCamera], mediaType: .video, position: .back
    )
    guard let device = discovery.devices.first else {
      throw NSError(domain: "SplatScan", code: 21,
                    userInfo: [NSLocalizedDescriptionKey: "No 0.5x ultra-wide camera found on this device."])
    }
    videoDevice = device

    captureSession.beginConfiguration()
    captureSession.sessionPreset = .inputPriority

    let input = try AVCaptureDeviceInput(device: device)
    guard captureSession.canAddInput(input) else {
      captureSession.commitConfiguration()
      throw NSError(domain: "SplatScan", code: 22,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot add ultra-wide camera input."])
    }
    captureSession.addInput(input)

    // Pick best 4K30 8-bit 420f format (avoids slow 10-bit HDR software conversion)
    let chosenFormat = pickBestFormat(for: device)
    if let fmt = chosenFormat {
      try device.lockForConfiguration()
      device.activeFormat = fmt
      device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
      device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
      if device.isFocusModeSupported(.continuousAutoFocus) {
        device.focusMode = .continuousAutoFocus
      }
      if device.isSmoothAutoFocusSupported {
        device.isSmoothAutoFocusEnabled = true
      }
      if device.isAutoFocusRangeRestrictionSupported {
        device.autoFocusRangeRestriction = .none
      }
      if device.isExposureModeSupported(.continuousAutoExposure) {
        device.exposureMode = .continuousAutoExposure
      }
      if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
        device.whiteBalanceMode = .continuousAutoWhiteBalance
      }
      let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
      videoWidth = Int(dims.width)
      videoHeight = Int(dims.height)
      fovDeg = fmt.videoFieldOfView
      device.unlockForConfiguration()
    }
    captureSession.automaticallyConfiguresCaptureDeviceForWideColor = false

    let output = AVCaptureVideoDataOutput()
    output.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
    ]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: sampleQueue)
    guard captureSession.canAddOutput(output) else {
      captureSession.commitConfiguration()
      throw NSError(domain: "SplatScan", code: 23,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot add ultra-wide video output."])
    }
    captureSession.addOutput(output)
    captureSession.commitConfiguration()
    sessionConfigured = true
  }

  private func pickBestFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
    var best4K8Bit: AVCaptureDevice.Format?
    var best4KAny: AVCaptureDevice.Format?
    var bestAny: AVCaptureDevice.Format?
    var bestPixels = 0

    for fmt in device.formats {
      let supports30 = fmt.videoSupportedFrameRateRanges.contains {
        $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
      }
      if !supports30 { continue }
      let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
      let subType = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
      let is8Bit420f = (subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
      let px = Int(dims.width) * Int(dims.height)
      if Int(dims.width) == 3840 && Int(dims.height) == 2160 {
        if is8Bit420f && !fmt.isVideoBinned {
          return fmt
        }
        if is8Bit420f && best4K8Bit == nil {
          best4K8Bit = fmt
        } else if best4KAny == nil {
          best4KAny = fmt
        }
      } else if px > bestPixels && is8Bit420f {
        bestPixels = px
        bestAny = fmt
      }
    }
    return best4K8Bit ?? best4KAny ?? bestAny
  }

  // MARK: - Camera lock

  private func lockCamera() {
    guard let dev = videoDevice else { return }
    do {
      try dev.lockForConfiguration()
      // Lock AE/AWB to avoid flicker/floaters, but KEEP continuous autofocus active
      // on the 0.5x macro-capable ultra-wide lens so shots stay sharp while moving.
      if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
      if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
      if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
      dev.unlockForConfiguration()
      cameraLocked = true
    } catch {
      cameraLocked = false
    }
  }

  private func unlockCamera() {
    guard cameraLocked, let dev = videoDevice else { return }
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
      // ignore
    }
    cameraLocked = false
  }

  // MARK: - CoreMotion 100 Hz IMU poses

  private func startMotionUpdates() {
    guard motionManager.isDeviceMotionAvailable else { return }
    motionManager.deviceMotionUpdateInterval = 1.0 / 100.0
    motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
      guard let self = self, let m = motion else { return }
      let q = m.attitude.quaternion
      let gyro = m.rotationRate
      let acc = m.userAcceleration
      let grav = m.gravity

      self.imuLock.lock()
      self.latestQuat = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
      self.latestGyro = SIMD3<Double>(gyro.x, gyro.y, gyro.z)
      self.latestAccel = SIMD3<Double>(acc.x, acc.y, acc.z)
      self.latestGravity = SIMD3<Double>(grav.x, grav.y, grav.z)
      self.imuLock.unlock()

      if self.state == .capturing, let handle = self.imuHandle {
        self.imuSamples += 1
        let line = String(
          format: "{\"t\":%.6f,\"qx\":%.7f,\"qy\":%.7f,\"qz\":%.7f,\"qw\":%.7f," +
            "\"gx\":%.6f,\"gy\":%.6f,\"gz\":%.6f,\"ax\":%.6f,\"ay\":%.6f,\"az\":%.6f," +
            "\"gravX\":%.5f,\"gravY\":%.5f,\"gravZ\":%.5f}\n",
          m.timestamp, q.x, q.y, q.z, q.w,
          gyro.x, gyro.y, gyro.z, acc.x, acc.y, acc.z,
          grav.x, grav.y, grav.z
        )
        if let data = line.data(using: .utf8) {
          self.imuBuffer.append(data)
          if self.imuBuffer.count >= 8192 {
            handle.write(self.imuBuffer)
            self.imuBuffer.removeAll(keepingCapacity: true)
          }
        }
      }
    }
  }

  private func stopMotionUpdates() {
    if motionManager.isDeviceMotionActive {
      motionManager.stopDeviceMotionUpdates()
    }
  }

  // MARK: - Recording lifecycle

  func start() throws -> [String: Any] {
    guard state == .preparing else {
      throw NSError(domain: "SplatScan", code: 24,
                    userInfo: [NSLocalizedDescriptionKey: "0.5x preview is not ready yet."])
    }
    let (id, dir) = try FileSystemHelper.makeSessionDirectory(name: "")
    sessionId = id
    sessionDir = dir
    firstTs = nil
    frameIndex = 0
    wroteVideoFrames = 0
    droppedVideoFrames = 0
    imuSamples = 0
    recentTs.removeAll()
    startedWall = Date()

    let poseURL = dir.appendingPathComponent("poses.jsonl")
    FileManager.default.createFile(atPath: poseURL.path, contents: nil)
    poseHandle = try FileHandle(forWritingTo: poseURL)

    let imuURL = dir.appendingPathComponent("imu_poses.jsonl")
    FileManager.default.createFile(atPath: imuURL.path, contents: nil)
    imuHandle = try FileHandle(forWritingTo: imuURL)

    lockCamera()
    state = .capturing

    let info = currentSessionInfo(status: "raw", endReason: "")
    SessionStore.shared.upsert(info)
    return info
  }

  func finalize(reason: String, completion: (([String: Any]) -> Void)? = nil) {
    guard state == .capturing || state == .preparing else {
      completion?(currentSessionInfo(status: "raw", endReason: reason))
      return
    }
    let wasCapturing = state == .capturing
    let dir = sessionDir
    let id = sessionId
    let lockedAtCapture = cameraLocked
    state = .finalizing

    unlockCamera()
    stopMotionUpdates()

    sessionQueue.async { [weak self] in
      guard let self = self else { return }
      if self.captureSession.isRunning {
        self.captureSession.stopRunning()
      }
    }

    finalizeQueue.async { [weak self] in
      guard let self = self else { return }
      if wasCapturing {
        self.poseHandle?.closeFile()
        self.poseHandle = nil
        if let handle = self.imuHandle, !self.imuBuffer.isEmpty {
          handle.write(self.imuBuffer)
          self.imuBuffer.removeAll()
        }
        self.imuHandle?.closeFile()
        self.imuHandle = nil
        self.finishWriter()
      }

      if let dir = dir, let id = id {
        let durationMs = self.startedWall.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        let fx = self.estimatedFocalPx()
        let meta: [String: Any] = [
          "id": id,
          "end_reason": reason,
          "interrupted": reason == "interrupted",
          "started_at": (self.startedWall ?? Date()).timeIntervalSince1970 * 1000,
          "ended_at": Date().timeIntervalSince1970 * 1000,
          "duration_ms": durationMs,
          "mode": "UW_IMU",
          "mode_description": "0.5x Ultra-Wide 4K video + CoreMotion 100 Hz IMU orientation poses (no LiDAR / no 6-DoF ARKit position)",
          "has_6dof_position": false,
          "has_imu_orientation": true,
          "imu_samples": self.imuSamples,
          "device_model": DeviceFacts.model,
          "device_human": DeviceFacts.humanModel,
          "ios_version": UIDevice.current.systemVersion,
          "frame_count": self.frameIndex,
          "depth_count": 0,
          "video_frames": self.wroteVideoFrames,
          "dropped_video_frames": self.droppedVideoFrames,
          "video_width": self.videoWidth,
          "video_height": self.videoHeight,
          "fov_deg": Double(self.fovDeg),
          "estimated_fx": fx,
          "first_frame_ts": self.firstTs ?? 0,
          "camera_locked": lockedAtCapture,
          "clock": "CMSampleBuffer presentation timestamp seconds",
          "path_samples": [],
        ]
        try? JsonFile.write(meta, to: dir.appendingPathComponent("capture_meta.json"))
      }

      self.state = .finished
      let info = self.currentSessionInfo(status: "raw", endReason: reason)
      if let id = id, !id.isEmpty {
        SessionStore.shared.upsert(info)
      }
      DispatchQueue.main.async { completion?(info) }
    }
  }

  private func estimatedFocalPx() -> Double {
    let rad = Double(fovDeg) * .pi / 180.0
    let denom = 2.0 * tan(max(0.1, rad * 0.5))
    return Double(videoWidth) / denom
  }

  private func startWriterIfNeeded(firstFrameTs: Double, width: Int, height: Int) {
    guard let dir = sessionDir else { return }
    let url = dir.appendingPathComponent("video.mp4")
    do {
      writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    } catch {
      writer = nil
      return
    }
    let w = width / 2 * 2
    let h = height / 2 * 2
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.hevc,
      AVVideoWidthKey: w,
      AVVideoHeightKey: h,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 35_000_000,
        AVVideoExpectedSourceFrameRateKey: 30,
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

  // MARK: - Sample buffer delegate

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let ts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    let w = CVPixelBufferGetWidth(pb)
    let h = CVPixelBufferGetHeight(pb)

    updateMetrics(pb, ts: ts)

    if state == .capturing {
      if firstTs == nil {
        firstTs = ts
        startWriterIfNeeded(firstFrameTs: ts, width: w, height: h)
      }
      frameIndex += 1

      // Snapshot latest CoreMotion orientation pose for this video frame
      imuLock.lock()
      let q = latestQuat
      imuLock.unlock()

      if let handle = poseHandle {
        let fx = estimatedFocalPx()
        let line = String(
          format: "{\"i\":%d,\"t\":%.6f,\"di\":-1,\"px\":0.0,\"py\":0.0,\"pz\":0.0," +
            "\"qx\":%.7f,\"qy\":%.7f,\"qz\":%.7f,\"qw\":%.7f," +
            "\"fx\":%.3f,\"fy\":%.3f,\"cx\":%.3f,\"cy\":%.3f,\"w\":%d,\"h\":%d," +
            "\"trk\":\"normal\",\"sh\":%.4f,\"br\":%.4f}\n",
          frameIndex, ts,
          q.vector.x, q.vector.y, q.vector.z, q.vector.w,
          fx, fx, Double(w) * 0.5, Double(h) * 0.5, w, h,
          lastSharp, lastBright
        )
        if let data = line.data(using: .utf8) {
          handle.write(data)
        }
      }

      if let input = writerInput, let ad = adaptor, let wr = writer, wr.status == .writing {
        let cmTime = CMTime(seconds: ts, preferredTimescale: 10_000)
        if input.isReadyForMoreMediaData, ad.append(pb, withPresentationTime: cmTime) {
          wroteVideoFrames += 1
        } else {
          droppedVideoFrames += 1
        }
      }
    }

    emitEvent(ts: ts, recording: state == .capturing)
  }

  private func updateMetrics(_ pb: CVPixelBuffer, ts: Double) {
    recentTs.append(ts)
    if recentTs.count > 120 { recentTs.removeFirst() }

    // Only lock & sample the 4K Y-plane every 10th frame (~3 Hz) to eliminate lag
    metricsTick += 1
    if metricsTick % 10 != 0 { return }

    guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return }
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
    let w = CVPixelBufferGetWidthOfPlane(pb, 0)
    let h = CVPixelBufferGetHeightOfPlane(pb, 0)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let p0 = base.assumingMemoryBound(to: UInt8.self)
    let step = 32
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
      lastSharp = min(1.0, (gradSum / Double(count) / 255.0) * 8.0)
    }
  }

  private func emitEvent(ts: Double, recording: Bool) {
    guard ts - lastEventTs > 0.45 else { return }
    lastEventTs = ts

    var fps = 0.0
    if recentTs.count > 4 {
      let span = recentTs[recentTs.count - 1] - recentTs[0]
      if span > 0 { fps = Double(recentTs.count - 1) / span }
    }

    let thermalName: String
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: thermalName = "nominal"
    case .fair: thermalName = "fair"
    case .serious: thermalName = "serious"
    case .critical: thermalName = "critical"
    @unknown default: thermalName = "nominal"
    }

    let (free, _) = FileSystemHelper.freeDiskSpace()
    let body: [String: Any] = [
      "frameCount": recording ? frameIndex : 0,
      "depthCount": 0,
      "videoFrames": recording ? wroteVideoFrames : 0,
      "droppedVideoFrames": recording ? droppedVideoFrames : 0,
      "fps": fps,
      "depthFps": 0,
      "tracking": "normal",
      "thermal": thermalName,
      "freeBytes": free,
      "brightness": lastBright,
      "sharpness": lastSharp,
      "elapsedMs": recording ? Int((ts - (firstTs ?? ts)) * 1000) : 0,
      "path": [],
      "warning": NSNull(),
    ]
    eventSink?(body)
  }

  func currentSessionInfo(status: String, endReason: String) -> [String: Any] {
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
      "depthCount": 0,
      "videoFrames": wroteVideoFrames,
      "droppedVideoFrames": droppedVideoFrames,
      "keptImages": 0,
      "pointCount": 0,
      "sizeBytes": 0,
      "zipBytes": 0,
      "status": status,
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
    return "0.5x IMU \(fmt.string(from: startedWall ?? Date()))"
  }
}
