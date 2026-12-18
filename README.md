# SplatScan

iPhone (14 Pro) capture app for **Gaussian Splatting training**: one recording pass produces a
calibrated dataset — camera video, LiDAR depth, ARKit camera poses, intrinsics, a LiDAR seed
point cloud — laid out for **Spirula Studio** (github.com/harry7557558/spirula-studio) on Windows.

Built with Expo (React Native + TypeScript) + a small native Swift module (Expo Modules API).
You develop on Windows, build on **EAS cloud**, install on the device with an Apple Developer
account. No Mac or Xcode needed.

---

## 1. What Spirula Studio accepts (research findings, verified from the repo)

Read from `README.md`, `docs/datasets.md` and `src/data/parsers/NerfstudioParser.cpp` of
harry7557558/spirula-studio (master branch):

- **Three dataset layouts are auto-detected, in this order: Nerfstudio, then COLMAP, then Metashape.**
  The same parsers are shared by the CLI trainer, the GUI and the WASM viewer.
- **Nerfstudio layout**: a `transforms.json` at the dataset root, plus an optional PLY point cloud
  (found via top-level `ply_file_path`, or by the file names `sparse_pc.ply` / `pointcloud.ply`
  in the root).
- **COLMAP layout**: `cameras` / `images` / `points3D` in `.bin` **or `.txt`**, auto-detected over
  `{sparse/0, colmap/sparse/0, sparse, colmap, .}`. Image names in `images.txt` may be relative to
  the image folder (COLMAP standard) or to the dataset root (both accepted).
- **The point cloud is optional in every format** — without one, training seeds Gaussians at
  random. SplatScan always writes one from LiDAR, which skips the random-seed phase and gives
  training a metric-scale start.
- **Depth maps**: the default subdirectory is `depths/` beside `images/`, looked up per frame
  (per-frame `depth_file_path` in transforms.json is supported). The trainer exposes
  *"Use dataset depth maps"* in Basic Options when they exist.
- **Camera models**: all 18 COLMAP models; distortion tiers None / OpenCV / ThinPrism. A
  `PINHOLE` camera costs no distortion registers. `camera_model` is read from transforms.json.
- **Video input**: Spirula has built-in frame extraction and its own SfM — you *could* feed it the
  raw video, but it would then run SfM. SplatScan skips that entirely by exporting poses from ARKit.
- **Build**: `.\build_develop.bat -DSS_BACKEND=vulkan` (or cuda) → `build_vulkan\spirula.exe`;
  CLI: `spirula train <dataset>`; the GUI's dataset screen accepts a dataset folder.

**Consequence for the export**: the primary format is the Nerfstudio layout
(`transforms.json` + `images/` + `depths/` + `pointcloud.ply`), because it is checked first and
accepts per-frame poses directly. A complete COLMAP text model (`sparse/0/`) is written alongside
as a fallback / for other trainers. The original video and raw poses ride along as extra files
even though Spirula does not need them.

## 2. The 0.5x ultra-wide + LiDAR question (answered)

**Mode A (ultra-wide video while ARKit tracks) is not supported by Apple.** The ARKit team states
it directly (Apple Developer Forums, thread 812818): *"There's no supported way for you to access
the ultra wide camera while an ARSession is running with the APIs currently available."*

**Mode B is what SplatScan implements**, and it is not a compromise — it is the technically
correct way to get synchronized data on iPhone 14 Pro:

| Data | Source | Timestamp |
| --- | --- | --- |
| Video | ARKit `capturedImage` — **wide** camera, 1920x1440 | ARKit frame timestamp |
| LiDAR depth | ARKit `sceneDepth` — 256x192 float32 + confidence, aligned to the camera image | same ARFrame timestamp |
| Pose | ARKit world tracking (fused w/ IMU) | same ARFrame timestamp |
| Intrinsics | ARKit camera intrinsics | per frame, recorded |

One clock by construction: video, depth and pose of a frame share one `ARFrame.timestamp`
(monotonic, `CMClockGetHostTimeClock()`-based).

Still included: a one-screen **Hardware check** that runs the ultra-wide concurrency test on your
device anyway (it tries `AVCaptureSession`, then `AVCaptureMultiCamSession`, and reports whether
frames arrived while ARKit ran), plus an optional experimental ultra-wide side recording that is
kept out of the training dataset. See `KNOWN-LIMITATIONS.md` for what Mode A would cost even if
it worked (pose mismatch, no ARKit intrinsics for that lens).

Note on "4K 30 fps": ARKit's capturedImage on iPhone 14 Pro is **1920x1440 (30 fps)** — higher
than 1080p, below 4K — because that is the tracking camera's stream resolution. True 4K would
require the ultra-wide path that iOS does not support. This is recorded in every `metadata.json`.

## 3. Architecture

