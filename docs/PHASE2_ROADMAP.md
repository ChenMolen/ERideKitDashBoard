# ERideKitDashBoard Phase 2 Multi-Option Roadmap

> **Document Status**: Planning record, not an inventory. `Packages/ERideKit/Package.swift` is the inventory: **18 library products**, **17 test targets**, **11 `Plugin*` modules**.
> **Already implemented** (do not build these again): `PluginVehicleM365`, `PluginVehicleOpenCAN`, `PluginDisplayZeeho`, `PluginDisplayOpenCast`, `PluginControllerFarDriver`, `PluginBatteryJKBMS`, `PluginBatteryANTBMS`, `PluginBatteryDalyBMS`, plus the original `PluginVehicleNinebot`, `PluginDisplayNinebot`, and `PluginControllerLingbo`.
> **Line numbers in this file are historical.** Re-open the source before editing. Corrections in §2.2 override older sentences further down.
> **License & Clean-Room Policy**: Strict **`GPL-3.0-or-later`** clean-room compliance. All Phase 2 modules MUST be implemented from publicly documented wire specifications, user-owned hardware captures, or `GPL-3.0`-compatible open-source firmware specs. It is **strictly forbidden** to inspect, copy, or derive code from `ref/` (including `ref/NinebotDash`), `reverse/`, proprietary vendor apps, or `AGPL-3.0` upstream applications (e.g., `OpenCfMoto` / `CarAALink` source code — wire-protocol specs only).

---

## 1. Executive Summary & Scope Boundary

Phase 1 established the vendor-neutral microkernel (`ERideDomain`, `ERideRadio`, `ERideCore`, `ERideRendering`, `ERideNavigation`, `ERidePreviewServer`). Later commits landed the plugins named in the status block above. Slot 4 is no longer an empty shell: `GenericBatteryClient` hosts `PluginBatteryJKBMS`, `PluginBatteryANTBMS`, and `PluginBatteryDalyBMS`.

The option sections below remain useful for candidates that are **not** in `Package.swift` (`PluginVehicleSIGLEV`, `PluginDisplayRTSP`, `PluginControllerVESC`, `PluginControllerSIGPower`, `PluginBatteryJBDBMS`) and for collision / clean-room notes on the plugins that already landed. A landed option is marked in its heading.

---

## 2. Phase 1 Architecture Matrix & Host Integration Prerequisites

### 2.1 Four-Slot `ERideDomain` Port Matrix

| Slot | `PluginSlotKind` | Active `ERideDomain` Port | Hosted By | `BLESlotID` & `TelemetryDomain` | Power Evidence Policy |
|---|---|---|---|---|---|
| **Slot 1** | `.vehicleHead` | `VehicleHeadPlugin` (`Ports.swift:291`) | `AppContainer` directly (`BLERadioBrokerProtocol`) | `.vehicleHead` / `.vehicleHead` | `.ignitionSwitched` (only on verified vehicle-on / unlocked state; never blind connect) |
| **Slot 2** | `.displayOutput` | `DisplayOutputPort` (`Ports.swift:492`) | `AppContainer` (`DisplayFrame` pump / pull) | Wi-Fi / LAN (`LocalNetworkContext`) | `.displayLink` (optional, gated by `AutoRidePolicy.allowDisplayLinkPowerEvidence`) |
| **Slot 3** | `.motorController` | `MotorControllerDriver` (`Ports.swift:323`) | `ERideCore.GenericControllerClient` | `.controller` / `.controller` | `.ignitionSwitched` on active frame or `.motionDerived` when `isAlwaysPowered == true` |
| **Slot 4** | `.batteryAndRange` | `SmartBMSDriver` (`Ports.swift:363`) *(note: `BatteryPlugin` at `L353` is unused)* | `ERideCore.GenericBatteryClient` + `BatteryResolver` | `.batteryBMS` / `.batteryBMS` | **Forced `.ineligible`** by `GenericBatteryClient.emitSanitizedObservation` (`L587-602`) |

### 2.2 Host and tooling facts

Re-checked against the current tree. These override older "not wired yet" sentences later in this file.

1. **`DeviceLeaseTable` & Restricted UART Service Isolation (`Packages/ERideKit/Sources/ERideRadio/DeviceLeaseTable.swift:86-105`, `BLERadioTypes.swift:64-123`)**
   - `DeviceLeaseTable.validateDiscoveredServices(_:for:profile:)` enforces `blockRestrictedUART = (slot == .controller || slot == .batteryBMS)`.
   - `BLERadioUUID.isRestrictedUARTService` blocks `6E400001` and `6E400001-*` (covering both Nordic NUS `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` and Ninebot NUS `6E400001-0000-0000-006E-696E65626F74`) on `.controller` and `.batteryBMS`.
   - **Impact**: Permitted on `.vehicleHead` (Option 1B), but **blocked on `.controller`** (affects stock VESC NUS in Option 3B unless bridged or explicitly extended via a future `ERideRadio` opt-in seam).

2. **Display pipeline (`App/Composition/AppContainer.swift`)**
   - `bindDisplayCallbacks` assigns `onStatsChanged`, `onScreenProfileChanged`, `onDemandChanged`, `onPullFrameRequested`, and `onLog`. Pull callbacks are wired. `PluginDisplayZeeho` and `PluginDisplayOpenCast` already exist.
   - Display startup still special-cases `NinebotDisplayPlugin.pluginID`. A new display plugin is not automatic; extending that path is a separate maintainer-approved host change.

