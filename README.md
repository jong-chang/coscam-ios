# COSCAM

**日本語の概要:** COSCAM は iPhone 用のカメラアプリです。Godox A2 フラッシュを Bluetooth LE で制御し、
複数台（現在の多灯経路は 3 台固定）をシャッターに合わせて発光させ、RAW（DNG）で撮影します。
撮影後の写真編集として、顔ランドマーク・肌/髪のセグメンテーション（MediaPipe）と深度推定（Depth Anything V2 Small）を使う補正機能もあります。
多灯撮影は特定の機種と iOS 版（`iPhone19,7`、iOS 27.0.1 以上）でだけ許可される、個人開発の試作段階のアプリです。
Godox とは無関係の非公式プロジェクトです。ライセンスは Apache-2.0。

---

COSCAM is an iOS camera app (Swift / SwiftUI) that fires Godox A2 flashes over Bluetooth LE in sync with
the shutter and captures RAW (DNG) photos. It is an independent, unofficial project, still at the
prototype stage, and has been qualified on a single device model only.

## Features

What follows is limited to what can be found in the source in this repository.

**Flash (Godox A2 over BLE)**

- Discovers A2 units by advertised name (`A2` / `GODOX A2`) or the Godox GATT services `FFF0` / `FEC0`
  (`A2DiscoveryPolicy.swift`, `ExternalFlash.swift`). The protocol is implemented independently from
  observed traffic; no Godox code or SDK is used.
- Multi-flash group capture with **three** A2 units (`A2Group*.swift`). The group size is currently fixed
  at three; selectable 1/2/N-unit groups are future work.
- Manual power levels from full to 1/128 (`A2GroupR23AdaptiveReady.swift`), per-unit latency compensation
  and fire-delay calculation (R25–R30), recharge-wait estimation, clock alignment between phone and flashes
  (`A2ClockProjection.swift`), a capture-attempt journal, and one automatic retry of a shutter press that
  was refused before any fire command was sent.
  Failed fire commands are never re-sent and a busy flash is never force-released.
- The multi-flash path refuses to fire unless the device is exactly `iPhone19,7` and iOS is 27.0.1 or later
  (`A2OrdinaryHardwareEnvelope.swift`). The machine and OS actually used are recorded in each capture's
  `configuration.json`.

**Camera**

- RAW capture to DNG with `AVCapturePhotoOutput`: Apple ProRAW or Bayer RAW, chosen per lens
  (`CameraModel.swift`, `CameraControls.swift`).
- Manual shutter speed, ISO and white balance (colour temperature) on edge sliders, a read-back display of the
  lens's fixed aperture, plus zoom and exposure-compensation rails (`CameraAdjustmentRails.swift`, `CameraEdgeSlider.swift`,
  `CameraSliderScale.swift`). Zoom covers the device's physical cameras with a product limit of 40x displayed.
- Tap to focus, face metadata detection during preview, Vision-based object tracking, a level indicator and
  framing guides (`CameraLevel.swift`), and a 3 s / 10 s self-timer (`CameraShutterTimer.swift`).
- Photos are saved to the Photos library and grouped into shooting sets; favourites use the standard Photos
  favourite flag (`ShootingSets.swift`, `PhotoFavorites*.swift`).

**Photo editing (after capture, never during capture)**

- Face detection with Vision; face landmarks and multiclass skin/hair segmentation with MediaPipe Tasks
  (`PhotoFaceMediaPipe.swift`); face shape, skin, makeup and hair adjustments rendered with Core Image and
  Metal (`PhotoFace*.swift`, `PhotoHair*.swift`, `PhotoFaceWarp.metal`).
- Optional depth-based background blur using Depth Anything V2 Small on Core ML, with person protection
  from Vision person segmentation (`PhotoDepth.swift`, `PhotoDepth.metal`).
- Crop, rotation, batch colour matching and named presets.
- Optional sharing to Google Drive with Google Sign-In (`DriveSharing.swift`, `drive.file` scope).

There is no body-pose detection in the app. The photo editing and Google Drive features are not
being actively developed at present.

## Requirements

| Item | Value (from the project) |
| --- | --- |
| Xcode | Developed and built with Xcode 27.2 (27B52). The project uses file-system-synchronized groups (`objectVersion = 71`); older Xcode versions are untested. |
| Metal Toolchain | Required to compile the two `.metal` files. If it is missing, install it with `xcodebuild -downloadComponent MetalToolchain`. |
| iOS deployment target | iOS 18.0 (`IPHONEOS_DEPLOYMENT_TARGET`), iPhone only, portrait |
| Swift | Swift 5 language mode |
| Swift packages | GoogleSignIn-iOS 9.x (resolved to 9.2.0, see `Package.resolved`). The first build needs network access to fetch packages. |
| Binary dependencies | MediaPipe Tasks 0.10.21 XCFrameworks in `Vendor/` (not in git, see below) |
| Hardware for flash capture | An iPhone with machine identifier `iPhone19,7` running iOS 27.0.1 or later, and three Godox A2 units |

