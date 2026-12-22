import ARKit
import AVFoundation
import Foundation
import simd

/**
 * One-screen hardware diagnostic that answers, on the actual device:
 *   1. Is ARKit world tracking available?
 *   2. Does sceneDepth (LiDAR) deliver? At what rate? What resolution?
 *   3. Can the ultra-wide camera stream WHILE the ARSession runs? (expected: no)
 *   4. Does a 4K30 ultra-wide format exist (for documentation)?
 * and recommends the capture mode accordingly (always B on iPhone 14 Pro).
 */
final class HardwareDiagnostic {
  static func run(completion: @escaping ([String: Any]) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      var notes: [String] = []
      let arkitSupported = ARWorldTrackingConfiguration.isSupported
      let sceneDepthSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

      SplatScanCaptureModule.diagnosticSink?("arkit", arkitSupported ? "supported" : "unsupported")

      // ---- camera permission (request if needed) ----
      var cameraGranted = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
      if !cameraGranted && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        let sem = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { granted in
          cameraGranted = granted
          sem.signal()
        }
        sem.wait()
      }

      // ---- run ARSession for ~3 s ----
      var arFrames = 0
      var depthFrames = 0
      var intr = simd_float3x3()
      var imgRes = CGSize.zero
      var depthW = 0
      var depthH = 0
      var sessionStart = Date()

      let arQueue = DispatchQueue(label: "splatscan.diag.ar")
      let session = ARSession()

      final class DiagDelegate: NSObject, ARSessionDelegate {
        var frames = 0
        var depths = 0
        var intr: simd_float3x3?
        var res: CGSize?
        var dw = 0
        var dh = 0
        func session(_ session: ARSession, didUpdate frame: ARFrame) {
          frames += 1
          if intr == nil {
            intr = frame.camera.intrinsics
            res = frame.camera.imageResolution
          }
          if let d = frame.sceneDepth, dw == 0 {
            dw = CVPixelBufferGetWidth(d.depthMap)
            dh = CVPixelBufferGetHeight(d.depthMap)
          }
          if frame.sceneDepth != nil { depths += 1 }
        }
      }
      let delegate = DiagDelegate()

      if arkitSupported && cameraGranted {
        SplatScanCaptureModule.diagnosticSink?("arsession", "running 3 s test")
        session.delegate = delegate
        session.delegateQueue = arQueue
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        if sceneDepthSupported { config.frameSemantics = [.sceneDepth] }
        arQueue.async {
          session.run(config, options: [.resetTracking, .removeExistingAnchors])
          sessionStart = Date()
        }
        Thread.sleep(forTimeInterval: 3.0)
        session.pause()
        arFrames = delegate.frames
        depthFrames = delegate.depths
        if let i = delegate.intr { intr = i }
        imgRes = delegate.res ?? .zero
        depthW = delegate.dw
        depthH = delegate.dh
        let elapsed = max(0.001, Date().timeIntervalSince(sessionStart))
        let arFps = Double(arFrames) / elapsed
        let depthFps = Double(depthFrames) / elapsed

        SplatScanCaptureModule.diagnosticSink?("arsession", "\(arFrames) frames, \(String(format: "%.1f", arFps)) fps")
        notes.append("ARKit delivered \(arFrames) frames in 3 s (\(String(format: "%.1f", arFps)) fps).")
        if sceneDepthSupported {
          notes.append("LiDAR sceneDepth present in \(depthFrames) frames (\(String(format: "%.1f", depthFps)) fps), \(depthW)x\(depthH).")
        }
      } else {
        notes.append(cameraGranted ? "ARKit not supported on this device." : "Camera permission denied; ARKit test skipped.")
      }

      // ---- ultra-wide concurrency test ----
      SplatScanCaptureModule.diagnosticSink?("ultrawide", "attempting concurrent capture")
      var uwPresent = false
      var uwConcurrent = false
      var uw4K = false
      var uwError = ""
      var sessionClassUsed = "none"
      var uwFrames = 0

