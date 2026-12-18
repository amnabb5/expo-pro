import type { ExpoConfig } from "expo/config";

// Plain require: the expo CLI evaluates this file without transpiling
// relative imports, and the plugin is a CommonJS .js file.
const withSplatScanInfoPlist = require("./plugins/withSplatScanInfoPlist") as (
  config: ExpoConfig
) => ExpoConfig;

/**
 * SplatScan - LiDAR + ARKit scene capture for Gaussian Splatting training.
 *
 * iOS-only. The native capture module lives in `modules/splat-scan-capture`
 * and is picked up automatically by expo-modules-autolinking during prebuild.
 */
const config: ExpoConfig = {
  name: "SplatScan",
  slug: "splatscan",
  version: "1.0.0",
  orientation: "portrait",
  icon: "./assets/icon.png",
  userInterfaceStyle: "dark",
  backgroundColor: "#000000",
  primaryColor: "#FF9F0A",
  splash: {
    image: "./assets/splash-icon.png",
    resizeMode: "contain",
    backgroundColor: "#000000",
  },
  ios: {
    supportsTablet: false,
    bundleIdentifier: "com.splatscan.app",
    buildNumber: "1",
    // Camera / motion / local-network / Files permissions are set by the plugin.
    infoPlist: {},
  },
  plugins: [withSplatScanInfoPlist as any],
  newArchEnabled: true,
  extra: {
    // Exposed to the app runtime.
    datasetFormat: "nerfstudio+colmap",
  },
};

export default config;
