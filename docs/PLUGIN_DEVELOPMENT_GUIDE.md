# Module & Plugin Development Guide

This guide defines the authoritative technical rules for implementing or fixing hardware compatibility plugins in `ERideKitDashBoard` (`ERideDash`). Every module change must obey the SwiftPM dependency walls, `ERideDomain` contracts, `Tools/arch_guard.py` rules, `Tools/generate_project.py` synchronization, and clean-room `GPL-3.0-or-later` provenance standards.

---

## 1. SwiftPM Package Topology (`Packages/ERideKit/Package.swift`)

`Packages/ERideKit` (`swift-tools-version: 5.9`, platforms `.iOS(.v16)` and `.macOS(.v13)`) contains **18 library products** and **17 standalone test targets** (zero `TEST_HOST`). Eleven libraries are `Plugin*` adapters. `PluginDisplayNinebot` is the only plugin that also depends on `CKCP`. `Package.swift` is the inventory:

```text
                       ┌──────────────────────┐
                       │     ERideDomain      │  (Pure Foundation; zero dependencies)
                       └──────────▲───────────┘
                                  │
        ┌─────────────────────────┼─────────────────────────┐
        │                         │                         │
   Kernel Planes             Plugin Modules            C Libraries
  (ERideRadio, ERideCore,   (11 Plugin* targets;      (CKCP — MIT,
   ERideRendering,           PluginDisplayNinebot      no Swift deps)
   ERideNavigation,          also depends on CKCP)
   ERidePreviewServer)
```

