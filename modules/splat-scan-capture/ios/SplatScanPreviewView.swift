import ARKit
import AVFoundation
import ExpoModulesCore
import SceneKit

/**
 * Full-screen camera preview supporting two modes:
 *   - "wide"      : ARSCNView sharing CaptureEngine.shared.arSession (1x + LiDAR + ARKit)
 *   - "ultrawide" : AVCaptureVideoPreviewLayer sharing UltraWideCaptureEngine.shared.captureSession (0.5x + IMU)
 */
final class SplatScanPreviewView: ExpoView {
  private let scnView = ARSCNView(frame: .zero)
  private let uwContainer = UIView(frame: .zero)
  private let uwPreviewLayer = AVCaptureVideoPreviewLayer(session: UltraWideCaptureEngine.shared.captureSession)
  private var attachedAR = false
  private var currentMode = "wide"

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    backgroundColor = .black

    scnView.backgroundColor = .black
    scnView.scene = SCNScene()
    scnView.automaticallyUpdatesLighting = false
    scnView.showsStatistics = false
    scnView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scnView)

    uwContainer.backgroundColor = .black
    uwContainer.isHidden = true
    uwContainer.translatesAutoresizingMaskIntoConstraints = false
    uwPreviewLayer.videoGravity = .resizeAspectFill
    uwContainer.layer.addSublayer(uwPreviewLayer)
    addSubview(uwContainer)

    NSLayoutConstraint.activate([
      scnView.topAnchor.constraint(equalTo: topAnchor),
      scnView.bottomAnchor.constraint(equalTo: bottomAnchor),
      scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
      uwContainer.topAnchor.constraint(equalTo: topAnchor),
      uwContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
      uwContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
      uwContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])
  }

  func setMode(_ mode: String) {
    guard mode != currentMode else { return }
    currentMode = mode
    let isUW = mode == "ultrawide"
    scnView.isHidden = isUW
    uwContainer.isHidden = !isUW
    if !isUW && window != nil && !attachedAR {
      attachedAR = true
      scnView.session = CaptureEngine.shared.arSession
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    uwPreviewLayer.frame = uwContainer.bounds
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil && currentMode != "ultrawide" && !attachedAR {
      attachedAR = true
      scnView.session = CaptureEngine.shared.arSession
    }
  }
}
