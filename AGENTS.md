# AGENTS.md — External AI Agent Entry & Rulebook

> **Applies To**: All external developers' AI coding agents preparing code changes, patches, or Merge Requests (MRs) for `ERideKitDashBoard` (`ERideDash`).
> **Enforcement**: Non-compliance with any rule below is grounds for immediate rejection without merge.

---

## 1. Mandatory Pre-Work Reading Order

Before planning, writing code, modifying files, or submitting an MR, an AI agent **MUST** read these documents in exact order:

1. `AGENTS.md` *(this document)*
2. `CONTRIBUTING.md`
3. `docs/PLUGIN_DEVELOPMENT_GUIDE.md`
4. `docs/MR_STANDARDS.md`
5. `docs/MR_TEMPLATE.md`

### Authoritative baseline

Early design notes (`ARCHITECTURE`, `MULTI_VENDOR_ARCHITECTURE`, `NINEBOT_DEBUG_ANALYSIS`, `ROADMAP`) are **not in this repository**. Do not recreate them. A local `archive/` directory, if present, is gitignored and is not a source of truth.

Use these files instead:

- `Packages/ERideKit/Package.swift` (18 library products, 17 test targets; recount the file if this sentence drifts)
- `Tools/arch_guard.py`
- `Tools/generate_project.py`
- `App/`
- `README.md`
- `docs/PHASE2_ROADMAP.md`, `docs/PLUGIN_DEVELOPMENT_GUIDE.md`, `docs/MR_STANDARDS.md`, `docs/MR_TEMPLATE.md`

`docs/PHASE2_ROADMAP.md` is a planning record. Plugins already named in `Package.swift` are implemented. Do not build them again from the roadmap, and do not trust stale line numbers in that file without reopening the source.

### How to ask before changing code

A Merge Request is the only required public entry. Open a **Draft** MR for a new hardware plugin; that draft is the pre-approval. Open a normal MR for a protocol compatibility fix. Maintainer: `yutonger@agent.qq.com`. Details are in `CONTRIBUTING.md`.

---

## 2. Compatibility-Only Acceptance Policy (Zero-Tolerance Summary)

This repository **accepts compatibility code MRs ONLY**.

- **ACCEPTED**: Hardware/protocol compatibility adapters (`VehicleHeadPlugin`, `DisplayOutputPort`, `MotorControllerDriver`, `SmartBMSDriver`) and protocol/GATT/codec bugfixes strictly inside `Packages/ERideKit/Sources/Plugin*` and `Packages/ERideKit/Tests/Plugin*Tests` (plus strictly mechanical plugin registration after the Draft MR is approved).
- **REJECTED (Closed Without Merge)**:
  - Any **feature MR** (new core features, new riding/nav/server capabilities, new dashboard themes or UI widgets).
  - Any **core architecture change** to `KERNEL_MODULES` (`ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`).
  - Any **main `App/` UI feature addition**, ViewModel redesign, layout change, or unapproved `App/Composition/` / `App/Platform/` modification (`AppContainer.swift`, etc.).
  - Any **mixed MR** combining a compatibility fix with unrelated refactoring, formatting churn, or multi-vendor bundling.

See `docs/MR_STANDARDS.md` for exact scope/size limits and the Accepted vs. Rejected matrix.

---

## 3. Clean-Room & `GPL-3.0-or-later` Compliance

1. **Forbidden Paths (Never Read, List, Copy, Modify, or Commit)**:
   - `ref/` (especially `ref/NinebotDash`)
   - `reverse/`
   - `build/`
   - `Config/Local.xcconfig`
   - `.DS_Store`, `*.ipa`, `*.apk`, `xcuserdata/`
2. **No Proprietary / Non-Compatible Code Reuse**:
   - Do **not** read, decompile, copy, or derive code from `ref/NinebotDash` (`GPL-3.0-only + Section 7 NOTICE`), `reverse/`, proprietary vendor apps, or `AGPL-3.0` applications (such as `OpenCfMoto` / `CarAALink`).
   - All plugin protocol implementations MUST be clean-room `GPL-3.0-or-later` written strictly from publicly documented wire specifications, `GPL-3.0`-compatible open-source specs, or user-owned hardware captures.
3. **License & Signing Hygiene**:
   - Preserve `GPL-3.0-or-later` license compliance (`LICENSE`) and keep `Packages/ERideKit/Sources/CKCP/` (`MIT`, `KCP-LICENSE.txt`) isolated.
   - **NEVER** write or inject `DEVELOPMENT_TEAM` into `ERideKitDashBoard.xcodeproj/project.pbxproj`.