3. **Slot 4 picker and battery factory**
   - `VehicleBuilderSheetView` already binds a BMS picker to `batteryPluginID`.
   - `PluginRegistry.makeBatteryDriver(for:)` constructs `PluginBatteryJKBMS`, `PluginBatteryANTBMS`, and `PluginBatteryDalyBMS`. It returns `nil` only for an unknown id.
   - `GarageView.routeForPlugin` opens dedicated sheets only for Ninebot vehicle, Ninebot display, and Lingbo controller. Every other plugin id uses `genericPlugin`.
   - `GenericBatteryClient.sendCommand` still writes `writeCharacteristicUUIDs.first`. That limitation still matters for multi-characteristic BMS hardware.

4. **`Tools/arch_guard.py` `NO_UI_MODULES`**
   - The list is explicit and already names every current `Plugin*` target, not only the original three.
   - A new `Plugin*` library must still be appended. Do not weaken the rule.

5. **Manifest synchronization**
   - `Tools/generate_project.py` `ERIDEKIT_PRODUCTS` must match `Package.swift`.
   - `Tests/ERideKitE2ETests/run_e2e.py` asserts the current `EXPECTED_LIBS`, `EXPECTED_TEST_TARGETS`, and `expected_target_deps`, not a frozen Phase 1 subset.
   - A new module still requires the same mechanical updates in `Package.swift`, `generate_project.py`, `arch_guard.py`, `PluginRegistry.swift`, and `Tests/ERideKitE2ETests/{Package.swift,run_e2e.py}`.

---

## 3. Slot 1 — `VehicleHeadPlugin` Options (Vehicle Head / Body Telemetry)

All Slot 1 candidates conform to `VehicleHeadPlugin` (`ERideDomain/Ports.swift:291-315`), acquire leases on `BLESlotID.vehicleHead` via `BLERadioBrokerProtocol`, emit `TelemetryObservation` with `TelemetryDomain.vehicleHead`, persist non-secret settings in `VehicleProfile.pluginConfigs[pluginID]` via lossy `Codable`, and store any credentials exclusively in `SecretStoreProtocol` registered with `RideLoggerProtocol.registerSecret(_:)`.

### Option 1A: Open Vehicle CAN-over-BLE / ESP32 Bridge (`PluginVehicleOpenCAN`) — Landed

- **Proposed `pluginID`**: `"vehicle.open_can"`
- **Target Hardware & Closed-OEM Strategy**:
  - Supports open-source ESP32/STM32 CAN-bus-to-BLE gateways (SLCAN / GVRET / compact CBOR or binary CAN frame notifications) connected to a vehicle's CAN-H / CAN-L bus.
  - **Closed OEM Policy (Niu, Yadea, etc.)**: Closed commercial OEM heads that employ proprietary authenticated/encrypted BLE handshakes without public wire specifications **must not** be guessed, reverse-engineered into this repository, or adapted from proprietary binaries. Unless the OEM or community publishes an open clean-room specification, closed OEMs should be integrated strictly via **Option 1A** (tapping public or user-observed CAN telemetry through an open bridge).
- **`ERideDomain` Mapping**:
  - `VehicleHeadPlugin`: `linkProfile` uses `BLESlotID.vehicleHead` with a **dedicated custom 128-bit service/characteristic UUID** (explicitly avoiding `FFE0`, `FFF0`, and `6E400001`).
  - `CommandGuardPolicy`: `DenyAllCommandGuardPolicy` by default (pure read-only CAN telemetry broadcast; optional bridge filter configuration gated behind `.explicitUserPairing` if ever added).
  - `TelemetryObservation`: populates `vehicleMainPowerOn`, `speedKmh`, `batteryPercent`, `batteryVoltageVolts`, `estimatedRangeKm`, `tirePressure` (`TirePressureReading`), and `powerEvidence` (`Tier.ignitionSwitched`, `.on` only when vehicle ignition/bus-active CAN frame is verified).
  - `VehicleProfile.pluginConfigs["vehicle.open_can"]`: lossy `Codable` DBC/frame-profile preset selector and CAN baud/endianness config.
- **Collision Risks & Mitigations**:
  - Dedicated 128-bit bridge UUID avoids collisions with `FFF0` (`LingboControllerDriver`), `FFE0` (FarDriver/BMS), and `6E400001` (Ninebot/M365).
  - `matchConfidence(for:)` requires exact custom 128-bit advertised service UUID or bound `UUID` (returning `0` for generic peripherals).
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — 100% open protocol specification; zero proprietary secrets or third-party copyleft conflicts.
- **Prerequisites**: Standard module registration (`Package.swift`, `generate_project.py`, `arch_guard.py`, `PluginRegistry`, `run_e2e.py`).

### Option 1B: Xiaomi M365 / Ninebot Legacy Unencrypted & Legacy Auth BLE (`PluginVehicleM365`) — Landed

- **Proposed `pluginID`**: `"vehicle.m365"`
- **Target Hardware & Public Specification**:
  - Xiaomi M365 / Pro / 1S / Essential / Mi 3 and legacy Ninebot `55 AA` / `5A A5` scooter dashboards documented in public community specifications (`CamiAlfa/M365-BLE-PROTOCOL`, `ScooterHacking` open protocol docs).
