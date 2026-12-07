# Merge Request (MR) Standards & Compatibility-Only Policy

This document governs all Merge Requests (MRs) submitted to `ERideKitDashBoard` (`ERideDash`) across any Git hosting platform. Its purpose is to enforce strict architectural hygiene, protect the microkernel from feature bloat, and guarantee deterministic clean-room builds.

---

## 1. Compatibility-Only Acceptance Policy

At the current project stage, `ERideKitDashBoard` accepts **compatibility code MRs ONLY**.

| Category | Status | Examples |
|---|---|---|
| **New hardware / protocol compatibility adapter** | **ACCEPTED** | A clean-room `VehicleHeadPlugin`, `DisplayOutputPort`, `MotorControllerDriver`, or `SmartBMSDriver` inside `Packages/ERideKit/Sources/Plugin*` + `Packages/ERideKit/Tests/Plugin*Tests`, plus strictly mechanical `PluginRegistry` registration if pre-approved. |
| **Protocol / BLE compatibility bugfix** | **ACCEPTED** | Frame parsing fix, CRC/checksum fix, BLE service/characteristic UUID fix, MTU reassembly fix, `matchConfidence` anti-collision fix, or `CommandGuardPolicy` tightening inside an existing `Plugin*` module. |
| **Compatibility tests & doc fixes** | **ACCEPTED** | Offline unit tests, captured hex replay fixtures, 10k-iteration fuzz tests, or documentation corrections for plugin compatibility. |
| **New core features** | **REJECTED** | New riding modes, cloud sync, social/account features, new navigation providers, new HTTP server endpoints, new dashboard themes or widgets unrelated to a plugin's `DashScreenProfile`. |
| **Core architecture changes** | **REJECTED** | Redesigning `ERideDomain` ports, `ERideCore` (`AutoRideSessionController`, `FieldArbiter`, `TelemetryHub`, `BatteryResolver`, `RideHistoryStore`), `ERideRadio` (`BLERadioBroker`, `DeviceLeaseTable`), `ERideRendering`, `ERideNavigation`, or `ERidePreviewServer`. |
| **Main `App/` UI feature additions** | **REJECTED** | Adding tabs, redesigning `MainDashboardView`, `FullscreenDashboardView`, `SettingsSheetView`, `RideDetailView`, `NavigationSheetView`, `ViewModels/`, or introducing UI features unrelated to plugin binding. |
| **Mixed / bundled MRs** | **REJECTED** | Combining a compatibility fix with unrelated refactoring, formatting churn, or multiple hardware vendors in a single MR. |
| **Clean-room / hygiene violations** | **REJECTED** | Any MR touching `ref/`, `reverse/`, `build/`, `Config/Local.xcconfig`, `.DS_Store`, `*.ipa`, `*.apk`, `xcuserdata/`, or adding `DEVELOPMENT_TEAM` to `ERideKitDashBoard.xcodeproj/project.pbxproj`. |

> **Rule**: If a compatibility plugin requires a missing host or kernel capability (for example, writing `AutoSyncedVehicleParams` into `VehicleProfile.calibration`; `AppContainer` currently only logs the controller model name), **do not** bundle that rewrite into the plugin MR. Say so in the Draft MR before modifying `KERNEL_MODULES` or `App/` UI. Pull-frame callbacks and the Slot 4 BMS picker already exist; do not treat the roadmap's older "not wired" notes as current.

---

## 2. Scope, Boundary & Diff Size Guardrails

Every MR must obey the **Single-Concern Rule**: **1 MR = 1 hardware plugin adapter OR 1 compatibility bugfix**.

### 2.1 Core & `App/` Churn Guardrail

- **Compatibility Bugfix MR (existing plugin)**:
  - `KERNEL_MODULES` (`ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`): **0 lines changed**.
  - `App/`: **0 files changed**.