      if cameraGranted {
        let discovery = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.builtInUltraWideCamera], mediaType: .video, position: .back
        )
        uwPresent = discovery.devices.first != nil

        if let device = discovery.devices.first {
          uw4K = device.formats.contains(where: { (fmt: AVCaptureDevice.Format) -> Bool in
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            return Int(dims.width) >= 3840 &&
              fmt.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
          })
          if let input = try? AVCaptureDeviceInput(device: device) {
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.alwaysDiscardsLateVideoFrames = true

            final class UWDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
              var frames = 0
              func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
                frames += 1
              }
            }
            let uwDelegate = UWDelegate()
            output.setSampleBufferDelegate(uwDelegate, queue: DispatchQueue(label: "splatscan.diag.uw"))

            // try plain AVCaptureSession first, then MultiCam
            var session: AVCaptureSession = AVCaptureSession()
            var usedMultiCam = false
            session.beginConfiguration()
            if session.canAddInput(input) {
              session.addInput(input)
            } else {
              session = AVCaptureMultiCamSession()
              usedMultiCam = true
              session.beginConfiguration()
              let added = session.canAddInput(input)
              if added { session.addInput(input) }
              if !added {
                uwError = "ultra-wide input rejected by both AVCaptureSession and AVCaptureMultiCamSession while ARSession runs (expected: not supported)"
                session.commitConfiguration()
              }
            }
            if uwError.isEmpty {
              let outAdded = session.canAddOutput(output)
              if outAdded { session.addOutput(output) }
              session.commitConfiguration()
              let avQueue = DispatchQueue(label: "splatscan.diag.av")
              avQueue.async { session.startRunning() }
              Thread.sleep(forTimeInterval: 3.0)
              uwFrames = uwDelegate.frames
              session.stopRunning()
              uwConcurrent = uwFrames > 20
              sessionClassUsed = usedMultiCam ? "AVCaptureMultiCamSession" : "AVCaptureSession"
              if !uwConcurrent && uwError.isEmpty {
                uwError = "session \(sessionClassUsed) started but delivered \(uwFrames) frames in 3 s"
              }
              if uwConcurrent {
                notes.append("Ultra-wide streamed \(uwFrames) frames WHILE ARKit ran - Mode A may be possible on this device (experimental).")
              } else {
                notes.append("Ultra-wide could not stream during the ARSession (Apple: not supported). Mode B is the capture path.")
              }
            }
          } else {
            uwError = "cannot create ultra-wide device input"
          }
        } else {
          uwError = "no ultra-wide camera on this device"
        }
      }

      let arFpsFinal = arFrames > 0 ? Double(arFrames) / 3.0 : 0
      let depthFpsFinal = depthFrames > 0 ? Double(depthFrames) / 3.0 : 0

      let report: [String: Any] = [
        "arkitSupported": arkitSupported,
        "sceneDepthSupported": sceneDepthSupported,
        "cameraPermission": cameraGranted,
        "arFrames": arFrames,
        "arFps": arFpsFinal,
        "depthFps": depthFpsFinal,
        "imageW": Int(imgRes.width),
        "imageH": Int(imgRes.height),
        "depthW": depthW,
        "depthH": depthH,
        "fx": Double(intr.columns.0.x),
        "fy": Double(intr.columns.1.y),
        "cx": Double(intr.columns.2.x),
        "cy": Double(intr.columns.2.y),
        "ultraWidePresent": uwPresent,
        "ultraWideConcurrent": uwConcurrent,
        "ultraWide4K": uw4K,
        "ultraWideError": uwError,
        "sessionClassUsed": sessionClassUsed,
        "recommendedMode": "B",
        "notes": notes,
      ]
      SplatScanCaptureModule.diagnosticSink?("done", uwConcurrent ? "Mode A possible (experimental)" : "Mode B recommended")
      DispatchQueue.main.async { completion(report) }
    }
  }
}