- **`ERideDomain` Mapping**:
  - `VehicleHeadPlugin`: `BLESlotID.vehicleHead` (note: `DeviceLeaseTable` **permits** `6E400001` on `.vehicleHead`).
  - `BLELinkProfile`: Nordic UART `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` (TX `6E400002`, RX `6E400003`), `excludedServiceUUIDs` / `matchConfidence` tuned so it does not match Ninebot Enc2 devices.
  - `CommandGuardPolicy`: Closed read-only command whitelist (`0x20`/`0x21`/`0x22` register reads for speed, battery %, voltage, error/mode status). Any optional pairing/Mi-Auth flow must use a separate short-lived pairing policy gated by `.explicitUserPairing` (mirroring `NinebotCommandPolicy` isolation), never mixed into passive telemetry, with keys stored in `SecretStoreProtocol` and registered via `RideLoggerProtocol.registerSecret(_:)`.
  - `PowerEvidence`: `.ignitionSwitched` derived from explicit scooter mode/unlocked register, never solely from BLE connection presence.
  - `VehicleProfile.pluginConfigs["vehicle.m365"]`: lossy `Codable` frame variant (`55 AA` vs `5A A5`) and poll cadence.
- **Collision Risks & Mitigations**:
  - **High collision risk with `PluginVehicleNinebot`** on `6E400001-B5A3-F393-E0A9-E50E24DCCA9E`.
  - Mitigation: `matchConfidence(for:)` checks manufacturer data signature and device name prefixes (`MIScooter`, `M365`, `NB-`) and scores strictly lower than `PluginVehicleNinebot` on Enc2 manufacturer bytes; users select `vehiclePluginID = "vehicle.m365"` explicitly in `VehicleProfile`.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — built solely from public `M365-BLE-PROTOCOL` / `ScooterHacking` specs; **never** read or reuse `ref/NinebotDash`.
- **Prerequisites**: Standard module registration + optional pairing sheet hook if a Mi-Auth variant is supported. See §2.2 before touching host sheets or credential summary. Slot 1 is not hardwired to `NinebotVehicleSheetView` for every plugin id.

### Option 1C: Bluetooth SIG Standard Cycling / LEV GATT (`PluginVehicleSIGLEV`)

- **Proposed `pluginID`**: `"vehicle.sig_lev"`
- **Target Hardware & Public Specification**:
  - Standard Bluetooth SIG Fitness Machine (`0x1826`), Cycling Speed & Cadence (`0x1816`), Cycling Power (`0x1818`), Battery Service (`0x180F`), and Device Information (`0x180A`) compatible e-bikes, LEVs, and open-source cycling computers.
- **`ERideDomain` Mapping**:
  - `VehicleHeadPlugin`: `BLESlotID.vehicleHead`, `BLELinkProfile` subscribing to SIG standard notify/read characteristics (`0x2AD2` Indoor Bike Data, `0x2A5B` CSC Measurement, `0x2A63` Cycling Power Measurement, `0x2A19` Battery Level).
  - `CommandGuardPolicy`: `DenyAllCommandGuardPolicy` (zero outbound control writes; pure notify/read).
  - `PowerEvidence`: Careful scoping — if the SIG BLE peripheral stays powered while parked, `VehicleProfile.pluginConfigs["vehicle.sig_lev"]` exposes an `isAlwaysPowered` toggle so `PowerEvidence` emits `.motionDerived` (speed/cadence > 0) rather than false `.ignitionSwitched` `.on`.
- **Collision Risks & Mitigations**:
  - Zero proprietary UUID collisions (uses official 16-bit SIG GATT UUIDs).
  - If the user also configures `PluginControllerSIGPower` (Option 3C) on Slot 3, `DeviceLeaseTable` prevents the same physical `UUID` from being leased twice simultaneously (`acquireLease` returns `false`).
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — 100% open Bluetooth SIG GATT specifications.
- **Prerequisites**: Standard module registration only. See §2.2. `refreshCredentialSummary` already has a non-Ninebot branch.

---

## 4. Slot 2 — `DisplayOutputPort` Options (External Dashboard Projection)

All Slot 2 candidates conform to `DisplayOutputPort` (`ERideDomain/Ports.swift:492-512`), are pure Foundation + system media frameworks (zero `UIKit` / `SwiftUI` / `CoreBluetooth` per `arch_guard.py` Rule 2), inspect `LocalNetworkContext` (`Ports.swift:252-286`), and configure `DashScreenProfile` (`ScreenAndThemeModels.swift:135-163`).

### Option 2A: Zeeho / CFMoto PXC Reverse-TCP Projection (`PluginDisplayZeeho`) — Landed

- **Proposed `pluginID`**: `"display.zeeho_pxc"`
- **Target Hardware & Wire Protocol**:
  - CFMoto / Zeeho PXC smart motorcycle/scooter dashboards using UDP/TCP `10930` probe discovery, reverse TCP connections on `10922` / `10711` / `10710`, RSA-2048 HUID handshake (via `Security` / `CryptoKit`), `0x10` screen-resolution negotiation, and `0x0072` frame-pull requests.
- **`ERideDomain` Mapping**:
  - `DisplayOutputPort`: `deliveryMode = .pullDriven` (unlike `PluginDisplayNinebot` which is `.pushDriven`).
  - Dynamic `DashScreenProfile`: `0x10` negotiation emits `onScreenProfileChanged(newProfile)` into `AppContainer`, triggering `ERideRendering` (`ReactiveLayout`) to rescale the `848x480` reference canvas automatically.
  - Frame delivery: incoming `0x0072` pull triggers `onPullFrameRequested?()`, encoding the returned `DisplayFrame` (`nativeBuffer` / `pixelData`) and pushing via reverse TCP socket.
  - `DisplayStartConfig.pluginConfigData` / `VehicleProfile.pluginConfigs["display.zeeho_pxc"]`: lossy `Codable` port/probe overrides and RSA/HUID session parameters (device identity secrets in `SecretStoreProtocol`, registered with `RideLoggerProtocol`).
  - `matchesNetworkContext(_:)`: verifies active Wi-Fi hotspot / PXC subnet (`LocalNetworkContext.wifiIP`).
