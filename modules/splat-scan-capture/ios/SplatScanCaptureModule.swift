import ExpoModulesCore
import Foundation

public class SplatScanCaptureModule: Module {
  /// progress callback used by long-running tasks
  static var progressSink: ((String, Double, String) -> Void)?
  static var transferSink: ((Bool, String, Int) -> Void)?
  static var diagnosticSink: ((String, String) -> Void)?

  /// Active capture mode: "wide" (ARKit + LiDAR) or "ultrawide" (0.5x + CoreMotion IMU)
  static var activeMode: String = "wide"

  public func definition() -> ModuleDefinition {
    Name("SplatScanCapture")

    Events("onCaptureEvent", "onExportProgress", "onTransferState", "onDiagnosticProgress")

    OnCreate {
      SplatScanCaptureModule.progressSink = { [weak self] task, progress, detail in
        self?.sendEvent("onExportProgress", ["task": task, "progress": progress, "detail": detail])
      }
      SplatScanCaptureModule.transferSink = { [weak self] active, url, served in
        self?.sendEvent("onTransferState", ["active": active, "url": url, "served": served])
      }
      SplatScanCaptureModule.diagnosticSink = { [weak self] step, detail in
        self?.sendEvent("onDiagnosticProgress", ["step": step, "detail": detail])
      }
      CaptureEngine.shared.eventSink = { [weak self] body in
        if SplatScanCaptureModule.activeMode == "wide" {
          self?.sendEvent("onCaptureEvent", body)
        }
      }
      UltraWideCaptureEngine.shared.eventSink = { [weak self] body in
        if SplatScanCaptureModule.activeMode == "ultrawide" {
          self?.sendEvent("onCaptureEvent", body)
        }
      }
    }

    AsyncFunction("requestPermissions") { (promise: Promise) in
      AVCaptureHelper.requestCameraPermission { granted in
        promise.resolve(["camera": granted])
      }
    }

    AsyncFunction("preparePreview") { (mode: String?, promise: Promise) in
      let nextMode = (mode == "ultrawide") ? "ultrawide" : "wide"
      let prevMode = SplatScanCaptureModule.activeMode
      if prevMode != nextMode {
        if prevMode == "ultrawide" {
          UltraWideCaptureEngine.shared.cancelPreview()
        } else {
          CaptureEngine.shared.cancelPreview()
        }
      }
      SplatScanCaptureModule.activeMode = nextMode

      if nextMode == "ultrawide" {
        UltraWideCaptureEngine.shared.prepare { result in
          switch result {
          case .success:
            promise.resolve(nil)
          case .failure(let error):
            promise.reject("PREPARE_ERROR", error.localizedDescription)
          }
        }
      } else {
        do {
          try CaptureEngine.shared.prepare()
          promise.resolve(nil)
        } catch {
          promise.reject("PREPARE_ERROR", error.localizedDescription)
        }
      }
    }

    AsyncFunction("getStorageInfo") { () -> [String: Any] in
      let (free, total) = FileSystemHelper.freeDiskSpace()
      return ["freeBytes": free, "totalBytes": total]
    }

    AsyncFunction("getDeviceFacts") { () -> [String: Any] in
      return DeviceFacts.snapshot()
    }

    AsyncFunction("listSessions") { (promise: Promise) in
      SessionStore.shared.list { sessions in
        promise.resolve(sessions)
      }
    }

    AsyncFunction("startCapture") { (options: StartOptions) -> [String: Any] in
      let mode = (options.mode == "ultrawide") ? "ultrawide" : SplatScanCaptureModule.activeMode
      SplatScanCaptureModule.activeMode = mode
      if mode == "ultrawide" {
        return try UltraWideCaptureEngine.shared.start()
      }
      let depthStride = max(1, options.depthStride ?? 1)
      let uwSide = options.recordUltraWideSideVideo ?? false
      return try CaptureEngine.shared.start(depthStride: depthStride, recordUltraWideSideVideo: uwSide)
    }.runOnQueue(DispatchQueue(label: "splatscan.control"))

    AsyncFunction("stopCapture") { (promise: Promise) in
      if SplatScanCaptureModule.activeMode == "ultrawide" {
        UltraWideCaptureEngine.shared.finalize(reason: "manual") { info in
          promise.resolve(info)
        }
      } else {
        CaptureEngine.shared.finalize(reason: "manual") { info in
          promise.resolve(info)
        }
      }
    }

    AsyncFunction("stopPreview") { () in
      if SplatScanCaptureModule.activeMode == "ultrawide" {
        UltraWideCaptureEngine.shared.cancelPreview()
      } else {
        CaptureEngine.shared.cancelPreview()
      }
    }

    AsyncFunction("renameSession") { (id: String, name: String) -> [String: Any] in
      return try SessionStore.shared.rename(id: id, name: name)
    }.runOnQueue(DispatchQueue(label: "splatscan.control"))

    AsyncFunction("deleteSession") { (id: String) in
      try SessionStore.shared.delete(id: id)
    }.runOnQueue(DispatchQueue(label: "splatscan.control"))

    AsyncFunction("analyzeSession") { (id: String, options: AnalyzeOptions, promise: Promise) in
      let exporter = Exporter(sessionId: id, options: options)
      exporter.run({ task, progress, detail in
        SplatScanCaptureModule.progressSink?(task, progress, detail)
      }) { result in
        switch result {
        case .success(let stats):
          promise.resolve(stats)
        case .failure(let error):
          promise.reject("EXPORT_ERROR", error.localizedDescription)
        }
      }
    }

    AsyncFunction("validateExport") { (id: String) -> [String: Any] in
      return try ExportValidator(sessionId: id).validate()
    }.runOnQueue(DispatchQueue(label: "splatscan.control"))

    AsyncFunction("buildZip") { (id: String, promise: Promise) in
      ExportZipper.buildZip(sessionId: id) { result in
        switch result {
        case .success(let payload):
          promise.resolve(payload)
        case .failure(let error):
          promise.reject("ZIP_ERROR", error.localizedDescription)
        }
      }
    }

    AsyncFunction("startTransferServer") { (id: String, promise: Promise) in
      TransferServer.shared.start(sessionId: id) { result in
        switch result {
        case .success(let state):
          promise.resolve(state)
        case .failure(let error):
          promise.reject("TRANSFER_ERROR", error.localizedDescription)
        }
      }
    }

    AsyncFunction("stopTransferServer") { () in
      TransferServer.shared.stop()
    }

    AsyncFunction("runHardwareDiagnostic") { (promise: Promise) in
      HardwareDiagnostic.run { report in
        promise.resolve(report)
      }
    }

    View(SplatScanPreviewView.self) {
      Prop("mode") { (view: SplatScanPreviewView, mode: String?) in
        view.setMode(mode == "ultrawide" ? "ultrawide" : "wide")
      }
    }
  }
}

// MARK: - Records (JS option objects)

struct StartOptions: Record {
  @Field var mode: String?
  @Field var depthStride: Int?
  @Field var recordUltraWideSideVideo: Bool?
  init() {}
}

struct AnalyzeOptions: Record {
  @Field var minBaselineM: Double?
  @Field var minRotationDeg: Double?
  @Field var maxImages: Int?
  @Field var jpegQuality: Double?
  @Field var exportDepth: Bool?
  @Field var maxPoints: Int?
  init() {}
}