What needs real hardware and what does not:

- **Device only:** camera capture, BLE communication with A2 units, timing and retry behaviour, Photos
  integration and all UI. None of these can be verified on a Mac or in the simulator.
- **Mac only (host tests):** the pure calculation parts cut out of the product sources (fire-delay and
  latency compensation, OS/machine gate, journal, clock projection, power codes, exposure/lens/WB ranges,
  slider menu values, RAW format selection) and string-level checks that guards and wiring are still
  present. See [HostTests/README.md](HostTests/README.md).

## Getting the vendored dependencies

`Vendor/` (about 630 MB) is ignored by git. Only the MediaPipe frameworks need to be downloaded; the models
(`face_landmarker.task`, `selfie_multiclass_256x256.tflite`, `DepthAnythingV2SmallF16.mlpackage`) are
already tracked in `CosplayCamera/`.

1. Download the two official MediaPipe Tasks 0.10.21 archives and check their SHA-256:

   | Archive | URL | SHA-256 |
   | --- | --- | --- |
   | MediaPipeTasksCommon-0.10.21.tar.gz | https://dl.google.com/cpdc/20250131-063213/MediaPipeTasksCommon-0.10.21.tar.gz | `1cb1eed8e9eb7868a93fa3c3ce3a341e352620158f29f9799800376f651bd004` |
   | MediaPipeTasksVision-0.10.21.tar.gz | https://dl.google.com/cpdc/20250131-063213/MediaPipeTasksVision-0.10.21.tar.gz | `5191fca73bcb9883770c5b987d812b15fcfbffd0bcd46d64a91adf5e89dda91f` |

2. Each archive contains `LICENSE` and `frameworks/` at its top level. Extract each one into its own
   directory, and copy the license (it is identical in both archives):

   ```bash
   mkdir -p Vendor/MediaPipe/MediaPipeTasksCommon Vendor/MediaPipe/MediaPipeTasksVision
   tar -xzf MediaPipeTasksCommon-0.10.21.tar.gz -C Vendor/MediaPipe/MediaPipeTasksCommon
   tar -xzf MediaPipeTasksVision-0.10.21.tar.gz -C Vendor/MediaPipe/MediaPipeTasksVision
   cp Vendor/MediaPipe/MediaPipeTasksCommon/LICENSE Vendor/MediaPipe/LICENSE
   ```

   The resulting layout, which is what `project.pbxproj` references:

   ```
   Vendor/MediaPipe/
   ├── LICENSE
   ├── MediaPipeTasksCommon/
   │   ├── LICENSE
   │   └── frameworks/
   │       ├── MediaPipeTasksCommon.xcframework          (linked)
   │       └── graph_libraries/
   │           ├── libMediaPipeTasksCommon_device_graph.a     (-force_load, iphoneos)
   │           └── libMediaPipeTasksCommon_simulator_graph.a  (-force_load, iphonesimulator)
   └── MediaPipeTasksVision/
       ├── LICENSE
       └── frameworks/
           └── MediaPipeTasksVision.xcframework          (linked)
   ```

3. Verify the files against `Config/Vendor.sha256`:

   ```bash
   grep -v -e ' Vendor/MediaPipe/frameworks/' -e '/manifest.json$' Config/Vendor.sha256 \
     | shasum -a 256 -c --quiet && echo OK
   ```

   `Config/Vendor.sha256` also lists two local manifest files (`Vendor/MediaPipe/manifest.json`,
   `Vendor/DepthAnything/manifest.json`) and a merged copy of the same frameworks under
   `Vendor/MediaPipe/frameworks/`. The project does not use them, so the command above skips them.
   The download URLs and hashes from those manifests are reproduced in the table above and in `NOTICE`.

## Building

```bash
Scripts/build_unsigned.sh
```