- **Collision Risks & Mitigations**:
  - Avoids UDP `5012` / `5013` used by `PluginDisplayNinebot`; `probeReachability` checks `10930` only when `"display.zeeho_pxc"` is active.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High (Spec-Only)** — Must be implemented strictly from **publicly documented PXC wire-protocol specifications**. Do **NOT** copy source code from `AGPL-3.0` upstream apps (`OpenCfMoto`, `CarAALink`) and **NEVER** inspect `ref/NinebotDash`.
- **Prerequisites (Mandatory Host Work)**:
  1. Wire `onPullFrameRequested` and `onDemandChanged` in `AppContainer.bindDisplayCallbacks(_:)` (`AppContainer.swift:746-763`).
  2. Add a `.pullDriven` render path alongside `startRenderPumpTimer` (`AppContainer.swift:1044-1125`).
  3. Generalize `AppContainer.activateProfile`, `reloadActiveProfileInPlace`, `maybeProbeDisplayReachability`, and `startStreaming` off `NinebotDisplayPlugin.pluginID` / `NinebotDisplayConfig`.

### Option 2B: Open Companion WebSocket / MJPEG Display (`PluginDisplayOpenCast`) — Landed

- **Proposed `pluginID`**: `"display.open_cast"`
- **Target Hardware & Wire Protocol**:
  - Any browser, Android tablet, Raspberry Pi, or ESP32-S3 display receiving JPEG/MJPEG or binary WebSocket frames over local Wi-Fi / iPhone Personal Hotspot (RFC 6455 WebSocket / HTTP `multipart/x-mixed-replace`).
- **`ERideDomain` Mapping**:
  - `DisplayOutputPort`: `deliveryMode = .pushDriven(targetFps: config.targetFPS)`.
  - `DashScreenProfile`: selectable from `DashScreenProfiles.allPresets` (`compact480x272`, `standard848x480`, `wide1024x600`, `ultraWide1024x480`) or custom `DashScreenProfile` stored in `VehicleProfile.pluginConfigs["display.open_cast"]`.
  - `matchesNetworkContext(_:)`: uses `LocalNetworkContext.preferredLocalIP`; respects `allowReusePort` and random/user-configured listening port.
- **Collision Risks & Mitigations**:
  - Port collision risk with `ERidePreviewServer` (`HTTPPreviewServer` on port `8080` default). Mitigation: default `PluginDisplayOpenCast` to a distinct port (e.g., `8848`) and surface `DisplayStats.portConflictDetected = true` if bind fails.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — 100% open IETF standards (`RFC 6455` / MJPEG over TCP/Network.framework).
- **Prerequisites**: Generalize `AppContainer` display lifecycle (`startStreaming`, `maybeProbeDisplayReachability`, `reloadActiveProfileInPlace`, `cachedDisplayConfig`) off `NinebotDisplayPlugin.pluginID`.

### Option 2C: Standard RTP / RTSP H.264 Streamer (`PluginDisplayRTSP`)

- **Proposed `pluginID`**: `"display.rtsp"`
- **Target Hardware & Wire Protocol**:
  - Off-the-shelf Android head units, CarPlay-style Linux receivers, VLC/FFplay, or embedded GStreamer dashboards accepting standard `RTSP/1.0` (`RFC 2326`) control + `RTP` H.264 (`RFC 6184` FU-A NAL packetization) over UDP/TCP.