### Hard Dependency Rules
1. **Mandatory `Plugin*` Naming & `NO_UI_MODULES` Registration**: Every new adapter module under `Packages/ERideKit/Sources/` MUST use the `Plugin` prefix (`Plugin*`, so `Tools/arch_guard.py` Rule 4's `Sources/Plugin*` glob applies automatically) and MUST be added to `NO_UI_MODULES` in `Tools/arch_guard.py`.
2. **`Plugin*` targets MUST depend ONLY on `ERideDomain`** (plus `CKCP` only when wrapping the C KCP implementation).
3. **Zero cross-plugin dependencies**: `PluginA` MUST NEVER import `PluginB`.
4. **Zero kernel internals in plugins**: `Plugin*` targets MUST NEVER import `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, or `ERidePreviewServer`.
5. **Zero UI frameworks in plugins**: `Plugin*` targets MUST NEVER import `UIKit` or `SwiftUI`.
6. **Zero `CBCentralManager` in plugins**: Only `ERideRadio` (`BLERadioBroker`) may import/instantiate `CBCentralManager`.

---

## 2. The Four Hardware Slot Contracts (`ERideDomain`)

All hardware contracts live in `Packages/ERideKit/Sources/ERideDomain/{Ports,Capabilities,CommandGuard,TelemetryModels,VehicleProfile}.swift`.

| Slot | `PluginSlotKind` | Active Protocol | Host / Broker | `TelemetryDomain` |
|---|---|---|---|---|
| **Slot 1** | `.vehicleHead` | `VehicleHeadPlugin` (`Ports.swift:291-315`) | `AppContainer` + `BLERadioBrokerProtocol` | `.vehicleHead` |
| **Slot 2** | `.displayOutput` | `DisplayOutputPort` (`Ports.swift:492-512`) | `AppContainer` + `LocalNetworkContext` | N/A (display) |
| **Slot 3** | `.motorController` | `MotorControllerDriver` (`Ports.swift:323-346`) | `ERideCore.GenericControllerClient` | `.controller` |
| **Slot 4** | `.batteryAndRange` | `SmartBMSDriver` (`Ports.swift:363-385`) | `ERideCore.GenericBatteryClient` | `.batteryBMS` |

### 2.1 Slot 1 — `VehicleHeadPlugin`
- Manages BLE connection lifecycle via `BLERadioBrokerProtocol.openSession(slot: .vehicleHead, profile:permission:guardPolicy:)` (`Ports.swift:240`).
- **Pairing vs. Telemetry Isolation**: If a protocol includes pairing/write opcodes (such as `0x5C` in Ninebot), physically separate the read-only telemetry session (`BLELinkPermission.readOnlyTelemetry`) from any short-lived pairing session (`BLELinkPermission.explicitUserPairing`) so telemetry runtime code never contains pairing write logic.
- Optional capabilities (`Capabilities.swift`): `DisplayWakeCapability`, `NativeOverlayAppearanceCapability`, `FieldYieldSubscriber`.

### 2.2 Slot 2 — `DisplayOutputPort`
- Pure Foundation + system media/network frameworks (`VideoToolbox`, `AVFoundation`, `CoreImage`, `Network`, POSIX sockets).
- Declares `deliveryMode: DisplayDeliveryMode` (`.pushDriven(targetFps: Int)` or `.pullDriven`).
- Emits `DisplayStats` via `onStatsChanged` and dynamic resolution changes via `onScreenProfileChanged` (`DashScreenProfile`).
- **Host Display Wiring Note**: `AppContainer.bindDisplayCallbacks(_:)` (`App/Composition/AppContainer.swift`) already binds `onStatsChanged`, `onScreenProfileChanged`, `onDemandChanged`, `onPullFrameRequested`, and `onLog`. However, display startup in `AppContainer` still special-cases `NinebotDisplayPlugin.pluginID`, so enabling a new display plugin in `AppContainer` requires maintainer-approved host changes.

### 2.3 Slot 3 — `MotorControllerDriver`
- Stateless/lightweight protocol driver hosted by `ERideCore.GenericControllerClient` (`GenericControllerClient.swift:5-741`), which handles scanning, `BLERadioBrokerProtocol` leasing, `attemptToken` isolation, watchdog, backoff, and polling (`50...2000` ms).
- Implement `initialHandshakeCommands()`, `pollCommand(speedKmh:powerWatts:nowUptime:)`, `ingestNotification(data:characteristicUUID:timestamp:uptime:)`, and `resetSession()`.
- Optional capability: `AutoParamSyncCapability` (`Capabilities.swift:75-77`) to emit `AutoSyncedVehicleParams` (`polePairs`, `wheelDiameterInches`, `gearRatio`, `suggestedCircumferenceMeters`, `controllerModelName`).
- `GenericControllerClient.enrichPowerEvidence` automatically maps `linkProfile.isAlwaysPowered == true` to `.motionDerived` power evidence (`|powerWatts| >= 30` or `speed >= 2.0` or `rpm != 0`) and switched controllers to `.ignitionSwitched`.

### 2.4 Slot 4 — `SmartBMSDriver` vs. `BatteryPlugin`
- **Target `SmartBMSDriver` (`Ports.swift:363-385`)**: Hosted by `ERideCore.GenericBatteryClient` (`L7-671`), supporting both GATT polling (`100...10_000` ms) and passive BLE advertisement parsing (`ingestAdvertisement(_:uptime:)`).
- **`BatteryPlugin` (`Ports.swift:353-360`) is unused** in `ERideCore` and `App/` — do not target it for new BMS drivers.
- **Anti-False-Trigger Rule**: `GenericBatteryClient.emitSanitizedObservation` (`L587-602`) strictly overwrites every observation's `powerEvidence` to `PowerEvidence(..., state: .unknown, tier: .ineligible, reason: "bms_ineligible")`. BMS drivers must never assume they trigger auto-ride start.
- **Write Characteristic Note**: `GenericBatteryClient.sendCommand(_:)` (`L528`) writes to `driver.linkProfile.writeCharacteristicUUIDs.first`.
- `BatteryPackSpec` + `ERideCore.BatteryResolver` / `VoltageBatteryEstimator` always remain active for voltage-based SOC fallback (`20.0...135.0` V) and range calculation (`RangeCalculationMode`).

### 2.5 Configuration, Secrets, and Anti-Blind-Connect Rules
1. **Per-Plugin Config (`VehicleProfile.pluginConfigs[pluginID]`)**:
   - Store non-secret settings as a `Codable` struct serialized to JSON `Data` under `VehicleProfile.pluginConfigs[pluginID]`.
   - Use lossy field decoding (`try? container.decodeIfPresent(...)`) with sane defaults and numeric clamping so a missing or corrupt key never drops the rest of `VehicleProfile`.
2. **Secrets & Redaction**:
   - Store keys, tokens, and pairing credentials **exclusively** in `SecretStoreProtocol` (`loadProfileSecret` / `saveProfileSecret` / `deleteProfileSecret`), **NEVER** in `pluginConfigs`.
   - Immediately register every loaded/created secret string with `RideLoggerProtocol.registerSecret(_:)` so logs automatically redact it.
3. **Strict `matchConfidence` (Anti-Blind-Connect)**:
   - Return `100` when `boundPeripheralID == peripheral.id`.
   - For unbound discovery, **strictly reject (`return 0`) generic `FFF0`, `FFE0`, `FF00`, or `6E400001` devices** unless an explicit vendor name whitelist or verified manufacturer-data signature matches.
   - Populate `BLELinkProfile.excludedNameKeywords` and `excludedServiceUUIDs` defensively.

---

## 3. Radio Leases & Command Security (`ERideRadio` + `CommandGuard`)

1. **`DeviceLeaseTable` Exclusive Leases (`Packages/ERideKit/Sources/ERideRadio/DeviceLeaseTable.swift:5-106`)**:
   - Each physical peripheral `UUID` can be leased to at most one `BLESlotID` at a time.
   - `validateDiscoveredServices(_:for:profile:)` (`L86-105`) **hard-blocks restricted UART services (`6E400001` / `6E400001-*`, see `BLERadioTypes.swift:64-123`) on `.controller` and `.batteryBMS`** (`L91-96`).
2. **Fail-Closed `CommandGuardPolicy` (`Packages/ERideKit/Sources/ERideDomain/CommandGuard.swift:4-47`)**:
   - Use `DenyAllCommandGuardPolicy` for pure notify/read plugins.
   - For active-polling drivers, implement a closed `CommandGuardPolicy` whitelist validating header, length, opcode, and checksum under `BLELinkPermission.readOnlyTelemetry` (rejecting all write/config/FET-control opcodes).

---

## 4. Static Architecture Guard Compliance (`Tools/arch_guard.py` — All 7 Rules)

Every commit and MR MUST pass `python3 Tools/arch_guard.py` with exit code `0`.

### Module Groups (`Tools/arch_guard.py:25-41`)
- **`KERNEL_MODULES`**: `ERideDomain`, `ERideCore`, `ERideRadio`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`
- **`CORE_MODULES`**: `ERideDomain`, `ERideCore`
- **`NO_UI_MODULES`**: `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`, and all 11 current `Plugin*` modules (`PluginBatteryANTBMS`, `PluginBatteryDalyBMS`, `PluginBatteryJKBMS`, `PluginControllerFarDriver`, `PluginControllerLingbo`, `PluginVehicleNinebot`, `PluginVehicleM365`, `PluginVehicleOpenCAN`, `PluginDisplayNinebot`, `PluginDisplayZeeho`, `PluginDisplayOpenCast`; see `Tools/arch_guard.py`) *(new `Plugin*` modules must be added here)*

### Rule Reference Table

| # | Rule | Scope | Opt-Out Available? |
|---|---|---|---|
| **1** | **Kernel Zero-Vendor**: Bans `(ninebot\|lingbo\|segway\|zeeho\|fardriver\|yadea)`, `niu`, `Niu*` in code and string literals | `KERNEL_MODULES` | `arch-guard:allow` *(prohibited in compatibility MRs without explicit maintainer pre-approval; 0 usages in Phase 1)* |
| **2** | **Core Zero-UI/BLE/CG & No-UI Isolation**: `CORE_MODULES` bans `CoreBluetooth`, `UIKit`, `SwiftUI`, `CoreGraphics`; `NO_UI_MODULES` bans `UIKit`, `SwiftUI`; `CBCentralManager` banned everywhere except `ERideRadio` | `CORE_MODULES`, `NO_UI_MODULES`, `Sources/` + `App/` | **NO opt-out** |
| **3** | **Non-Test Crash Ban**: Bans `precondition(`, `preconditionFailure(`, `fatalError(`, `try!` | `Packages/ERideKit/Sources` + `App/` | `// arch-guard:allow` *(prohibited in compatibility MRs without explicit maintainer pre-approval; 0 usages in Phase 1)* |
| **4** | **`Plugin*` `Data` Integer Subscript Ban**: Scope-aware AST/token check banning `Data[i]`, `Data.SubSequence[i]`, and `.subdata(...)` across variables, properties, params, `[Data]`, `[K: Data]`, and closures | `Packages/ERideKit/Sources/Plugin*` | **NO opt-out** |
| **5** | **Non-Test Sync Dispatch Ban**: Bans `DispatchQueue(...).sync`, `DispatchQueue.*.sync`, `*queue*.sync` | `Packages/ERideKit/Sources` + `App/` | `arch-guard:allow` *(prohibited in compatibility MRs without explicit maintainer pre-approval; 0 usages in Phase 1)* |
| **6** | **`#if DEBUG` `sendRawHex` Isolation**: 3-valued Kleene evaluator (`DEBUG=False`) verifying `sendRawHex` is strictly unreachable in Release builds | `Packages/ERideKit/Sources` + `App/` | **NO opt-out** |
| **7** | **Project Sync & Zero `DEVELOPMENT_TEAM`**: Runs `Tools/generate_project.py --check` and checks `ERideKitDashBoard.xcodeproj/project.pbxproj` for `"DEVELOPMENT_TEAM"` | Whole repo / `.xcodeproj` | **NO opt-out** |

> **No Guard Suppressions in Compatibility MRs**: Introducing `// arch-guard:allow` suppression comments (Rules 1, 3, or 5) in compatibility MRs is **prohibited without explicit maintainer pre-approval** (zero usages exist in Phase 1 production or test Swift code).

### Safe Swift Parsing Patterns (Rule 4 & Slice Safety)

Always convert `Data` / `Data.SubSequence` to `[UInt8]` immediately before indexing, and never assume `slice.startIndex == 0`:

```swift
// FORBIDDEN in Plugin* (Rule 4 violation — integer subscript on Data / Data.SubSequence):
func badParse(_ frame: Data) -> UInt16? {
    guard frame.count >= 4, frame[0] == 0xAA else { return nil }
    let payload = frame.dropFirst(2)
    return UInt16(payload[0]) << 8 | UInt16(payload[1]) // crashes on slice startIndex != 0 AND fails Rule 4!
}

// REQUIRED in Plugin* (passes Rule 4 and handles non-zero startIndex slices safely):
func safeParse(_ frame: Data) -> UInt16? {
    let bytes = [UInt8](frame)
    guard bytes.count >= 4, bytes[0] == 0xAA else { return nil }
    let payload = Array(bytes.dropFirst(2))
    guard payload.count >= 2 else { return nil }
    return (UInt16(payload[0]) << 8) | UInt16(payload[1])
}
```

And if a plugin provides a debug raw-hex helper (`Rule 6`):

```swift
#if DEBUG
func sendRawHex(_ hex: String) {
    // Debug-only implementation; completely absent from Release binaries
}
#endif
```

---

## 5. App Wiring & Project Synchronization

- **Plugin Registration (`App/Composition/PluginRegistry.swift`)**:
  - Each plugin exposes `public static let pluginID` and `public static let settingsDescriptor = PluginSettingsDescriptor(...)`.
  - Register the descriptor in `PluginRegistry.allDescriptors` and instantiate via `makeVehicleHead(for:)`, `makeDisplayOutput(for:)`, `makeControllerDriver(for:)`, or `makeBatteryDriver(for:)`. The battery factory already constructs the JK, ANT, and Daly drivers.
- **Adding a New `Plugin*` SwiftPM Target**:
  1. Get a Draft MR approved first (`CONTRIBUTING.md`). Name the module under `Packages/ERideKit/Sources/` with the mandatory `Plugin` prefix (`Plugin*`, so `Tools/arch_guard.py` Rule 4's `Sources/Plugin*` glob applies automatically), and add the library product, target (depending only on `ERideDomain` / `CKCP`), and standalone test target in `Packages/ERideKit/Package.swift`.
  2. Add the target name to `NO_UI_MODULES` in `Tools/arch_guard.py`. That list already contains every current `Plugin*` target.
  3. Add the product name to `ERIDEKIT_PRODUCTS` in `Tools/generate_project.py` and regenerate:
     ```bash
     python3 Tools/generate_project.py
     python3 Tools/generate_project.py --check
     ```
  4. Keep `Tests/ERideKitE2ETests/Package.swift` and `Tests/ERideKitE2ETests/run_e2e.py` (`EXPECTED_LIBS`, `EXPECTED_TEST_TARGETS`, `expected_target_deps`) synchronized for any pre-approved new module.
  5. **Mechanical Target-List Registration Only**: Manifest-sync edits to `Tools/arch_guard.py` (`NO_UI_MODULES`), `Tools/generate_project.py` (`ERIDEKIT_PRODUCTS`), and `Tests/ERideKitE2ETests/{Package.swift,run_e2e.py}` (`EXPECTED_LIBS`, `EXPECTED_TEST_TARGETS`, `expected_target_deps`) are **strictly restricted to mechanical target-list registration entries** — weakening or altering any static guard rule, build check, or E2E assertion is **strictly prohibited**.
- **Host boundary**: do not mix broad `App/` refactors into a plugin MR (`docs/MR_STANDARDS.md`). Current host facts, which override older roadmap notes: `VehicleBuilderSheetView` already edits `batteryPluginID`; `PluginRegistry.makeBatteryDriver(for:)` constructs JK, ANT, and Daly; `AppContainer.bindDisplayCallbacks` assigns `onPullFrameRequested` and `onDemandChanged`; `GarageView.routeForPlugin` uses dedicated sheets only for Ninebot vehicle, Ninebot display, and Lingbo controller, and `genericPlugin` for every other id. Display startup still special-cases `NinebotDisplayPlugin.pluginID`. `onAutoParamsDiscovered` currently logs `controllerModelName` and does not write calibration.

---

## 6. Clean-Room & Offline Testing Requirements

### 6.1 Clean-Room Provenance (`GPL-3.0-or-later`)
- Never read, inspect, or copy `ref/` (including `ref/NinebotDash`), `reverse/`, proprietary apps, or `AGPL-3.0` source code.
- Document the public wire spec or hardware capture origin in the MR description (`docs/MR_TEMPLATE.md`).

### 6.2 Mandatory Offline Test Suite (`Packages/ERideKit/Tests/Plugin*Tests/`)
Every plugin test target MUST run deterministically offline under `swift test --package-path Packages/ERideKit` (zero network/hardware dependencies, zero `TEST_HOST`, using mocks for `BLERadioBrokerProtocol`, `BLELinkSessionProtocol`, `SecretStoreProtocol`, `RideLoggerProtocol`) and include:

1. **Real / Captured Hex Vector Tests**: Decode representative normal, fault, and edge-case hardware frames.
2. **Non-Zero `startIndex` Slice Safety Tests**: Pass `Data` slices such as `(Data([0xDE, 0xAD]) + payload).dropFirst(2)` into every parser entry point (modeled on `PluginDisplayNinebotTests.swift:99`).
3. **MTU Fragmentation & Garbage Resync Tests**: Feed partial chunks, noisy prefixes, and truncated tails.
4. **Sentinel / Overflow Sanitization Tests**: Verify `0xFFFF`, `Int16.min`, `NaN`, or out-of-range values never propagate invalid numbers or crash.
5. **`CommandGuardPolicy` Matrix Tests**: Assert all read-only whitelisted opcodes succeed under `.readOnlyTelemetry` and all write/control/config opcodes are `.rejected(...)`.
6. **`matchConfidence` Collision Tests**: Assert unbound generic `FFE0` / `FFF0` / `FF00` / `6E400001` peripherals without matching signatures return `0`.
7. **Deterministic 10,000-Iteration Fuzz Test**: Use a fixed-seed PRNG (`SeededPRNG`) to feed `10_000` random/mutated/truncated byte buffers into the parser with zero crashes or hangs (modeled on `PluginControllerLingboTests.swift:402` and `PluginVehicleNinebotTests.swift:1116`).
