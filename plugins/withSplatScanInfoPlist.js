/**
 * Adds every Info.plist permission / capability SplatScan needs:
 *
 *  - NSCameraUsageDescription            ARKit + capture
 *  - NSMotionUsageDescription            IMU fusion (ARKit world tracking)
 *  - NSPhotoLibraryAddUsageDescription   optional report screenshots
 *  - NSLocalNetworkUsageDescription      Wi-Fi transfer HTTP server
 *  - NSBonjourServices                   advertised service name
 *  - UISupportsDocumentBrowser / LSSupportsOpeningDocumentsInPlace
 *                                         open captures from the Files app
 *  - ITSAppUsesNonExemptEncryption       smoother EAS device installs
 *
 * ARKit itself needs no extra plist key. Plain JS because the expo CLI
 * evaluates app.config.ts without transpiling relative imports.
 *
 * @type {import('expo/config-plugins').ConfigPlugin}
 */
const withSplatScanInfoPlist = (config) => {
  config.ios = config.ios || {};
  config.ios.infoPlist = {
    ...(config.ios.infoPlist || {}),
    NSCameraUsageDescription:
      "SplatScan uses the camera, the LiDAR depth sensor and ARKit world tracking to capture a 3D scene for Gaussian Splatting training.",
    NSMotionUsageDescription:
      "Motion sensor data is fused by ARKit to keep camera tracking stable during capture.",
    NSPhotoLibraryAddUsageDescription:
      "Lets you save the capture quality report to your photo library.",
    NSLocalNetworkUsageDescription:
      "SplatScan runs a small local HTTP server so you can download the captured dataset from a browser on your PC using the same Wi-Fi network.",
    NSBonjourServices: ["_splatscan._tcp.local."],
    UISupportsDocumentBrowser: true,
    LSSupportsOpeningDocumentsInPlace: true,
    ITSAppUsesNonExemptEncryption: false,
  };
  return config;
};

module.exports = withSplatScanInfoPlist;