- **`ERideDomain` Mapping**:
  - `DisplayOutputPort`: `deliveryMode = .pushDriven(targetFps: config.targetFPS)`.
  - `DisplayFrame`: consumes zero-copy `nativeBuffer` (`CVPixelBuffer`) via `VideoToolbox` (`VTCompressionSession`) H.264 Annex-B encoder (clean-room Apple framework usage, mirroring `PluginDisplayNinebot`'s pure-Foundation encoder pattern without sharing code across plugins).
  - `DashScreenProfile`: preset or custom dimensions encoded into SDP `a=fmtp` / SPS/PPS parameters.
- **Collision Risks & Mitigations**:
  - Uses configurable unprivileged RTSP port (e.g., `8554`) to avoid iOS privileged-port issues (`554`) and avoid `5012`/`5013` or `8080` collisions.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — open IETF `RFC 2326` + `RFC 6184` + Apple `VideoToolbox`.
- **Prerequisites**: Same `AppContainer` display generalization as Option 2B.

---

## 5. Slot 3 — `MotorControllerDriver` Options (FOC / Motor Controller)

All Slot 3 candidates conform to `MotorControllerDriver` (`ERideDomain/Ports.swift:323-346`), are hosted inside `ERideCore.GenericControllerClient` (`BLESlotID.controller`, `TelemetryDomain.controller`), and enforce a fail-closed `CommandGuardPolicy` at `.readOnlyTelemetry` permission.

### Option 3A: FarDriver FOC Controller (`PluginControllerFarDriver`) — Landed

- **Proposed `pluginID`**: `"controller.fardriver"`
- **Target Hardware & Public Specification**:
  - FarDriver / Nanjing Yuanqu (`ND72xxx` / `ND84xxx` / `ND96xxx`) BLE dongles using `0xAA` telemetry frames and table-driven 16-bit CRC (`0x3C` / `0x7F` seed) over `FFE0` / `FFE1`, documented in public open-source specs (`jackhumbert/fardriver-controllers`, `bobecek79/ESP32-Fardriver-BLE-Reader`).
- **`ERideDomain` Mapping**:
  - `MotorControllerDriver`: `linkProfile` with `slotID: .controller`, `serviceUUIDs: ["FFE0"]`, `notifyCharacteristicUUIDs: ["FFE1"]`, `writeCharacteristicUUIDs: ["FFE1"]`, `excludedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "6E400001-0000-0000-006E-696E65626F74"]`.
  - **`AutoParamSyncCapability`** (`ERideDomain/Capabilities.swift:75-77`): FarDriver config frames carry pole pairs, wheel size, gear ratio, and model ID — the driver emits `AutoSyncedVehicleParams` via `onAutoParamsDiscovered` into `ERideCore.CapabilityRouter` (`AppContainer` registers the driver directly with `CapabilityRouter` at `App/Composition/AppContainer.swift:703`, not `GenericControllerClient`). Note that `AppContainer` `onAutoParamsDiscovered` currently only logs `params.controllerModelName` without applying `polePairs`, `wheelDiameterInches`, `gearRatio`, or `suggestedCircumferenceMeters` to `VehicleProfile.calibration` (automatic calibration profile mutation would be a separate host follow-up if desired).
  - `CommandGuardPolicy`: Read-only policy allowing only FarDriver read/keepalive packets (or `DenyAllCommandGuardPolicy` in passive broadcast mode), strictly rejecting parameter-write / throttle-override opcodes.
  - `VehicleProfile.pluginConfigs["controller.fardriver"]`: lossy `Codable` `polePairs` override, wheel-circumference fallback, and `whitelistedNameKeywords`.
- **Collision Risks & Mitigations**:
  - **High `FFE0` Collision**: `FFE0` is shared by JK BMS, ANT BMS, YYBMS, and generic UART dongles.
  - **Mitigation**: Mirror `LingboControllerDriver.matchConfidence` — return `100` for `boundPeripheralID == peripheral.id`, require explicit name whitelist (`FARD`, `FD`, `YQ`) + `excludedNameKeywords` (`JK-`, `ANT-`, `DL-`, `JBD`), and **return `0` for unbound generic `FFE0` peripherals** without a matching name token.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — public community protocol documentation.
- **Status**: implemented and registered. See §2.2. `onAutoParamsDiscovered` still only logs `controllerModelName` and does not write calibration.

### Option 3B: VESC Open-Source Controller (`PluginControllerVESC`)

- **Proposed `pluginID`**: `"controller.vesc"`
- **Target Hardware & Public Specification**:
  - VESC 4 / VESC 6 / Flipsky / Spintend controllers running open-source `vedderb/bldc` (`GPL-3.0`) binary protocol (`0x02`/`0x03` start byte, payload length, command ID `COMM_FW_VERSION = 0`, `COMM_GET_VALUES = 4`, `COMM_GET_MCCONF = 14`, CRC16-CCITT, `0x03` terminator).
- **`ERideDomain` Mapping**:
  - `MotorControllerDriver` + optional `AutoParamSyncCapability` (mapping `COMM_GET_MCCONF` motor poles / wheel diameter / gear ratio to `AutoSyncedVehicleParams`).
  - `CommandGuardPolicy`: Strict read-only policy allowing ONLY `COMM_FW_VERSION (0)`, `COMM_GET_VALUES (4)`, `COMM_GET_VALUES_SELECTIVE (50)`, and read-only config queries; **blocking all `COMM_SET_*` / duty / current / brake commands**.
  - `PowerEvidence`: `GenericControllerClient.enrichPowerEvidence` handles `.ignitionSwitched` or `.motionDerived` (`isAlwaysPowered` configurable for bench/always-on VESC packs).
- **Critical Restriction — `DeviceLeaseTable` `6E400001` Block & Two Integration Paths**:
  - Stock VESC BLE modules (nRF51/nRF52) advertise Nordic NUS **`6E400001-B5A3-F393-E0A9-E50E24DCCA9E`**, which **`DeviceLeaseTable.validateDiscoveredServices` (`L91-96`) + `BLERadioUUID.isRestrictedUARTService` (`BLERadioTypes.swift:64-123`) hard-blocks on `.controller`**.
  - **Path 1 (Zero Core Changes — Non-NUS Bridge)**: Use an ESP32/HM-10/custom GATT VESC BLE bridge exposing a non-`6E400001` service UUID (e.g., `FFE0` or dedicated 128-bit UUID) with strict `matchConfidence` (`VESC` whitelist + `boundPeripheralID`). Works within Phase 1 `ERideRadio` boundaries untouched.
  - **Path 2 (Future `ERideRadio` Core Seam — Maintainer-Approved Phase 2 Infrastructure)**: Extend `BLELinkProfile` + `DeviceLeaseTable.validateDiscoveredServices` with an explicit `allowNordicUARTWhenBound: Bool` opt-in for `.controller` only when `boundPeripheralID` is explicitly user-bound AND never leased by `.vehicleHead` (preserving Ninebot `6E400001-0000-0000-006E-696E65626F74` isolation).
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — `vedderb/bldc` is `GPL-3.0` (compatible with `GPL-3.0-or-later`).
- **Prerequisites**: Standard module registration (Path 1) or a maintainer-approved `ERideRadio` opt-in seam (Path 2). See §2.2. A non-Lingbo controller already uses `genericPlugin`, not `LingboControllerSheetView`.

### Option 3C: Bluetooth SIG Cycling Power / FTMS Controller Telemetry (`PluginControllerSIGPower`)

- **Proposed `pluginID`**: `"controller.sig_power"`
- **Target Hardware & Public Specification**:
  - E-bikes, mid-drive torque/power sensors, and open LEV drivetrains exposing Bluetooth SIG `0x1818` (Cycling Power Service), `0x1826` (FTMS), and `0x1816` (CSC).
- **`ERideDomain` Mapping**:
  - `MotorControllerDriver`: `BLELinkProfile(slotID: .controller, ..., isAlwaysPowered: true)` so `GenericControllerClient.enrichPowerEvidence` produces `.motionDerived` power evidence (`|powerWatts| >= 30` or `speed >= 2.0 km/h` or `rpm != 0`).
  - `CommandGuardPolicy`: `DenyAllCommandGuardPolicy`.
  - `initialHandshakeCommands() -> []`, `pollCommand(...) -> nil` (pure GATT notifications).
- **Collision Risks & Mitigations**:
  - Zero vendor UUID collision; `DeviceLeaseTable` prevents double-leasing the same peripheral UUID across Slot 1 (Option 1C) and Slot 3 (Option 3C).
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — 100% open Bluetooth SIG GATT specs.
- **Prerequisites**: Standard module registration only. See §2.2.

---

## 6. Slot 4 — `SmartBMSDriver` Options (Smart BMS & Battery/Range)

### 6.1 Architecture Clarification (`SmartBMSDriver` vs `BatteryPlugin` vs `BatteryResolver`)

- **`SmartBMSDriver` (`ERideDomain/Ports.swift:363-385`)** is the **active Phase 1-tested Slot 4 driver contract**, hosted by **`ERideCore.GenericBatteryClient`** (`L7-671`). It supports both connected GATT polling (`initialHandshakeCommands`, `pollCommand(nowUptime:)`, `ingestNotification`) and passive BLE advertisement decoding (`ingestAdvertisement(_:uptime:)`).
- **`GenericBatteryClient.emitSanitizedObservation` (`L587-602`)** strictly overwrites `obs.powerEvidence` on every emitted observation to `PowerEvidence(..., state: .unknown, tier: .ineligible, reason: "bms_ineligible")` so an always-on BMS never false-triggers auto-ride start.
- **`BatteryPlugin` (`ERideDomain/Ports.swift:353-360`)** is currently an **unused** legacy/alternative protocol in `ERideDomain`; Phase 2 BMS drivers MUST target `SmartBMSDriver`.
- **`BatteryPackSpec` + `BatteryResolver` + `VoltageBatteryEstimator` (`ERideCore/BatteryResolver.swift`)** remain **always active** in `ERideCore` regardless of whether a `SmartBMSDriver` is configured, providing decoupled voltage-SOC estimation and `RangeCalculationMode` (`dynamicMeasuredWhPerKm`, `fixedWhPerKm`, `vehicleReported`).

### Option 4A: JK / Jikong Smart BMS (`PluginBatteryJKBMS`) — Landed

- **Proposed `pluginID`**: `"battery.jk_bms"`
- **Target Hardware & Public Specification**:
  - JK-B2A / JK-BD6A / JK-PB active-balancer BMS over `FFE0` / `FFE1` (`55 AA EB 90` telemetry frames, `4E 57` / `AA 55 90 EB` read-only info requests), documented in public `syssi/esphome-jk-bms` (`GPL-3.0`) and `batmon-ha` specs.
- **`ERideDomain` Mapping**:
  - `SmartBMSDriver` hosted by `GenericBatteryClient` (`BLESlotID.batteryBMS`, `TelemetryDomain.batteryBMS`, `PowerEvidence.tier = .ineligible`).
  - `CommandGuardPolicy`: closed read-only whitelist (`0x96` device info / `0x97` cell & pack data); rejects MOSFET charge/discharge/balancer write commands.
  - Emits `batteryVoltageVolts`, `batteryPercent`, `lineCurrentAmps`, `powerWatts`, `controllerTempC` / `diagnostics` (MOS/battery temps, cell min/max delta mV).
- **Collision Risks & Mitigations**:
  - **High `FFE0` collision** with FarDriver (3A) and ANT BMS (4B). Mitigation: `matchConfidence` requires `JK-` / `JIKONG` / `JK_` name token or `boundPeripheralID == peripheral.id`, plus `excludedNameKeywords` (`FARD`, `FD`, `ANT-`) and `excludedServiceUUIDs: ["6E400001*"]`.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — `syssi/esphome-jk-bms` (`GPL-3.0`) & public `55 AA EB 90` spec.
- **Status**: implemented. The Slot 4 picker and `PluginRegistry.makeBatteryDriver(for:)` already construct this driver. Do not add them again.
- **Still required for a plugin that is not in `Package.swift`**: mechanical registration in `Package.swift`, `generate_project.py`, `arch_guard.py`, and `run_e2e.py`. `GenericBatteryClient.sendCommand` still writes only `writeCharacteristicUUIDs.first`.

### Option 4B: ANT Smart BMS (`PluginBatteryANTBMS`) — Landed

- **Proposed `pluginID`**: `"battery.ant_bms"`
- **Target Hardware & Public Specification**:
  - ANT BMS (`7E A1` new protocol and `AA 55` legacy protocol over `FFE0` / `FFE1` and hardware variants exposing `FFE2`/`FFE4`), documented in `syssi/ant-bms-ble` (`GPL-3.0`, `PROTOCOL.md`).
- **`ERideDomain` Mapping**:
  - `SmartBMSDriver` via `GenericBatteryClient` (`PowerEvidence.tier = .ineligible`).
  - `CommandGuardPolicy`: read-only whitelist (`0x7E 0xA1 0x01 ...` status/device info; legacy `DB DB 00 00 00 00` read frame); blocks all protection-threshold writes and FET switches.
  - `VehicleProfile.pluginConfigs["battery.ant_bms"]`: lossy `Codable` frame-family selector (`auto` / `7EA1` / `AA55`).
- **Collision Risks & Mitigations**:
  - **`FFE0` collision**: Mitigate via `ANT-BMS` / `ANT` name whitelist + `boundPeripheralID`.
  - **Multi-characteristic write note**: Verified in `ERideCore/GenericBatteryClient.swift:528` that `sendCommand(_:)` always writes to `driver.linkProfile.writeCharacteristicUUIDs.first`. Hardware variants requiring fallback across `FFE1` vs `FFE2` either expose distinct preset profiles or require a minor `GenericBatteryClient` multi-write-characteristic fallback check.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — `syssi/ant-bms-ble` (`GPL-3.0`) public spec.
- **Status**: implemented. `sendCommand` still writes `writeCharacteristicUUIDs.first`; confirm that is enough before changing `GenericBatteryClient`.

### Option 4C: Daly Smart BMS (`PluginBatteryDalyBMS`) — Landed

- **Proposed `pluginID`**: `"battery.daly_bms"`
- **Target Hardware & Public Specification**:
  - Daly Smart BMS UART-over-BLE (`FFF0`, `FFF1` notify, `FFF2` write) using 13-byte `0xA5` host frames (`0x90`–`0x98`) and newer `0xD2` Modbus-RTU frames, documented in `syssi/esphome-daly-bms` (`GPL-3.0`).
- **`ERideDomain` Mapping**:
  - `SmartBMSDriver` via `GenericBatteryClient` (`PowerEvidence.tier = .ineligible`).
  - `BLELinkProfile`: `slotID: .batteryBMS`, `serviceUUIDs: ["FFF0"]`, `notifyCharacteristicUUIDs: ["FFF1"]`, `writeCharacteristicUUIDs: ["FFF2"]`.
  - `CommandGuardPolicy`: closed read-only whitelist (`0x90` pack V/I/SOC, `0x91` min/max cell V, `0x92` min/max temp, `0x93` MOSFET status, `0x94` status, `0x95` cell voltages, `0x98` fault flags); blocks `0xD9`/`0xDA` FET control and `0x21`/`0x50` parameter writes.
- **Collision Risks & Mitigations**:
  - **High `FFF0` collision with `LingboControllerDriver`** (`FFF0` / `FFF1` / `FFF2`).
  - **Mitigation**: `matchConfidence` requires `DL-` / `DALY` / `BMS` name prefix or `boundPeripheralID == peripheral.id`, excludes `LB` / `LINGBO`, and `DeviceLeaseTable` ensures a leased `.controller` peripheral cannot simultaneously lease to `.batteryBMS`.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — `syssi/esphome-daly-bms` (`GPL-3.0`) public spec.
- **Status**: implemented. See §2.2. `sendCommand` still writes `writeCharacteristicUUIDs.first`.

### Option 4D: JBD / Xiaoxiang / Overkill Solar Smart BMS (`PluginBatteryJBDBMS`)

- **Proposed `pluginID`**: `"battery.jbd_bms"`
- **Target Hardware & Public Specification**:
  - Jiabaida (JBD) / Xiaoxiang / Overkill Solar BMS (`FF00`, `FF01` notify, `FF02` write) using `0xDD A5 03 00 FF FD 77` (basic info) and `0xDD A5 04 00 FF FC 77` (cell voltages), documented in `OverkillSolarBMS/Comm_Protocol_Documentation` and `syssi/esphome-jbd-bms`.
- **`ERideDomain` Mapping**:
  - `SmartBMSDriver` via `GenericBatteryClient` (`PowerEvidence.tier = .ineligible`).
  - `CommandGuardPolicy`: read-only whitelist (`0x03`, `0x04`, `0x05` hardware version); blocks `0xDD 0x5A` write mode (`0xE1` MOS control, register writes).
  - Supports multi-packet `0xDD ... 0x77` reassembly across BLE MTU splits (20-byte chunks) inside `[UInt8]` buffer.
- **Collision Risks & Mitigations**:
  - `FF00` is occasionally used by non-BMS UART modules (e.g., some controllers); mitigate with `JBD` / `xiaoxiang` / `LLT` / `SMART-BMS` name whitelist + `boundPeripheralID`.
- **Clean-Room `GPL-3.0-or-later` Feasibility**: **High** — public JBD / Overkill Solar protocol documentation.
- **Prerequisites**: not implemented. Add a new `makeBatteryDriver` case and the mechanical registration lists. Do not rebuild the Slot 4 picker. `sendCommand` still writes `writeCharacteristicUUIDs.first`.

---

## 7. Cross-Option Comparison Summary

| Slot | Candidate Module | `pluginID` | Port / Capabilities | Transport / UUID | Primary Risk | Clean-Room `GPL-3.0-or-later` |
|---|---|---|---|---|---|---|
| **1** | `PluginVehicleOpenCAN` | `vehicle.open_can` | `VehicleHeadPlugin` | Custom 128-bit BLE CAN bridge | Closed OEMs require bridge hardware | Yes (100% open) |
| **1** | `PluginVehicleM365` | `vehicle.m365` | `VehicleHeadPlugin` | `6E400001` (`55 AA` / `5A A5`) | Ninebot Enc2 `6E400001` collision | Yes (public M365 spec; no `ref/`) |
| **1** | `PluginVehicleSIGLEV` | `vehicle.sig_lev` | `VehicleHeadPlugin` | SIG `0x1826`/`0x1816`/`0x1818`/`0x180F` | Always-on peripheral power evidence | Yes (SIG GATT) |
| **2** | `PluginDisplayZeeho` | `display.zeeho_pxc` | `DisplayOutputPort` (`.pullDriven`) | UDP `10930` + Rev-TCP `10922`/`10711`/`10710` | Landed; display startup still special-cases Ninebot | Yes (spec-only; no AGPL copy) |
| **2** | `PluginDisplayOpenCast` | `display.open_cast` | `DisplayOutputPort` (`.pushDriven`) | WebSocket / MJPEG (`LocalNetworkContext`) | Port `8080` conflict with PreviewServer | Yes (RFC 6455 / MJPEG) |
| **2** | `PluginDisplayRTSP` | `display.rtsp` | `DisplayOutputPort` (`.pushDriven`) | RTSP `8554` + RTP H.264 | VideoToolbox SPS/PPS timing | Yes (RFC 2326 / 6184) |
| **3** | `PluginControllerFarDriver` | `controller.fardriver` | `MotorControllerDriver` + `AutoParamSyncCapability` | `FFE0`/`FFE1` (`0xAA` + CRC16) | `FFE0` collision vs BMS plugins | Yes (public community spec) |
| **3** | `PluginControllerVESC` | `controller.vesc` | `MotorControllerDriver` (+ `AutoParamSyncCapability`) | Non-NUS bridge OR `6E400001` seam | `DeviceLeaseTable` blocks NUS on `.controller` | Yes (`vedderb/bldc` GPL-3.0) |
| **3** | `PluginControllerSIGPower` | `controller.sig_power` | `MotorControllerDriver` (`isAlwaysPowered`) | SIG `0x1818`/`0x1826`/`0x1816` | Overlap with Slot 1 SIG if same UUID | Yes (SIG GATT) |
| **4** | `PluginBatteryJKBMS` | `battery.jk_bms` | `SmartBMSDriver` (`.ineligible`) | `FFE0`/`FFE1` (`55 AA EB 90`) | Landed; `FFE0` collision (Slot 4 picker wired) | Yes (`esphome-jk-bms` GPL-3.0) |
| **4** | `PluginBatteryANTBMS` | `battery.ant_bms` | `SmartBMSDriver` (`.ineligible`) | `FFE0` (`FFE1`/`FFE2`/`FFE4`, `7E A1`) | `writeCharacteristicUUIDs.first` + `FFE0` | Yes (`ant-bms-ble` GPL-3.0) |
| **4** | `PluginBatteryDalyBMS` | `battery.daly_bms` | `SmartBMSDriver` (`.ineligible`) | `FFF0` (`FFF1`/`FFF2`, `0xA5`/`0xD2`) | `FFF0` collision vs `PluginControllerLingbo` | Yes (`esphome-daly-bms` GPL-3.0) |
| **4** | `PluginBatteryJBDBMS` | `battery.jbd_bms` | `SmartBMSDriver` (`.ineligible`) | `FF00` (`FF01`/`FF02`, `0xDD A5 ... 77`) | MTU multi-chunk reassembly + `FF00` filter | Yes (Overkill/JBD spec) |

---

## 8. Phase 2 Exit Gate (Mandatory Before Any Phase 2 Plugin Merges)

Every Phase 2 implementation MR targeting a module above must satisfy all requirements in `docs/PLUGIN_DEVELOPMENT_GUIDE.md` and `docs/MR_STANDARDS.md`, including:

1. **Zero Kernel Pollution**: `Plugin*` depends solely on `ERideDomain` (plus `CKCP` only if C KCP is required); zero vendor identifiers in `KERNEL_MODULES`.
2. **All 7 `Tools/arch_guard.py` Rules Pass**: Including `[UInt8](data)` parsing (zero `Data` integer subscripts), zero `precondition`/`fatalError`/`try!`/`queue.sync`, `#if DEBUG` isolation for any `sendRawHex`, and `NO_UI_MODULES` registration.
3. **Project & Topology Sync**: `Tools/generate_project.py --check` passes and `Tests/ERideKitE2ETests/run_e2e.py --mode full` (with Phase 2 manifest updates where approved) exits `0`.
4. **Offline Unit, Slice, Security & Fuzz Tests**:
   - Real/captured hex vector decoding tests
   - Non-zero `startIndex` `Data.dropFirst(...)` slice safety tests
   - `CommandGuardPolicy` rejection matrix tests (read-only enforcement)
   - `matchConfidence` collision rejection tests (unbound generic `FFE0`/`FFF0`/`6E400001` peripherals)
   - Deterministic `SeededPRNG` **10,000-iteration fuzz test** over random, truncated, and corrupted frames with zero crashes
5. **Dual-Config Zero-Warning Builds**: `swift test --package-path Packages/ERideKit` and both Debug and Release `xcodebuild` builds pass with `0` warnings.