```
UI (React Native + TS)          Native (Swift, Expo Modules API)          Disk
Home / Capture / Review    -->  SplatScanCaptureModule                  Documents/Captures/
Export / Diagnostics            +- CaptureEngine   (ARKit, one clock)     Capture_<id>/
   |                            +- SplatScanPreviewView (ARSCNView)       +- video.mp4
   |  control + small events    +- Exporter/Validator/ZipWriter           +- poses.jsonl
   |<-------------------------->+                                          +- depth/*.bin
   |                            +- TransferServer (NWListener HTTP)       +- export/  (dataset)
   |                            +- HardwareDiagnostic                     +- export.zip
   + expo-sharing Share Sheet -> Files/iCloud/USB
```

- **No image frames or depth buffers cross the JS bridge.** JS sends control values and receives
  counts, tiny path samples (~2 Hz) and progress strings. All pixels/depth go straight from ARKit
  to disk natively.
- The frame selection (parallax + sharpness), dataset build, validation, zip and the Wi-Fi server
  are all native.

## 4. Install and build (Windows, no Mac)

Prerequisites: Node 18+, an Apple Developer account (Individual: USD 99/yr), an iPhone 14 Pro,
EAS CLI. First-time EAS setup: `npm i -g eas-cli`, then `eas login`, `eas init` inside this folder.

```bash
npm install
npx expo prebuild --platform ios --clean   # optional local check of the native project
eas build --profile development --platform ios
```

- The first build registers your device (`distribution: internal`) — accept the device
  registration link EAS emails you, then rebuild.
- Install on the phone: open the build page on the iPhone (Safari), install the profile in
  Settings when prompted (Settings > General > VPN & Device Management if needed).
- Run the dev client, then `npx expo start` on the PC and scan the QR / enter the URL
  (phone and PC on the same network).

The native module is picked up automatically during prebuild from `modules/splat-scan-capture/`
(expo-modules-autolinking). `app.config.ts` + `plugins/withSplatScanInfoPlist.js` set every
Info.plist key (camera, motion, photo-library-add, local network, Files browser).
`eas.json` profiles: `development` (dev client), `preview`, `production`.

If a milestone build fails to compile, the Swift files are small and self-contained — see
`DEVICE-TEST.md` section 4 for the error map and likely fixes.

## 5. How to capture (what actually matters)

1. Charge / start cool. LiDAR + 30 fps encoding heats the phone; the app auto-stops and saves
   at "serious" thermal state and below ~400 MB free space, and on calls/app switches.
2. Wipe the lenses (LiDAR window under the cameras too).
3. **Light**: evenly-lit indoor scenes; avoid backlit windows. The HUD warns on low light.
4. **Motion**: slow, 8-15 s per orbit, 1.5-3 m from the subject; 2-3 overlapping orbits at
   different heights, plus a few close-ups of detail areas. Translation beats rotation alone —
   parallax is what the selector keys on and what SfM-free splatting needs.
5. Watch the minimap: the path should form loops around the subject, not a single arc.
6. Tracking warnings ("low texture", "excessive motion") mean: slow down or add texture/radius.
7. Stop with the record button. Exports love 60-150 frames; the selector caps at 120 by default.

## 6. Export to Windows

In Review: **Export for Spirula Studio** runs Analyze -> Validate -> Zip with a progress line and
a pass/fail report. Then either:

- **Share / Save to Files** — the Share Sheet lets you save `export.zip` to iCloud Drive / On My
  iPhone, then move it over USB (or iCloud for Windows) to the PC. AirDrop does not work with
  Windows, hence the next option.
- **Wi-Fi transfer** — the app starts a local HTTP server (`http://<phone-ip>:8787`). Open that
  URL in any PC browser on the same Wi-Fi and click *Download ZIP*. Keep the app in the foreground
  until it finishes. Accept the "Local Network" permission prompt.

Optional offline check on the PC:

```bash
python tools\validate_dataset.py path\to\export --poses
```

## 7. Load into Spirula Studio, step by step

1. Build it (once):
   `git clone https://github.com/harry7557558/spirula-studio && cd spirula-studio`
   then `.\build_develop.bat -DSS_BACKEND=vulkan` (NVIDIA: `-DSS_BACKEND=cuda`).
   You get `build_vulkan\spirula.exe`.