- **New Hardware Adapter MR**:
  - `KERNEL_MODULES`: **0 lines changed**.
  - `App/`: **<= 2 files** and **<= 60 net lines** changed, strictly confined to mechanical registration in `App/Composition/PluginRegistry.swift` (and a minimal plugin sheet hook only if pre-approved; all other `App/` files including `App/Composition/AppContainer.swift`, `App/Platform/`, `App/ViewModels/`, and `App/UI/` must remain unchanged).
  - **Naming & Guard Requirement**: Every new adapter module under `Packages/ERideKit/Sources/` MUST use the `Plugin` prefix (`Plugin*`, so `Tools/arch_guard.py` Rule 4's `Sources/Plugin*` glob applies automatically) and MUST be added to `NO_UI_MODULES` in `Tools/arch_guard.py`.
  - **Mechanical Manifest Sync Only**: When adding a pre-approved new `Plugin*` SwiftPM target, edits to `Packages/ERideKit/Package.swift`, `Tools/arch_guard.py` (`NO_UI_MODULES`), `Tools/generate_project.py` (`ERIDEKIT_PRODUCTS`), regenerated `ERideKitDashBoard.xcodeproj`, and `Tests/ERideKitE2ETests/{Package.swift,run_e2e.py}` (`EXPECTED_LIBS`, `EXPECTED_TEST_TARGETS`, `expected_target_deps`) are **strictly restricted to mechanical target-list registration entries**. Weakening or altering any static guard rule, build check, or E2E assertion is **strictly prohibited**.

### 2.2 Diff Size Caps

Exceeding any cap below requires **explicit maintainer pre-approval and a documented split plan** prior to submission:

| MR Type | Production Swift Size Cap | File Count Cap | Test Code Allowance |
|---|---|---|---|
| **Compatibility Bugfix / Patch** | `<= 300` changed lines *(excluding captured hex fixtures)* | `<= 8` files | Unit/fuzz tests sized as needed |
| **New Hardware Plugin Adapter** | `<= 1,500` production Swift lines *(split into Codec + Driver/Session + Tests if larger)* | `<= 15` production files | Test files may exceed cap to accommodate full vector + 10k fuzz coverage |

### 2.3 Zero-Warning & Clean-Room Gate

- **Zero compiler warnings** across `swift test --package-path Packages/ERideKit` and both Debug and Release `xcodebuild` builds.
- **Zero `arch_guard.py` violations** across all 7 rules (`Tools/arch_guard.py`).
- **Zero clean-room violations** (`ref/`, `reverse/`, proprietary code, or `AGPL-3.0` code reuse).

---

## 3. Mandatory Verification Command Suite

Contributors and AI agents MUST run all 6 mandatory repository commands below from the repository root before submitting any MR and paste their exit codes/results into `docs/MR_TEMPLATE.md`:

### 3.1 Architecture Guard & Xcode Project Sync

```bash
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check
```

- Expected: exit code `0`, all 7 rules `PASS`, and `[generate_project --check] OK: ERideKitDashBoard.xcodeproj is synchronized.`

### 3.2 SwiftPM Unit & 10,000-Iteration Fuzz Suite

```bash
swift test --package-path Packages/ERideKit
```

- Expected: exit code `0`, all test targets pass with `0` compiler warnings.

### 3.3 iOS Simulator Debug & Release Zero-Warning Builds

```bash
xcodebuild build \
  -project ERideKitDashBoard.xcodeproj \
  -scheme ERideKitDashBoard \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project ERideKitDashBoard.xcodeproj \
  -scheme ERideKitDashBoard \
  -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO
```

- Expected: both exit `0` with `** BUILD SUCCEEDED **` and `0` Swift/Clang warnings.

### 3.4 End-to-End Verification Gate (`Tests/ERideKitE2ETests/run_e2e.py`)

`--mode infra` is **mandatory** (the 6th required pre-submission verification command):

```bash
python3 Tests/ERideKitE2ETests/run_e2e.py --mode infra
```

*(Optional / recommended for full E2E validation when requested by maintainers — infra + standalone E2E Swift tests + Debug/Release xcodebuild & Release symbol audit)*:

```bash
python3 Tests/ERideKitE2ETests/run_e2e.py --mode full
# Or targeted sub-modes: --mode swift / --mode xcode
```

### 3.5 Git & Signing Hygiene Check

```bash
git status --short
git diff --name-only
```

Confirm:
- Zero tracked or staged files matching `ref/`, `reverse/`, `build/`, `Config/Local.xcconfig`, `.DS_Store`, `*.ipa`, `*.apk`, or `xcuserdata/`.
- Zero occurrences of `DEVELOPMENT_TEAM` in `ERideKitDashBoard.xcodeproj/project.pbxproj`.

---

## 4. Rejection & Split Procedure

- **Immediate Rejection (Closed Without Merge)**:
  - Feature MRs, core architecture MRs, main UI feature MRs (or unapproved `App/` modifications outside `App/Composition/PluginRegistry.swift`), clean-room/license violations, `DEVELOPMENT_TEAM` leaks, unapproved `// arch-guard:allow` suppressions, weakening/altering static guard rules or E2E assertions, non-`Plugin*` adapter modules, or MRs failing any command in Section 3.
- **Split Requested Before Review**:
  - MRs combining multiple hardware plugins, exceeding diff size caps without pre-approval, or bundling formatting/cleanup outside the target plugin directory.

---

## 5. Using `docs/MR_TEMPLATE.md`

This repository keeps `docs/MR_TEMPLATE.md` host-agnostic so it works on any Git forge. Contributors and AI agents should copy `docs/MR_TEMPLATE.md` directly into the Merge Request description; repository maintainers may optionally symlink or configure their preferred Git host to point at `docs/MR_TEMPLATE.md`.

Pre-approval happens on the MR itself. A new plugin MR stays in **Draft** until a maintainer replies. A compatibility fix to an existing plugin does not need a draft. Maintainer: `yutonger@agent.qq.com`.
