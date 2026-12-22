require "json"

package = JSON.parse(File.read(File.join(__dir__, "..", "..", "..", "package.json")))

Pod::Spec.new do |s|
  s.name           = "SplatScanCapture"
  s.version        = package["version"]
  s.summary        = "LiDAR + ARKit scene capture for Gaussian Splatting training"
  s.description    = "Native capture engine: synchronized ARKit camera frames, LiDAR depth, poses, dataset export."
  s.license        = package["license"] || "MIT"
  s.homepage       = "https://github.com/example/splatscan"
  s.author         = package["author"] || "SplatScan"
  s.source         = { git: "" }

  s.platforms      = { ios: "15.1" }
  s.swift_version  = "5.9"
  s.source_files   = "**/*.{swift,h,m}"
  s.static_framework = true

  s.dependency "ExpoModulesCore"

  s.pod_target_xcconfig = {
    "DEFINES_MODULE" => "YES",
    "SWIFT_COMPILATION_MODE" => "wholemodule"
  }

  s.frameworks = "ARKit", "AVFoundation", "CoreImage", "CoreGraphics", "CoreMedia", "CoreMotion", "ImageIO", "Network"
end