2. Unzip `export.zip` somewhere, e.g. `C:\data\capture1\`.
   Layout: `transforms.json`, `images\*.jpg`, `depths\*.png` (16-bit, millimeters),
   `depth_conf\*.png`, `sparse\0\{cameras,images,points3D}.txt`, `pointcloud.ply`,
   `video.mp4`, `metadata.json`, `poses_raw.jsonl`, `capture_meta.json`.
3. Optional: `python tools\validate_dataset.py C:\data\capture1 --poses` → expect PASS.
4. Open Spirula Studio, choose the dataset folder (`transforms.json` is detected first; the
   LiDAR `pointcloud.ply` is picked up automatically via `ply_file_path`).
5. In Basic Options, tick **Use dataset depth maps** to supervise with the LiDAR depth
   (weight preset 0.05). The confidence maps in `depth_conf/` are informational only — Spirula
   does not read them.
6. Train. Because poses come from ARKit, no SfM runs; the seed cloud is metric and colored.

To test the import path **before** your first capture:
`python tools\make_sample_dataset.py C:\data\sample && python tools\validate_dataset.py C:\data\sample --poses --sample`,
then open `C:\data\sample` in Spirula Studio.

## 8. Dataset format & coordinate conventions

`transforms.json` (per frame `transform_matrix` = camera-to-world, OpenGL/ARKit convention,
camera looks **-Z**, world gravity-aligned **+Y up**, meters):

```json
{
  "camera_model": "PINHOLE",
  "w": 1920, "h": 1440,
  "fl_x": 1370.0, "fl_y": 1370.0, "cx": 960.0, "cy": 720.0,
  "depth_unit_scale_factor": 0.001,
  "ply_file_path": "pointcloud.ply",
  "frames": [
    { "file_path": "images/0000.jpg",
      "transform_matrix": [[..4x4..]],
      "depth_file_path": "depths/0000.png",
      "timestamp": 123456.789 }
  ]
}
```

COLMAP (`sparse/0/*.txt`), OpenCV convention (camera looks **+Z**, image y down). Conversion,
documented in the files themselves and in `metadata.json`:

```
x_colmap_cam = F * x_arkit_cam,   F = diag(1, -1, -1)
R_colmap = F * R_arkit_w2c        t_colmap = F * t_arkit_w2c
```

COLMAP world axes = ARKit world axes. images.txt carries world-to-camera `QW QX QY QZ TX TY TZ`;
quaternions computed with Shepperd's method. `points3D.txt` is the LiDAR cloud with empty tracks
and zero error. `pointcloud.ply` is binary little-endian, xyz + rgb, high-confidence LiDAR
samples only, colored by sampling the matching video frame.

Depth PNGs: 16-bit grayscale, **millimeters**, 0 = invalid (`depth_unit_scale_factor: 0.001`).
Resolution 256x192, aligned by ARKit to the camera image (7.5x scale on iPhone 14 Pro).
Confidence maps (0 low / 1 medium / 2 high) in `depth_conf/`.

Images are stored in **sensor orientation** (1920x1440 landscape buffers exactly as ARKit
delivers them, matching the intrinsics and poses). A desktop image viewer will show them
"rotated" — that is correct and consistent; do not rotate them.

## 9. Frame selection (parallax, not time steps)

At export, `FrameSelector` walks the pose track in time order and keeps a frame when the camera
moved >= 0.10 m **or** the view direction rotated >= 4 deg since the last kept frame; frames with
poor tracking, blur-below-median*0.35 or extreme exposure are rejected first; the final frame is
always kept; results are even-decimated to `maxImages` (default 120). Blur/exposure metrics are
computed live during capture from the luma plane (mean gradient, mean brightness). Tunables are
in `AnalyzeOptions` (`minBaselineM`, `minRotationDeg`, `maxImages`, `jpegQuality`, `exportDepth`,
`maxPoints`).

## 10. Project layout

```
app.config.ts, eas.json, babel.config.js, tsconfig.json, index.ts, App.tsx
plugins/withSplatScanInfoPlist.js        Info.plist keys
modules/splat-scan-capture/
  expo-module.config.json, index.ts     native module config + TS contract
  ios/SplatScanCaptureModule.swift      module definition
  ios/CaptureEngine.swift               ARKit capture, video writer, depth bins, events
  ios/Geometry.swift                    poses, ARKit->COLMAP math, Shepperd quat
  ios/Exporter.swift                    frame selection, images/depths/PLY/transforms/COLMAP
  ios/ExportValidator.swift             validator + ExportZipper
  ios/ZipWriter.swift                   streaming STORED zip with CRC32
  ios/TransferServer.swift              NWListener HTTP server
  ios/HardwareDiagnostic.swift          ultra-wide + LiDAR on-device test
  ios/SplatScanPreviewView.swift        ARSCNView preview
  ios/Support.swift, SessionStore.swift
src/                                    UI (theme, native bindings, icons, screens)
tools/                                  Windows-side validator + sample dataset generator
DEVICE-TEST.md  KNOWN-LIMITATIONS.md    read both before the first real capture
```

## 11. Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| Black preview | Camera permission denied, or ARKit still initializing; HUD line shows state |
| "Ultra-wide ... blocked" in Hardware check | Expected on iPhone 14 Pro; Mode B is used regardless |
| Zip download stalls | Phone locked / app backgrounded; keep it foreground, or use Share -> Files |
| Export fails "no video" | Stopped before any frame; delete the capture and re-record |
| Everything blurry after export | Lens smudge, or motion too fast; watch the blur warnings |
| Spirula rejects the folder | Run `tools/validate_dataset.py` — it names the broken part |
| EAS build Swift error | See DEVICE-TEST.md §4 (known-fragile API list and fixes) |

## 12. Milestones (as built)

1. EAS config + native module skeleton that compiles (this repo as-is; compile check on your
   side is `eas build`, see DEVICE-TEST.md).
2. Capture: ARKit wide + LiDAR + poses on one clock; video writer; live warnings; coverage map.
3. Export: parallax selection, images/depths/transforms/COLMAP/PLY, validator, zip, Wi-Fi server.
4. UI: native dark pro-camera interface, haptics, safe areas, custom icon set.
5. Polish: auto-stop on thermal/storage/interruption, hardware diagnostic screen, docs.
