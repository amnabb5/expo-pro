# DEVICE-TEST.md

Honest split of what was verified **in this environment** versus what **only you can verify on
the iPhone and in EAS**. Nothing below was run on real Apple hardware — there is no Mac, no
Xcode, no EAS account in the build environment. Claims are limited to exactly what was executed.

## 1. What I ran and verified here

| Check | Command | Result |
| --- | --- | --- |
| TypeScript compiles (whole UI + module contract) | `npx tsc --noEmit` | **PASS, 0 errors** (after fixing 20 real errors it caught) |
| Expo config evaluates (SDK 54, plugin, Info.plist keys) | `npx expo config --type public` | **PASS** — plugin applied, all 8 plist keys present |
| Dependency versions match Expo SDK 54 bundled modules | `npx expo install --fix` | **PASS** (react-native 0.81.5, react-native-svg 15.12.1, expo-haptics 15.0.8, expo-file-system 19.0.x, safe-area-context 5.6.0, expo-status-bar 3.0.9) |
| Dataset format end-to-end (synthetic): transforms.json, images/, 16-bit mm depth PNG, COLMAP text, binary PLY, metadata | `tools/make_sample_dataset.py` + `tools/validate_dataset.py --poses --sample` | **PASS, 15/15 checks** |
| ARKit→COLMAP conversion math (transforms.json vs images.txt, quaternion norm, translation) | same, cross-check | **PASS, max deviation 4.72e-10** |
| Shepperd quaternion method | hand-verified against 90°-about-Z and 180°-about-X rotations | **PASS** |
| Depth PNG really is 16-bit | PIL open: mode `I;16` | **PASS** |
| App icon/splash assets generated | `scripts/make_assets.py` (PIL) | **PASS** (4 files in `assets/`) |

Research claims (reading, not running): Spirula Studio formats from its `README.md`,
`docs/datasets.md`, `NerfstudioParser.cpp`; Apple's statement that ultra-wide + ARSession
concurrency is unsupported (developer.apple.com/forums/thread/812818). Both are quoted in
README.md with sources.

**The Swift code is written but not compiled.** It follows Expo Modules API and AVFoundation
patterns from Apple's own ARKit recording sample, but treat §4 as the checklist for the first
`eas build`.

## 2. First-run device checklist (Hardware check screen)

Open the app → **Hardware check** → Run. You must see:

- [ ] ARKit world tracking: supported, ~30 fps, image 1920x1440
- [ ] LiDAR sceneDepth: ~15-30 fps depth, 256x192
- [ ] Ultra-wide during ARSession: **"Not possible ... expected on iPhone 14 Pro"** (if it
      somehow passes, the banner says Mode A possible — report it, it would be news)
- [ ] Intrinsics line at the bottom (fx ≈ 1300-1400 at 1920x1440)

## 3. Capture checklist

- [ ] Preview shows the camera feed before recording (press record button)
- [ ] HUD line: ~30 fps, 1920x1440, depth >0 fps while indoors
- [ ] Timer counts; minimap draws your path while walking
- [ ] Record → red square + haptic; stop → Review opens with frame counts
- [ ] Walk a slow 8-10 s orbit: warnings appear for fast motion in bright light? (they should be
      rare — excessive motion only when tracking degrades)
- [ ] Thermal chip appears only when warm; auto-stop saves the capture (check Review after a
      long session in a hot room)
- [ ] Take a call mid-recording: capture auto-finalizes as "interrupted", data intact
- [ ] Background the app mid-recording: same auto-save behavior
- [ ] Screen stays awake during capture (expo-keep-awake)

## 4. First EAS build: the Swift error map

`eas build --profile development --platform ios` is the compile check. If it fails, the error
names file + line. The Swift surface is deliberately small; the only APIs with any version
sensitivity are:

| Likely error | File | Fix |
| --- | --- | --- |
| `run(on:)` unknown on AsyncFunction | SplatScanCaptureModule.swift | Remove all `.run(on: DispatchQueue(...))` lines (the closures are cheap; order is preserved by the serial queues inside) |
| `Record` / `@Field` complaints | SplatScanCaptureModule.swift | Keep `init() {}`; ensure expo-modules-core resolves to SDK 54 |
| `sendEvent` unavailable in OnCreate | SplatScanCaptureModule.swift | Replace sinks with `Events` + `ModuleRegistry`-free pattern: capture `self` directly (Module is retained) |
| `ExpoView` init signature | SplatScanPreviewView.swift | Match your expo-modules-core: try `required init(appContext: AppContext?)` (no default) |
| `rendersStatistics` / `automaticallyUpdatesLightingConfiguration` | SplatScanPreviewView.swift | Delete the offending line (cosmetic only) |
| FileHandle `read(upToLength:)` deprecation warnings | ZipWriter/TransferServer | Warnings only — do not block; optionally switch to `read(upToLength:) throws` |
| `copyCGImage` deprecation | Exporter.swift | Warning only; iOS 16+ alternative: `generateCGImageAsynchronously` |
| `asset.duration` deprecation | Exporter.swift | Warning only |
| `closeFile()` deprecation | CaptureEngine.swift | Warning only |

Warnings (deprecations) do not fail EAS builds; errors would come from the first three rows, all
trivially fixable. After any fix: rerun the same `eas build` command.

## 5. Post-install sanity (before trusting a real capture)

1. Run the Hardware check (§2).
2. Capture 30 s of a well-textured object (mug pile, bookshelf corner).
3. Review: frames ≈ 30 s x 30 fps ≈ 900; depth ≈ same or 15 fps equivalent.
4. Export: expect 60-120 kept images, depth ≈ kept count, cloud points ≈ 100k-400k,
   **validation PASS** with span 0.5-3 m.
5. `python tools\validate_dataset.py <unzipped> --poses` on Windows → PASS.
6. Open in Spirula Studio; confirm the seed cloud looks like the scene (colored LiDAR).
7. Train a short run; check that the splat resembles the subject (poses correct = object not
   smeared along the camera path).

If poses are systematically wrong (scene smeared along trajectory), the suspect is the
ARKit→COLMAP conversion — re-run the validator `--poses` cross-check and compare against
`tools/colmap_math.py`, which is the reference implementation.

## 6. Wi-Fi transfer checklist

- [ ] Both devices on the same Wi-Fi (iPhone: no VPN, same SSID)
- [ ] Accept the Local Network permission prompt on first use
- [ ] URL `http://<ip>:8787` opens on the PC browser, shows the session page
- [ ] 200-400 MB zip downloads fully; unzip works on Windows
- [ ] Share Sheet alternative: Save to Files → iCloud Drive → visible on PC via iCloud for
      Windows, or USB via iTunes/Finder-free "Files" copy