---

## 4. Hard Architecture & Safety Rules (Agent Do / Don't Checklist)

Every agent MUST obey all 7 static rules enforced by `Tools/arch_guard.py`:

- **DO NOT** modify `KERNEL_MODULES` (`ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`) **OR ANY file under `App/`** (including `App/Composition/AppContainer.swift`, `App/Platform/`, `App/ViewModels/`, and `App/UI/`) in compatibility MRs — except strictly mechanical plugin descriptor/factory registration in `App/Composition/PluginRegistry.swift` for pre-approved new adapters (`<= 2` files and `<= 60` net lines changed, matching `docs/MR_STANDARDS.md`).
- **DO NOT** introduce `// arch-guard:allow` suppression comments (Rules 1, 3, or 5) in compatibility MRs without explicit maintainer pre-approval (zero usages exist in Phase 1 production or test Swift code).
- **DO NOT** introduce vendor identifiers (`ninebot`, `lingbo`, `segway`, `zeeho`, `fardriver`, `yadea`, `niu`) into `KERNEL_MODULES` (Rule 1 — string literals are checked too).
- **DO NOT** import `UIKit`, `SwiftUI`, `CoreBluetooth`, or `CoreGraphics` in `CORE_MODULES` (`ERideDomain`, `ERideCore`); **DO NOT** import `UIKit` or `SwiftUI` in `NO_UI_MODULES` (`ERideRendering`, `ERideNavigation`, `ERidePreviewServer`, `Plugin*`); **NEVER** instantiate `CBCentralManager` outside `ERideRadio` (Rule 2 — zero opt-outs).
- **DO** ensure every `Plugin*` module uses the `Plugin` prefix (`Plugin*`, registered in `NO_UI_MODULES` in `Tools/arch_guard.py`) and depends **ONLY** on `ERideDomain` (plus `CKCP` only if C KCP is strictly required) — zero cross-plugin imports (`PluginA -> PluginB` is forbidden).
- **DO NOT** use `precondition(`, `preconditionFailure(`, `fatalError(`, or `try!` in non-test code (Rule 3).
- **DO NOT** index `Data` or `Data.SubSequence` with integer subscripts or `.subdata(...)` in `Packages/ERideKit/Sources/Plugin*` — always convert to `[UInt8](data)` first (Rule 4 — zero opt-outs).
- **DO NOT** use `DispatchQueue(...).sync` or `queue.sync` in non-test code (Rule 5).
- **DO** wrap any raw-hex debug probe (`sendRawHex`) strictly inside `#if DEBUG ... #endif` so Release builds compile zero references (Rule 6 — zero opt-outs).
- **DO** register all credentials/tokens in `SecretStoreProtocol` and `RideLoggerProtocol.registerSecret(_:)` (never store secrets in `VehicleProfile.pluginConfigs`).
- **DO** keep `ERideKitDashBoard.xcodeproj` synchronized via `Tools/generate_project.py` with zero `DEVELOPMENT_TEAM` (Rule 7 — zero opt-outs).
- **DO** include deterministic offline unit tests, non-zero `startIndex` `Data.dropFirst(...)` slice tests, `CommandGuardPolicy` rejection tests, `matchConfidence` collision tests, and a **10,000-iteration fuzz test** in `Packages/ERideKit/Tests/Plugin*Tests/`.

---

## 5. Mandatory Pre-Submission Verification Gate

Before marking work complete or submitting an MR, an AI agent **MUST** execute all 6 mandatory commands below from the repository root, confirm exit code `0` and `0` compiler warnings, and paste verbatim results into the MR description formatted per `docs/MR_TEMPLATE.md`:

```bash
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check
python3 Tests/ERideKitE2ETests/run_e2e.py --mode infra
swift test --package-path Packages/ERideKit
xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Release -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

*(Optional / recommended for full E2E validation when requested by maintainers: `python3 Tests/ERideKitE2ETests/run_e2e.py --mode full`, or `--mode swift` / `--mode xcode`.)*

Also verify Git hygiene before submitting:

```bash
git status --short
git diff --name-only
```

Confirm zero staged/tracked files in `ref/`, `reverse/`, `build/`, `Config/Local.xcconfig`, `.DS_Store`, `*.ipa`, `*.apk`, or `xcuserdata/`, and confirm `docs/MR_TEMPLATE.md` is completed in full.
