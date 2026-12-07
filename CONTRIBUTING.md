# Contributing to ERideKitDashBoard

Thank you for your interest in `ERideKitDashBoard` (`ERideDash`). This guide is platform-neutral and applies to all human contributors and AI-assisted Merge Requests (MRs) regardless of Git hosting platform.

---

## 1. Documentation Navigation Hub

Read the documents relevant to your role before starting work:

- **`AGENTS.md`**: Mandatory first-read entry point and rulebook for external AI coding agents.
- **`docs/PLUGIN_DEVELOPMENT_GUIDE.md`**: Technical module boundaries, `ERideDomain` 4-slot contracts, `Tools/arch_guard.py` 7 rules, `Tools/generate_project.py`, and offline/fuzz test requirements.
- **`docs/MR_STANDARDS.md`**: Compatibility-only acceptance policy, scope/size guardrails, rejection criteria, and required verification commands.
- **`docs/MR_TEMPLATE.md`**: Copy-pasteable, platform-neutral Merge Request checklist and verification evidence template.
- **`docs/PHASE2_ROADMAP.md`**: Planning record. Treat `Packages/ERideKit/Package.swift` as the list of plugins that already exist. Do not re-implement those plugins from the roadmap.

> Early design notes are not published. Do not look for `docs/ARCHITECTURE.md`, `docs/MULTI_VENDOR_ARCHITECTURE.md`, `docs/NINEBOT_DEBUG_ANALYSIS.md`, or `docs/ROADMAP.md`, and do not recreate them. The source of truth is `Packages/ERideKit/Package.swift`, `Tools/arch_guard.py`, `Tools/generate_project.py`, `App/`, `README.md`, and the documents listed above.

---

## 2. Project License & Clean-Room Rules

- **Overall License**: `GNU General Public License v3.0 or later` (`GPL-3.0-or-later`), see `LICENSE`.
- **Bundled C Library**: `Packages/ERideKit/Sources/CKCP/` wraps `skywind3000/kcp` under the `MIT` license (`Packages/ERideKit/Sources/CKCP/KCP-LICENSE.txt`) via a pure module map (zero bridging header).
- **Upstream Attributions**: `PluginDisplayNinebot` acknowledges `xmz28/CarWithin` and `xmz28/ninebot_pro` (`GPL-3.0-or-later`) for streaming packetization/encoding references, and OpenNinebot / NinebotKey community documentation for Enc2 BLE protocol references.
- **Clean-Room Requirement**:
  - Never inspect, copy, or derive code from local excluded directories (`ref/`, especially `ref/NinebotDash`, or `reverse/`), proprietary OEM binaries, or `AGPL-3.0` upstream applications.
  - All contributions MUST be clean-room `GPL-3.0-or-later` implementations derived from publicly documented wire specifications, `GPL-3.0`-compatible specs, or user-owned hardware captures.

---

## 3. Authoritative Repository Layout

```text
ERideKitDashBoard/
├── AGENTS.md                            # External AI agent entry & rulebook
├── CONTRIBUTING.md                      # This contributor guide
├── LICENSE                              # GPL-3.0-or-later
├── README.md                            # Project overview & quick commands
├── ERideKitDashBoard.xcodeproj/         # Generated deterministically by Tools/generate_project.py
├── Packages/ERideKit/                   # SwiftPM microkernel + plugins (iOS 16+ / macOS 13+)
│   ├── Package.swift                    # 18 library products + 17 standalone test targets
│   ├── Sources/
│   │   ├── CKCP/                        # MIT C KCP + KCP-LICENSE.txt
│   │   ├── ERideDomain/                 # Pure Foundation contracts, 4D ports, CommandGuard
│   │   ├── ERideRadio/                  # Sole CBCentralManager, DeviceLeaseTable, BLELinkSession
│   │   ├── ERideCore/                   # GenericControllerClient, GenericBatteryClient, FieldArbiter, BatteryResolver, AutoRide
│   │   ├── ERideRendering/              # DashScreenProfiles, ReactiveLayout, themes
│   │   ├── ERideNavigation/             # Cycling navigation & weather alerts
│   │   ├── ERidePreviewServer/          # Token-authenticated local MJPEG preview server
│   │   └── Plugin*/                     # 11 adapters; the inventory is Package.swift
│   └── Tests/                           # 17 standalone XCTest targets (zero TEST_HOST)
├── App/                                 # Thin 5-Tab iOS SwiftUI host shell
│   ├── Composition/                     # AppContainer, PluginRegistry, SlotPeripheralBindings
│   ├── Platform/                        # BackgroundKeepAlive, LocationMotionProvider, Notifications
│   ├── ViewModels/                      # Session, Telemetry, Garage, Calibration, Navigation, History
│   └── UI/                              # 5-Tab SwiftUI views & plugin settings sheets
├── Config/
│   ├── Base.xcconfig                    # PRODUCT_BUNDLE_IDENTIFIER = com.eridekit.dashboard
│   └── Local.xcconfig.example           # Copy to Local.xcconfig for local device signing
├── Tools/
│   ├── arch_guard.py                    # 7 static architecture & compliance rules
│   └── generate_project.py              # Reproducible .xcodeproj generator (--check)
├── Tests/ERideKitE2ETests/              # End-to-end verification suite (run_e2e.py)
└── docs/
    ├── PHASE2_ROADMAP.md                # Phase 2 multi-option hardware roadmap
    ├── PLUGIN_DEVELOPMENT_GUIDE.md      # Plugin module guidelines
    ├── MR_STANDARDS.md                  # Compatibility-only MR rules & size limits
    └── MR_TEMPLATE.md                   # Platform-neutral MR template
```

