# KNOWN-LIMITATIONS.md

Everything below is a deliberate, documented constraint — not a bug. The headline question first.

## 1. The 0.5x ultra-wide + LiDAR question

- **Apple does not support using the ultra-wide camera while an ARSession runs.** Source: Apple
  Developer Forums thread 812818 (ARKit team): "There's no supported way for you to access the
  ultra wide camera while an ARSession is running with the APIs currently available."
- SplatScan therefore records the training dataset with the **wide** camera (Mode B). The
  Hardware-check screen still runs the attempt on-device (AVCaptureSession, then
  AVCaptureMultiCamSession) and reports the result; if some future iOS allows it, the diagnostic
  is the place it will show up.
- The optional ultra-wide side recording (`recordUltraWideSideVideo`) is experimental evidence
  only: if it works, its poses in `poses.jsonl` still refer to the **wide** camera (ARKit has no
  public extrinsics for the ultra-wide), and its timestamps use the AVCapture clock, not the
  ARKit clock. It is excluded from the dataset and flagged in `capture_meta.json`.
- Even if ultra-wide video were somehow captured, it would bring: no ARKit intrinsics, no
  published distortion coefficients, a pose that belongs to a different lens, and depth aligned
  to the wide camera instead. Mode B is strictly better for training.

## 2. Resolution: 1920x1440, not 4K

ARKit's `capturedImage` on iPhone 14 Pro is 1920x1440 at 30 fps — the tracking camera's stream.
The app records exactly that (no crop, no downscale). "4K 30 fps" from the original spec is not
reachable through ARKit; the diagnostic reports the ultra-wide's 4K30 format availability for the
record. For splatting, 1920x1440 with accurate poses beats 4K with SfM noise.

## 3. Lens distortion

- ARKit does not expose lens distortion coefficients, so `cameras.txt`/transforms.json use
  **PINHOLE** with the ARKit-provided intrinsics. The wide camera's residual barrel distortion
  is small but uncorrected.
- Spirula Studio can refine intrinsics if its trainer is configured for it; if you observe
  curvature errors at image corners, the options are: run Spirula's own SfM on the video for a
  full OPENCV calibration, or add a one-time checkerboard calibration and put the coefficients
  into `transforms.json` (`camera_model: "OPENCV"`, k1/k2/p1/p2 keys are supported by its
  parser, which also documents the k4 ambiguity rules).
- The ultra-wide would have real coefficients via `AVCameraCalibrationData`, but see §1.

## 4. Capture session model

- One session = one continuous tracking run. A call, app switch, or thermal event **auto-stops
  and saves** the capture (marked "interrupted"/"thermal"); it does not resume into the same
  world map, because relocalization after interruption would risk a pose jump that silently
  corrupts the dataset. Record a second capture and capture both scenes separately if needed.
- Tracking quality is ARKit's: glass walls, featureless corridors, and fast motion degrade it.
  The app rejects tracking-limited frames at export rather than hiding them.

## 5. LiDAR depth

- Range ~0.25-5 m (effective); outdoor scenes beyond ~5 m produce near-empty depth maps. The
  exporter writes depth only for frames that had a LiDAR frame within 66 ms; the validator
  reports gaps. Depth supervision is optional in Spirula (Basic Options toggle).
- Depth is 256x192 — sparse by design. It seeds quality, it is not a dense reconstruction.
- Confidence maps are exported (`depth_conf/`) but the point cloud uses only confidence == 2.
  Spirula does not read the confidence files.
- No depth on non-LiDAR iPhones; the app still works (validation will note missing depth).

## 6. Export / transfer

- The zip is written with **STORED (no compression)** — JPEG/PNG/MP4 payloads are already
  compressed, and a hand-rolled deflate is a liability. The zip is therefore roughly the size of
  its contents. ZIP64 is not implemented: any single file >4 GiB aborts the zip (multi-hour
  captures can hit this; keep recordings under ~10-15 minutes).
- Wi-Fi transfer requires the app in the foreground and both devices on the same Wi-Fi network;
  iOS suspends sockets shortly after backgrounding. iOS may also prompt for Local Network
  permission on first use — accept it. No resume support: if the download breaks, restart it.
- The Share Sheet path (Save to Files / iCloud / USB) is the reliable fallback for big zips.

## 7. What was not verified without hardware

- No EAS build was run in this environment (no Apple credentials): the Swift compiles only in
  the sense of careful review — `DEVICE-TEST.md` §4 lists the exact APIs most likely to need a
  one-line fix on first build, and none of them are algorithmic.
- No device run: fps numbers (30/15), thermal behavior, and storage warnings are based on ARKit
  documentation and community measurements; the diagnostic screen re-measures all of them on
  your device and the docs tell you where the values land.
- The first real capture should be treated as a calibration run: capture, export, validate on
  Windows, load into Spirula, and only then scale up.

## 8. Small print

- Images are stored in sensor orientation (landscape buffers). Any tooling that rotates them
  will desync intrinsics — don't.
- `points3D.txt` carries empty tracks (Spirula tolerates this; some strict COLMAP GUI tools may
  not show those points — reimport via COLMAP's text reader if you need the full GUI pipeline).
- The ARKit clock (`frame.timestamp`) is monotonic since boot. `capture_meta.json` documents it;
  cross-syncing with other recordings would need external clock mapping, which the app does not
  do (one recording = one closed dataset).
- iOS-only. The `android` section is intentionally absent (no ARKit equivalent was requested).
- Expo Go will not work (native module) — use a development build, as configured.
