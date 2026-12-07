# Merge Request Template (Compatibility-Only)

> Copy this template into your Merge Request description and complete **every** section before requesting review. Unchecked or incomplete sections will cause the MR to be rejected.

---

## 1. Change Classification (Compatibility-Only Gate)

Select **exactly one**:
- [ ] **New Hardware / Protocol Compatibility Adapter** (`Packages/ERideKit/Sources/Plugin*`)
- [ ] **Existing Plugin Protocol / BLE Compatibility Bugfix**
- [ ] **Compatibility Tests, Hex Fixtures, or Compatibility Documentation Fix**

Mandatory confirmation:
- [ ] **I confirm this MR is strictly a compatibility change and is NOT a feature MR, core architecture change (`KERNEL_MODULES`), or main `App/` UI feature addition.**

---

## 2. Target Slot & Scope Summary

- **Hardware Slot** (select one):
  - [ ] Slot 1: `VehicleHeadPlugin`
  - [ ] Slot 2: `DisplayOutputPort`
  - [ ] Slot 3: `MotorControllerDriver`
  - [ ] Slot 4: `SmartBMSDriver`
  - [ ] N/A (Tests / Docs Only)
- **Target SwiftPM Module(s)**: `Packages/ERideKit/Sources/Plugin...` *(or `N/A (Docs Only)`)*
- **Protocol / Hardware Summary** *(put `N/A (Docs Only)` if documentation-only)*:
  - Hardware / protocol variant:
  - Public wire specification or user-owned hardware capture source:
  - Collision / `BLELinkProfile` isolation summary (UUIDs, `matchConfidence`, `excludedServiceUUIDs`):

---

## 3. Scope, Diff Size & Boundary Declaration

- **Files Changed**: `<total>` (`<production>` production / `<test>` test / `<docs>` docs)
- **Net Production Lines Changed**: `<added/modified LOC>` (excluding captured hex vectors)
- **Boundary Confirmations**:
  - [ ] `0` lines modified in `KERNEL_MODULES` (`ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`) *(or attach pre-approved maintainer reference: `N/A`)*
  - [ ] `0` UI feature additions in `App/` (`App/` changes: `0` files for bugfixes/tests/docs, or strictly mechanical `PluginRegistry` registration `<= 2` files / `<= 60` LOC)
  - [ ] Single-concern scope: 1 hardware plugin or 1 compatibility bugfix only

---

## 4. Clean-Room & `GPL-3.0-or-later` Attestation

- [ ] No files, logic, or constants were read, copied, or derived from `ref/` (including `ref/NinebotDash`), `reverse/`, or proprietary vendor binaries.
- [ ] No source code was copied from `AGPL-3.0` upstream projects; any wire protocol knowledge is clean-room `GPL-3.0-or-later` from public specs or user-owned captures.
- [ ] Zero changes to `ref/`, `reverse/`, `build/`, `Config/Local.xcconfig`, `.DS_Store`, `*.ipa`, `*.apk`, or `xcuserdata/`.
- [ ] Zero `DEVELOPMENT_TEAM` entries in `ERideKitDashBoard.xcodeproj/project.pbxproj`.

---

## 5. Architecture & Guard Checklist (`Tools/arch_guard.py`)

- [ ] `Plugin*` target depends **ONLY** on `ERideDomain` (and `CKCP` only if C KCP is required); zero cross-plugin or `UIKit`/`SwiftUI`/`CBCentralManager` imports.
- [ ] Zero `precondition(`, `preconditionFailure(`, `fatalError(`, `try!`, or `DispatchQueue...sync` / `queue.sync`.
- [ ] Zero `Data` integer subscripts or `.subdata(...)` in `Plugin*`; all frames converted to `[UInt8]` and tested with non-zero `startIndex` `Data.dropFirst(...)` slices.
- [ ] Any `sendRawHex` probe is strictly isolated inside `#if DEBUG ... #endif`; all secrets are stored in `SecretStoreProtocol` and registered via `RideLoggerProtocol.registerSecret(_:)`.
- [ ] Offline unit tests cover real/captured hex vectors, MTU splits, sentinel overflow, `CommandGuardPolicy` rejection matrix, `matchConfidence` collision rejection, and a deterministic **10,000-iteration fuzz test**.

---

## 6. Mandatory Verification Evidence

Run all 6 mandatory commands from the repository root and record exact exit codes and warning counts:

| Mandatory Verification Command | Exit Code | Warnings / Summary |
|---|---|---|
| `python3 Tools/arch_guard.py` | | |
| `python3 Tools/generate_project.py --check` | | |
| `python3 Tests/ERideKitE2ETests/run_e2e.py --mode infra` | | |
| `swift test --package-path Packages/ERideKit` | | |
| `xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` | | |
| `xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Release -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` | | |

Optional/recommended full E2E check (when requested by maintainers):
- `python3 Tests/ERideKitE2ETests/run_e2e.py --mode full` *(or `--mode swift` / `--mode xcode`)*: `<not run / exit code>`

Git hygiene check:
- `git status --short && git diff --name-only`: `<clean / listed files>`

---

## 7. AI Agent Attestation

- [ ] No AI coding agent was used, **OR**
- [ ] An AI coding agent assisted with this MR and **read `AGENTS.md` first**, followed `docs/PLUGIN_DEVELOPMENT_GUIDE.md` and `docs/MR_STANDARDS.md`, and executed every verification command in Section 6.