---

## 4. Compatibility-Only Contribution Scope

At the current stage, this repository accepts **compatibility code MRs only**:

- **Welcome**:
  - New clean-room hardware/protocol compatibility adapters within `Packages/ERideKit/Sources/Plugin*` (Slot 1 `VehicleHeadPlugin`, Slot 2 `DisplayOutputPort`, Slot 3 `MotorControllerDriver`, Slot 4 `SmartBMSDriver`) and corresponding `Packages/ERideKit/Tests/Plugin*Tests`.
  - Protocol parsing bugfixes, CRC/checksum corrections, BLE UUID/write-mode fixes, `CommandGuardPolicy` tightening, and compatibility documentation improvements.
- **Not Accepted (Closed Without Merge)**:
  - New core features, `KERNEL_MODULES` (`ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`) architecture changes, main `App/` UI feature additions, or mixed refactoring MRs.

See `docs/MR_STANDARDS.md` for full acceptance/rejection boundaries and diff size limits.

---

## 5. Local Development & Signing Setup

This repository **never** commits `DEVELOPMENT_TEAM` into `ERideKitDashBoard.xcodeproj/project.pbxproj`. For local physical-device builds, copy the example config (already ignored by `.gitignore`):

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig` locally to set your `DEVELOPMENT_TEAM` and optional `PRODUCT_BUNDLE_IDENTIFIER`. Never stage or commit:

- `Config/Local.xcconfig`
- `ref/`
- `reverse/`
- `build/`
- `.DS_Store`, `*.ipa`, `*.apk`, `xcuserdata/`, `__pycache__/`, `*.py[cod]`

---

## 6. Step-by-Step Merge Request Workflow

1. **Create a focused topic branch** from the target branch (`main`): one hardware plugin or one compatibility bugfix per MR.
2. **Follow `docs/PLUGIN_DEVELOPMENT_GUIDE.md`**: keep `Plugin*` isolated to `ERideDomain` (plus `CKCP` only if needed), obey all 7 `Tools/arch_guard.py` rules, and add offline unit/slice/10,000-iteration fuzz tests.
3. **Run all 6 mandatory verification commands** from `docs/MR_STANDARDS.md` (from the repository root):
   - `python3 Tools/arch_guard.py`
   - `python3 Tools/generate_project.py --check`
   - `python3 Tests/ERideKitE2ETests/run_e2e.py --mode infra`
   - `swift test --package-path Packages/ERideKit`
   - `xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
   - `xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Release -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
   - *(Optional / recommended for full E2E validation when requested by maintainers)*: `python3 Tests/ERideKitE2ETests/run_e2e.py --mode full` (or `--mode swift` / `--mode xcode`)
4. **Verify Git hygiene**: check `git status --short` and `git diff --name-only` to ensure no forbidden paths or `DEVELOPMENT_TEAM` edits are included.
5. **Complete `docs/MR_TEMPLATE.md`**: copy and fill out every section of `docs/MR_TEMPLATE.md` in your MR description.

---

## 7. AI-Assisted Contributions

If you use an AI coding assistant or autonomous agent to prepare an MR, you **MUST** instruct it to read `AGENTS.md` first and satisfy every verification command and checklist item in `docs/MR_STANDARDS.md` and `docs/MR_TEMPLATE.md`. Contributors remain personally responsible for clean-room provenance, license compliance, and all submitted changes.

---

## 8. Contact, Draft MRs, and Pre-Approval

A Merge Request is enough. There is no separate ticket system to clear first.

- **Protocol / codec / UUID compatibility fix** in an existing `Plugin*`: open a normal MR and fill in `docs/MR_TEMPLATE.md`.
- **New hardware plugin**: open the MR as a **Draft**. The draft is the pre-approval request. In the description, name the slot, the public wire spec or capture you used, and the BLE UUIDs you will claim. Wait for a maintainer reply on that MR before marking it ready or expanding it into host registration.
- **Something the plugin cannot do without a kernel or `App/` change**: say so in the Draft MR. Do not silently edit `KERNEL_MODULES` or unrelated `App/` UI.

Maintainer: `yutonger@agent.qq.com`.
