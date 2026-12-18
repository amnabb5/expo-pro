import ARKit
import ExpoModulesCore
import SceneKit

/**
 * Full-screen ARKit camera preview (ARSCNView, empty scene = live feed only).
 * Shares the CaptureEngine's ARSession so preview and recording are the same
 * session (one clock, no double camera). Pure display: all capture logic and
 * file writing happen natively in CaptureEngine.
 */
final class SplatScanPreviewView: ExpoView {
  private let scnView = ARSCNView(frame: .zero)
  private var attached = false

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    backgroundColor = .black
    scnView.backgroundColor = .black
    scnView.scene = SCNScene()
    scnView.automaticallyUpdatesLightingConfiguration = false
    scnView.rendersStatistics = false
    scnView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scnView)
    NSLayoutConstraint.activate([
      scnView.topAnchor.constraint(equalTo: topAnchor),
      scnView.bottomAnchor.constraint(equalTo: bottomAnchor),
      scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil, !attached {
      attached = true
      scnView.session = CaptureEngine.shared.arSession
    }
  }
}