This runs an unsigned Release build for generic iOS into `.build/DerivedData` (log: `.build/build.log`) and
prints the version, the compile flags and the number of warning lines. The five research compile
conditions (`COSCAM_A2_SESSION_RESEARCH_FLAG`), `Config/Info.plist` and the version numbers
(`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) are all set inside the project, so nothing needs to be
overridden on the command line. If `.cache/PackageCache` exists, the script uses it instead of the network.

To run on a device you must sign with your own team:

- `DEVELOPMENT_TEAM` is intentionally empty. Choose your team in Xcode (target *CosplayCamera* →
  *Signing & Capabilities*). Do not commit it.
- The bundle identifier in the project is the maintainer's. You will probably need to change
  `PRODUCT_BUNDLE_IDENTIFIER` locally to one your team can sign.
- Google Drive sharing needs your own OAuth client: replace `YOUR-GOOGLE-OAUTH-CLIENT-ID` in
  `Config/Info.plist` (both `GIDClientID` and the reversed URL scheme) with an iOS client ID from Google
  Cloud. Without it, everything except Drive sharing still works.

## Running the host tests

```bash
HostTests/run_all.sh
```

Runs on a Mac with Xcode command-line tools and Python 3, takes about 20 seconds, and exits with status 1
if any suite fails. Results are written to `.build/hosttests/<timestamp>/`. The `policy` suite has one
documented, expected failure (`HostTests/policy/expected-failures.txt`); any other failure fails the run.
To test a different copy of the sources: `COSCAM_SRC=/path/to/CosplayCamera HostTests/run_all.sh`.

## Repository layout

| Path | Contents |
| --- | --- |
| `CosplayCamera/` | App sources, Metal shaders, bundled models and their license files |
| `CosplayCamera.xcodeproj/` | Xcode project and pinned Swift package versions |
| `Config/` | `Info.plist` and `Vendor.sha256` |
| `HostTests/` | Mac-only tests (see its README) |
| `Reviews/` | Independent review records for releases |
| `Scripts/` | Build script |
| `CLAUDE.md` | Development rules and notes (Japanese) |
| `DEVELOPMENT.md` | Older design notes, kept for reference; not maintained |

This snapshot is version 0.31.1. Earlier development labels such as `R19-v1` … `R31-OSFloor-v1` exist only in the maintainer's private records and are not published in this repository.

## Third-party components and licenses

COSCAM is licensed under the [Apache License 2.0](LICENSE). Third-party components, all under Apache-2.0:

| Component | How it is used | License file |
| --- | --- | --- |
| MediaPipe Tasks 0.10.21 (Common, Vision) | Downloaded into `Vendor/`, linked | `Vendor/MediaPipe/LICENSE`, `CosplayCamera/MediaPipe-LICENSE.txt` |
| MediaPipe Face Landmarker and Selfie Multiclass 256x256 models | Tracked in `CosplayCamera/`, bundled | `CosplayCamera/MediaPipe-LICENSE.txt` |
| Depth Anything V2 **Small**, Core ML (Apple), revision cfef6f6 | Tracked in `CosplayCamera/`, bundled | `CosplayCamera/DepthAnything-LICENSE.txt` |
| GoogleSignIn-iOS and its dependencies (AppAuth-iOS, GTMAppAuth, gtm-session-fetcher, GoogleUtilities, app-check, interop-ios-for-google-sdks, promises) | Swift Package Manager | In each package |

Only the Apache-2.0 *Small* Depth Anything V2 model is included. The Base, Large and Giant models are
licensed under CC-BY-NC-4.0 (non-commercial) and are not included; do not substitute them without
checking their license. The app shows the MediaPipe and Depth Anything license texts on its licenses screen.
See [NOTICE](NOTICE) for copyright notices and sources.

Godox and A2 are trademarks of their owner. This project is not affiliated with or endorsed by Godox.

## Current limitations

- Multi-flash capture is gated to machine `iPhone19,7` with iOS 27.0.1 or later, and the fire-timing
  constants were measured on iOS 27.0.1. Other devices are refused by design; supporting them requires new
  measurements, not just relaxing the gate.
- The multi-flash path is fixed at three A2 units.
- Capture, BLE and retry flows are verified only on real hardware; the host tests cover calculations and
  string-level wiring only (see `HostTests/README.md` for what is not tested).
- User-facing strings are in Japanese only.
- The A2 protocol is implemented from observed behaviour, not from a published specification, and may break
  with flash firmware updates.

## Contributing

- Do not loosen synchronization thresholds, timeouts or guards, and do not change guards to make tests
  pass. Propose such changes in an issue first.
- Never add code that re-sends a failed fire command (Time / Take) or force-clears a busy flash.
- Run `HostTests/run_all.sh` and `Scripts/build_unsigned.sh` before sending a change. If you change the
  number of checks in a suite, update the expected count in `HostTests/run_all.sh`.
- Behaviour that touches capture or BLE has to be checked on a real device; say in the pull request what
  was and was not tested on hardware.
- Do not commit signing teams, provisioning profiles, OAuth client IDs, tokens or the contents of `Vendor/`.
- Contributions are accepted under the Apache License 2.0.
