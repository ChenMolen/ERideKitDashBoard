import Foundation
import XCTest
import ERideDomain
import E2ETestSupport

final class AreaA2DomainTests: XCTestCase {

    // MARK: - E2E_T1_A2_01 (F6)

    func test_E2E_T1_A2_01_TelemetryObservationAndUnifiedSnapshot() throws {
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "plugin.head.stub", displayLabel: "原厂车机")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "plugin.ctrl.stub", displayLabel: "FOC控制器")
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: "plugin.bms.stub", displayLabel: "智能BMS")
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "plugin.phone.gps", displayLabel: "手机GPS")

        let headObs = TelemetryObservation(
            origin: headOrigin,
            observedUptime: 100.0,
            batteryPercent: 84.0,
            tirePressure: TirePressureReading(
                frontPressureBar: 2.35,
                frontTemperatureC: 28.0,
                rearPressureBar: 2.50,
                rearTemperatureC: 31.0
            ),
            vehicleMainPowerOn: true,
            vehicleStatusRaw: 0x0001,
            referenceSpeedKmh: 36.2,
            powerEvidence: PowerEvidence(
                origin: headOrigin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: 100.0,
                reason: "Vehicle unlocked and ready"
            ),
            diagnostics: ["channel": "ble_uart"]
        )

        let ctrlObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 100.1,
            speedKmh: 38.5,
            motorRPM: 620,
            busVoltageVolts: 72.4,
            lineCurrentAmps: 18.5,
            phaseCurrentAmps: 42.0,
            powerWatts: 1339.4,
            controllerTempC: 44.0,
            motorTempC: 51.0,
            controllerFaultFlags: 0,
            controllerGear: 3,
            frameRateHz: 25.0,
            batteryVoltageVolts: 72.4,
            powerEvidence: PowerEvidence(
                origin: ctrlOrigin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: 100.1,
                reason: "Active FOC frame"
            )
        )

        let bmsObs = TelemetryObservation(
            origin: bmsOrigin,
            observedUptime: 100.2,
            batteryPercent: 85.0,
            batteryVoltageVolts: 72.5,
            estimatedRangeKm: 64.0,
            powerEvidence: PowerEvidence(
                origin: bmsOrigin,
                state: .on,
                tier: .ineligible,
                observedUptime: 100.2,
                reason: "Smart BMS passive status"
            )
        )

        let phoneObs = TelemetryObservation(
            origin: phoneOrigin,
            observedUptime: 100.3,
            speedKmh: 37.9,
            altitudeMeters: 15.2,
            headingDegrees: 45.0,
            gpsAccuracyMeters: 4.5,
            hasGPSFix: true,
            latitudeWGS84: 31.2304,
            longitudeWGS84: 121.4737,
            leanAngleDeg: 6.2
        )

        XCTAssertEqual(headObs.origin.domain, .vehicleHead)
        XCTAssertEqual(ctrlObs.speedKmh, 38.5)
        XCTAssertEqual(bmsObs.powerEvidence?.tier, .ineligible)
        XCTAssertEqual(phoneObs.hasGPSFix, true)

        let ownership = FieldOwnershipMap(owners: [
            .speed: ctrlOrigin,
            .power: ctrlOrigin,
            .batteryPercent: headOrigin,
            .batteryVoltage: ctrlOrigin,
            .tirePressure: headOrigin,
            .powerEvidence: headOrigin,
        ])
        XCTAssertEqual(ownership[.speed], ctrlOrigin)
        XCTAssertEqual(ownership[.batteryPercent], headOrigin)
        XCTAssertNil(ownership[.range])

        let waterfall = DataSourceWaterfall(
            rows: [
                FieldWaterfallRow(
                    field: .speed,
                    activeSourceLabel: ctrlOrigin.displayLabel,
                    activeDomain: .controller,
                    activePluginID: ctrlOrigin.pluginID,
                    isLive: true,
                    fallbackChain: ["FOC控制器", "原厂车机", "手机GPS"]
                ),
                FieldWaterfallRow(
                    field: .batteryPercent,
                    activeSourceLabel: headOrigin.displayLabel,
                    activeDomain: .vehicleHead,
                    activePluginID: headOrigin.pluginID,
                    isLive: true,
                    fallbackChain: ["智能BMS", "原厂车机"]
                ),
            ],
            generatedAtUptime: 100.3
        )
        XCTAssertEqual(waterfall.rows[0].id, .speed)
        let encodedWaterfall = try JSONEncoder().encode(waterfall)
        let decodedWaterfall = try JSONDecoder().decode(DataSourceWaterfall.self, from: encodedWaterfall)
        XCTAssertEqual(decodedWaterfall, waterfall)

        // Empty snapshot contract for fixed-skeleton `--` rendering
        let emptySnapshot = UnifiedRideSnapshot()
        XCTAssertNil(emptySnapshot.speedKmh)
        XCTAssertNil(emptySnapshot.powerWatts)
        XCTAssertNil(emptySnapshot.batteryPercent)
        XCTAssertNil(emptySnapshot.batteryVoltageVolts)
        XCTAssertNil(emptySnapshot.estimatedRangeKm)
        XCTAssertNil(emptySnapshot.tirePressure)
        XCTAssertEqual(emptySnapshot.cardinalHeading, "--")
        XCTAssertEqual(emptySnapshot.headingFormatted, "--")
        XCTAssertEqual(emptySnapshot.durationFormatted, "00:00")
        XCTAssertEqual(emptySnapshot.batteryStatusWord, "待读取")

        // Populated snapshot & computed properties
        let liveSnapshot = UnifiedRideSnapshot(
            uptime: 100.3,
            tripDistanceKm: 12.4,
            tripDurationSec: 3665,
            maxSpeedKmh: 58.2,
            avgSpeedKmh: 31.4,
            peakPowerWatts: 2400.0,
            peakRegenWatts: 420.0,
            tripEnergyWh: 310.0,
            effectiveWhPerKm: 25.0,
            primaryOrigin: ctrlOrigin,
            ownership: ownership,
            speedKmh: ctrlObs.speedKmh,
            powerWatts: ctrlObs.powerWatts,
            powerLevel: .sport,
            motorRPM: ctrlObs.motorRPM,
            busVoltageVolts: ctrlObs.busVoltageVolts,
            lineCurrentAmps: ctrlObs.lineCurrentAmps,
            phaseCurrentAmps: ctrlObs.phaseCurrentAmps,
            controllerTempC: ctrlObs.controllerTempC,
            motorTempC: ctrlObs.motorTempC,
            controllerFaultFlags: 0,
            controllerGear: 3,
            batteryPercent: headObs.batteryPercent,
            batteryVoltageVolts: ctrlObs.batteryVoltageVolts,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            batteryOrigin: headOrigin,
            estimatedRangeKm: bmsObs.estimatedRangeKm,
            rangeMode: .dynamicMeasuredWhPerKm,
            altitudeMeters: phoneObs.altitudeMeters,
            headingDegrees: 45.0,
            gpsAccuracyMeters: phoneObs.gpsAccuracyMeters,
            hasGPSFix: true,
            latitudeWGS84: phoneObs.latitudeWGS84,
            longitudeWGS84: phoneObs.longitudeWGS84,
            vehicleHeadConnected: true,
            controllerConnected: true,
            batteryBMSConnected: true,
            vehicleMainPowerOn: true,
            tirePressure: headObs.tirePressure
        )

        XCTAssertEqual(liveSnapshot.cardinalHeading, "NE")
        XCTAssertEqual(liveSnapshot.headingFormatted, "NE 45°")
        XCTAssertEqual(liveSnapshot.durationFormatted, "1:01:05")
        XCTAssertEqual(liveSnapshot.batteryStatusWord, "充足")
        XCTAssertEqual(liveSnapshot.powerLevel.chineseLabel, "运动")
        XCTAssertEqual(liveSnapshot.tirePressure?.hasSamples, true)
        XCTAssertEqual(liveSnapshot.tirePressure?.hasAnyAlert, false)
        XCTAssertEqual(liveSnapshot.tirePressure?.compactBarSummary, "前 2.4 · 后 2.5 bar")
        XCTAssertEqual(UnifiedRideSnapshot(headingDegrees: -90).headingFormatted, "W 270°")
        XCTAssertEqual(UnifiedRideSnapshot(batteryPercent: 45).batteryStatusWord, "正常")
        XCTAssertEqual(UnifiedRideSnapshot(batteryPercent: 20).batteryStatusWord, "偏低")
        XCTAssertEqual(UnifiedRideSnapshot(batteryPercent: 10).batteryStatusWord, "低电")
    }

    // MARK: - E2E_T1_A2_02 (F7)

    func test_E2E_T1_A2_02_VehicleProfilePresetFactories() {
        let phonePreset = VehicleProfile.phoneOnlyPreset(name: "Pure Phone Commute")
        XCTAssertEqual(phonePreset.schemaVersion, VehicleProfile.currentSchemaVersion)
        XCTAssertEqual(phonePreset.name, "Pure Phone Commute")
        XCTAssertNil(phonePreset.vehiclePluginID)
        XCTAssertNil(phonePreset.displayPluginID)
        XCTAssertNil(phonePreset.controllerPluginID)
        XCTAssertNil(phonePreset.batteryPluginID)
        XCTAssertEqual(phonePreset.fieldAuthority.speedPriority, [.phoneSensor])
        XCTAssertEqual(phonePreset.fieldAuthority.powerPriority, [.phoneSensor])
        XCTAssertTrue(phonePreset.fieldAuthority.batteryPercentPriority.isEmpty)
        XCTAssertTrue(phonePreset.fieldAuthority.batteryVoltagePriority.isEmpty)
        XCTAssertFalse(phonePreset.fieldAuthority.allowVoltageEstimatedSOCFallback)
        XCTAssertFalse(phonePreset.autoRide.enabled)
        XCTAssertFalse(phonePreset.autoRide.autoStartProjectionOnPowerOn)
        XCTAssertFalse(phonePreset.autoRide.autoArchiveOnPowerOff)

        let defaultNamedPhone = VehicleProfile.phoneOnlyPreset()
        XCTAssertFalse(defaultNamedPhone.name.isEmpty)

        // Parameterized 4D template factory (vendor-neutral kernel factory per Arch Rule 1)
        let mixedProfile = VehicleProfile.template(
            name: "Mixed 72V Commuter",
            vehiclePluginID: "plugin.vehicle.head_a",
            displayPluginID: "plugin.display.panel_a",
            controllerPluginID: "plugin.controller.foc_a",
            batteryPluginID: "plugin.battery.bms_a",
            batteryPack: BatteryPackSpec(
                platform: .v72,
                chemistry: .lfp,
                capacityAh: 45.0,
                baseWhPerKm: 30.0,
                autoLearnWhPerKm: true,
                batteryPercentSourcePreference: .preferVehicleOrBMS
            ),
            calibration: CalibrationSpec(circumferenceMeters: 0.92),
            scale: ScaleSpec(maxSpeedScale: 100, maxPowerWatts: 5000.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead],
                batteryPercentPriority: [.vehicleHead, .batteryBMS],
                batteryVoltagePriority: [.controller, .batteryBMS, .vehicleHead],
                rangePriority: [.controller, .vehicleHead],
                tempPriority: [.controller, .batteryBMS],
                tirePressurePriority: [.vehicleHead],
                allowVoltageEstimatedSOCFallback: true
            ),
            autoRide: AutoRidePolicy(
                enabled: true,
                autoStartProjectionOnPowerOn: true,
                autoArchiveOnPowerOff: true,
                gracePeriodSeconds: 45
            ),
            rangePolicy: RangePolicy(
                mode: .dynamicMeasuredWhPerKm,
                fallbackToCalculatedWhenVehicleUnavailable: true
            ),
            pluginConfigs: ["plugin.controller.foc_a": Data([0x01, 0x02])]
        )

        XCTAssertEqual(mixedProfile.schemaVersion, 1)
        XCTAssertEqual(mixedProfile.vehiclePluginID, "plugin.vehicle.head_a")
        XCTAssertEqual(mixedProfile.displayPluginID, "plugin.display.panel_a")
        XCTAssertEqual(mixedProfile.controllerPluginID, "plugin.controller.foc_a")
        XCTAssertEqual(mixedProfile.batteryPluginID, "plugin.battery.bms_a")

        XCTAssertEqual(mixedProfile.batteryPack.platform, .v72)
        XCTAssertEqual(mixedProfile.batteryPack.chemistry, .lfp)
        XCTAssertEqual(mixedProfile.batteryPack.capacityAh, 45.0)
        XCTAssertEqual(mixedProfile.batteryPack.baseWhPerKm, 30.0)
        XCTAssertEqual(mixedProfile.batteryPack.batteryPercentSourcePreference, .preferVehicleOrBMS)

        // Decoupled battery % vs V chains
        XCTAssertNotEqual(
            mixedProfile.fieldAuthority.batteryPercentPriority,
            mixedProfile.fieldAuthority.batteryVoltagePriority
        )
        XCTAssertEqual(mixedProfile.fieldAuthority.batteryPercentPriority.first, .vehicleHead)
        XCTAssertEqual(mixedProfile.fieldAuthority.batteryVoltagePriority.first, .controller)

        XCTAssertEqual(mixedProfile.calibration.circumferenceMeters, 0.92, accuracy: 0.0001)
        XCTAssertEqual(mixedProfile.scale.maxSpeedScale, 100)
        XCTAssertEqual(mixedProfile.scale.maxPowerWatts, 5000.0)
        XCTAssertEqual(mixedProfile.autoRide.gracePeriodSeconds, 45)
        XCTAssertEqual(BatteryVoltagePlatform.allCases, [.auto, .v48, .v60, .v72, .v84, .v96])
        XCTAssertEqual(BatteryChemistry.allCases, [.ncm, .lfp, .leadAcid])
        XCTAssertEqual(RangeCalculationMode.allCases.count, 3)
    }

    // MARK: - E2E_T1_A2_03 (F8)

    func test_E2E_T1_A2_03_LossyCodableRideSessionRecordForwardCompat() throws {
        // 1. Canonical legacy fixture decoding (no schemaVersion/profileID/vehicleNameSnapshot)
        let legacyRecords = try FixtureLoader.loadLegacyLingboRideHistory()
        XCTAssertEqual(legacyRecords.count, 2)

        let controllerRecord = legacyRecords[0]
        XCTAssertEqual(controllerRecord.id, UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        XCTAssertEqual(controllerRecord.schemaVersion, 1)
        XCTAssertNil(controllerRecord.vehicleProfileID)
        XCTAssertEqual(controllerRecord.vehicleNameSnapshot, "历史车辆")
        XCTAssertEqual(controllerRecord.startedAt, Date(timeIntervalSinceReferenceDate: 750_000_000))
        XCTAssertEqual(controllerRecord.endedAt, Date(timeIntervalSinceReferenceDate: 750_000_600))
        XCTAssertEqual(controllerRecord.distanceKm, 4.2, accuracy: 0.001)
        XCTAssertEqual(controllerRecord.primarySourceRaw, "lingbo_ble")
        XCTAssertEqual(controllerRecord.primaryDomain, .controller)
        XCTAssertTrue(controllerRecord.hasAuthoritativePowerSource)

        let gpsRecord = legacyRecords[1]
        XCTAssertEqual(gpsRecord.id, UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        XCTAssertEqual(gpsRecord.primarySourceRaw, "gps_imu")
        XCTAssertEqual(gpsRecord.primaryDomain, .phoneSensor)
        XCTAssertFalse(gpsRecord.hasAuthoritativePowerSource)
        XCTAssertEqual(gpsRecord.peakPowerWatts, 950.0, accuracy: 0.001)
        XCTAssertEqual(gpsRecord.netEnergyWh ?? 0, 12.5, accuracy: 0.001)
        XCTAssertEqual(gpsRecord.sampleCount, 180)
        XCTAssertEqual(gpsRecord.hasGPSRoute, true)

        // 2. Forward-compatible future schemaVersion & unknown primaryDomain / primarySource
        let forwardJSON = """
        {
          "schemaVersion": 99,
          "id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
          "startedAt": "2026-12-01T10:00:00Z",
          "endedAt": "2026-12-01T10:20:00Z",
          "distanceKm": 14.2,
          "durationSec": 1200,
          "primarySource": "future_can_bus_v9",
          "primaryDomain": "quantum_telemetry",
          "futureNestedObject": { "flags": [1, 2, 3] }
        }
        """
        let forwardRecord = try JSONDecoder().decode(
            RideSessionRecord.self,
            from: XCTUnwrap(forwardJSON.data(using: .utf8))
        )
        XCTAssertEqual(forwardRecord.schemaVersion, 99)
        XCTAssertEqual(forwardRecord.primarySourceRaw, "future_can_bus_v9")
        XCTAssertEqual(forwardRecord.primaryDomain, .unknown)
        XCTAssertTrue(forwardRecord.hasAuthoritativePowerSource)
        XCTAssertEqual(forwardRecord.distanceKm, 14.2, accuracy: 0.001)
        XCTAssertEqual(forwardRecord.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)

        // 3. Full v2 encode/decode round-trip
        let v2 = RideSessionRecord(
            id: UUID(),
            vehicleProfileID: UUID(),
            vehicleNameSnapshot: "V2 Touring",
            startedAt: Date(timeIntervalSince1970: 1_760_100_000),
            endedAt: Date(timeIntervalSince1970: 1_760_101_200),
            distanceKm: 18.6,
            durationSec: 1200,
            maxSpeedKmh: 54.0,
            avgSpeedKmh: 37.2,
            peakPowerWatts: 2800.0,
            peakRegenWatts: 510.0,
            circumferenceMeters: 0.88,
            primarySourceRaw: "controller.serial",
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 420.0,
            avgWhPerKm: 22.58,
            startBatteryPercent: 95.0,
            endBatteryPercent: 72.0,
            minVoltageV: 69.2,
            maxVoltageV: 82.4,
            sampleCount: 1200,
            hasGPSRoute: true
        )
        let roundTripped = try JSONDecoder().decode(
            RideSessionRecord.self,
            from: JSONEncoder().encode(v2)
        )
        XCTAssertEqual(roundTripped, v2)
        XCTAssertEqual(roundTripped.schemaVersion, RideSessionRecord.currentSchemaVersion)
    }

    // MARK: - E2E_T1_A2_04 (F7, F8)

    func test_E2E_T1_A2_04_LossyCodableVehicleProfileRoundTrip() throws {
        let controllerPayload = Data([0xAA, 0x55, 0x01, 0x20])
        let displayPayload = Data("{\"fps\":60}".utf8)

        let profile = VehicleProfile.template(
            name: "Enduro 84V",
            vehiclePluginID: "plugin.head.v1",
            displayPluginID: "plugin.display.v1",
            controllerPluginID: "plugin.ctrl.v1",
            batteryPluginID: "plugin.bms.v1",
            batteryPack: BatteryPackSpec(
                platform: .v84,
                chemistry: .ncm,
                capacityAh: 52.0,
                baseWhPerKm: 34.5,
                autoLearnWhPerKm: false,
                learnedWhPerKmSummary: "Custom 34.5 Wh/km",
                batteryPercentSourcePreference: .voltageEstimatedOnly
            ),
            calibration: CalibrationSpec(
                circumferenceMeters: 0.915,
                previousCircumferenceMeters: 0.8286,
                lastCalibrationSummary: "GPS calibrated"
            ),
            scale: ScaleSpec(maxSpeedScale: 120, maxPowerWatts: 6500.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                powerPriority: [.controller],
                batteryPercentPriority: [.batteryBMS, .vehicleHead],
                batteryVoltagePriority: [.controller, .batteryBMS],
                rangePriority: [.controller],
                tempPriority: [.controller],
                tirePressurePriority: [.vehicleHead],
                allowVoltageEstimatedSOCFallback: true
            ),
            autoRide: AutoRidePolicy(
                enabled: true,
                autoStartProjectionOnPowerOn: false,
                autoArchiveOnPowerOff: true,
                gracePeriodSeconds: 60,
                allowDisplayLinkPowerEvidence: false,
                allowMotionDerivedPowerEvidence: true
            ),
            rangePolicy: RangePolicy(
                mode: .fixedWhPerKm,
                fallbackToCalculatedWhenVehicleUnavailable: false
            ),
            pluginConfigs: [
                "plugin.ctrl.v1": controllerPayload,
                "plugin.display.v1": displayPayload,
            ],
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_760_000_500)
        )

        let encoded = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(VehicleProfile.self, from: encoded)
        XCTAssertEqual(decoded, profile)
        XCTAssertEqual(decoded.pluginConfigs["plugin.ctrl.v1"], controllerPayload)
        XCTAssertEqual(decoded.pluginConfigs["plugin.display.v1"], displayPayload)

        // Forward-compatible unknown enum recovery on VehicleProfile & DashScreenProfile
        let forwardProfileJSON = """
        {
          "name": "Forward Rig",
          "batteryPack": {
            "platform": 144,
            "chemistry": "sodium_ion",
            "batteryPercentSourcePreference": "cloud_ml"
          },
          "rangePolicy": {
            "mode": "cloud_predicted"
          },
          "fieldAuthority": {
            "speedPriority": ["controller", "future_radar", "phoneSensor"]
          }
        }
        """
        let forwardDecoded = try JSONDecoder().decode(
            VehicleProfile.self,
            from: XCTUnwrap(forwardProfileJSON.data(using: .utf8))
        )
        XCTAssertEqual(forwardDecoded.batteryPack.platform, .auto)
        XCTAssertEqual(forwardDecoded.batteryPack.chemistry, .ncm)
        XCTAssertEqual(forwardDecoded.batteryPack.batteryPercentSourcePreference, .automatic)
        XCTAssertEqual(forwardDecoded.rangePolicy.mode, .dynamicMeasuredWhPerKm)
        XCTAssertEqual(forwardDecoded.fieldAuthority.speedPriority, [.controller, .unknown, .phoneSensor])

        let screenEncoded = try JSONEncoder().encode(DashScreenProfile.standard848x480)
        let screenDecoded = try JSONDecoder().decode(DashScreenProfile.self, from: screenEncoded)
        XCTAssertEqual(screenDecoded, DashScreenProfile.standard848x480)
    }

    // MARK: - E2E_T1_A2_05 (F6, F7)

    func test_E2E_T1_A2_05_DomainPortsAndCapabilitiesContracts() async throws {
        let profile = VehicleProfile.template(
            name: "Ports Test Vehicle",
            vehiclePluginID: "stub.head",
            displayPluginID: "stub.display",
            controllerPluginID: "stub.controller",
            batteryPluginID: "stub.bms"
        )

        let broker = StubBLERadioBroker()
        let logger = StubRideLogger()
        let secretStore: any SecretStoreProtocol = E2EFaultSecretStore()

        // 1. SecretStoreProtocol + RideLoggerProtocol contracts
        try secretStore.saveProfileSecret(Data("p-secret".utf8), profileID: profile.id, pluginID: "stub.head", key: "auth")
        XCTAssertEqual(
            secretStore.loadProfileSecret(profileID: profile.id, pluginID: "stub.head", key: "auth"),
            .loaded(Data("p-secret".utf8))
        )
        try secretStore.saveGlobalString("global-token", scope: "nav", key: "api")
        XCTAssertEqual(secretStore.loadGlobalString(scope: "nav", key: "api"), .loaded("global-token"))

        logger.registerSecret("secret123")
        logger.log("Connected with token=secret123")
        XCTAssertFalse(logger.exportText().contains("secret123"))

        // 2. VehicleHeadPlugin + DisplayWakeCapability + NativeOverlayAppearanceCapability + FieldYieldSubscriber
        let head = StubVehicleHeadPlugin()
        let headProtocol: any VehicleHeadPlugin = head
        let headObservations = LockedValue<[TelemetryObservation]>([])
        headProtocol.onObservation = { obs in
            headObservations.withValue { $0.append(obs) }
        }
        headProtocol.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        let deviceID = UUID()
        let peripheral = BLEDiscoveredPeripheral(id: deviceID, name: "HeadUnit", rssi: -55, advertisedServiceUUIDs: ["FFF0"])
        XCTAssertGreaterThan(headProtocol.matchConfidence(for: peripheral), 0)
        headProtocol.connect(deviceID: deviceID)
        XCTAssertTrue(headProtocol.isConnected)
        XCTAssertEqual(headObservations.value.count, 1)

        if let wakeCap = headProtocol as? any DisplayWakeCapability {
            wakeCap.requestDisplayWake(modeID: "dash", forceIfAuthenticated: false)
            XCTAssertTrue(wakeCap.displayWakeState.isActive)
            wakeCap.requestDisplaySleep()
            XCTAssertEqual(wakeCap.displayWakeState, .standby)
        } else {
            XCTFail("Expected DisplayWakeCapability conformance")
        }

        if let overlayCap = headProtocol as? any NativeOverlayAppearanceCapability {
            overlayCap.setNativeOverlayLightAppearance(true)
            XCTAssertEqual(head.lastOverlayLightSetting, true)
        } else {
            XCTFail("Expected NativeOverlayAppearanceCapability conformance")
        }

        if let yieldSub = headProtocol as? any FieldYieldSubscriber {
            let map = FieldOwnershipMap(owners: [.speed: TelemetryOrigin(domain: .controller, pluginID: "stub.controller", displayLabel: "Ctrl")])
            yieldSub.fieldOwnershipDidChange(map)
            XCTAssertEqual(head.yieldedOwnership?[.speed]?.pluginID, "stub.controller")
        } else {
            XCTFail("Expected FieldYieldSubscriber conformance")
        }

        // 3. MotorControllerDriver + AutoParamSyncCapability (exercising FixtureLoader real frame bytes)
        let realFrames = try FixtureLoader.loadLingboRealFrames()
        let frame1Data = try realFrames.realFrame1Data()
        XCTAssertEqual(frame1Data.count, realFrames.realFrame1Expected.byteCount)
        XCTAssertEqual(try realFrames.realCoeffData().count, realFrames.realCoeffExpected.byteCount)
        XCTAssertEqual(try realFrames.readOnlyCommandData(forKey: "0x22"), Data([0xAA, 0x55, 0x03, 0x22, 0x00, 0x24]))

        let controller = StubMotorControllerDriver()
        let controllerProtocol: any MotorControllerDriver = controller
        let discoveredParams = LockedValue<AutoSyncedVehicleParams?>(nil)
        controller.onAutoParamsDiscovered = { params in
            discoveredParams.withValue { $0 = params }
        }
        controllerProtocol.configure(profile: profile)
        XCTAssertGreaterThan(controllerProtocol.matchConfidence(for: peripheral, boundPeripheralID: deviceID), 0)
        XCTAssertFalse(controllerProtocol.initialHandshakeCommands().isEmpty)
        let poll = controllerProtocol.pollCommand(speedKmh: 20.0, powerWatts: 500.0, nowUptime: 10.0)
        XCTAssertNotNil(poll)
        let ctrlObs = controllerProtocol.ingestNotification(
            data: frame1Data,
            characteristicUUID: "FFF1",
            timestamp: Date(),
            uptime: 10.1
        )
        XCTAssertEqual(ctrlObs.count, 1)
        XCTAssertEqual(discoveredParams.value?.polePairs, 28)
        controllerProtocol.resetSession()

        // 4. BatteryPlugin + SmartBMSDriver
        let batteryPlugin: any BatteryPlugin = StubBatteryPlugin()
        let batteryObs = LockedValue<[TelemetryObservation]>([])
        batteryPlugin.onObservation = { obs in
            batteryObs.withValue { $0.append(obs) }
        }
        batteryPlugin.start(profile: profile)
        XCTAssertEqual(batteryObs.value.count, 1)
        batteryPlugin.stop()

        let bmsDriver: any SmartBMSDriver = StubSmartBMSDriver()
        bmsDriver.configure(profile: profile)
        XCTAssertNotNil(bmsDriver.pollCommand(nowUptime: 1.0))
        XCTAssertNotNil(bmsDriver.ingestAdvertisement(peripheral, uptime: 1.0))
        XCTAssertEqual(bmsDriver.ingestNotification(data: Data([0xAA]), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1).count, 1)

        // 5. DisplayOutputPort + DisplayFrame + DisplayStats + DisplayStartConfig + LocalNetworkContext
        let display: any DisplayOutputPort = StubDisplayOutputPort()
        let netCtx = LocalNetworkContext(wifiIP: "192.168.4.10", allIPv4Addresses: ["192.168.4.10"], hasCellular: false)
        XCTAssertTrue(display.matchesNetworkContext(netCtx))
        XCTAssertTrue(LocalNetworkContext.isValidIPv4(netCtx.preferredLocalIP ?? ""))
        let startConfig = DisplayStartConfig(
            localIP: "192.168.4.10",
            targetIP: "192.168.4.1",
            screenProfile: .standard848x480,
            targetFPS: 60
        )
        let reachable = await display.probeReachability(context: netCtx, config: startConfig)
        XCTAssertTrue(reachable)
        display.start(config: startConfig)
        display.updateRuntime(targetFPS: 30, idleFrameGateEnabled: true)
        display.submitFrame(DisplayFrame(width: 848, height: 480, bytesPerRow: 848 * 4, timestampUptime: 1.0, pixelData: Data(count: 16)))
        XCTAssertEqual(display.currentStats.framesSent, 1)
        display.stop()
        headProtocol.stop()

        // 6. CommandGuardPolicy & Metadata Descriptors
        let denyPolicy: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
        XCTAssertFalse(denyPolicy.validateOutbound(Data([0xAA]), permission: .explicitUserPairing).isAllowed)
        XCTAssertLessThan(BLELinkPermission.readOnlyTelemetry, .explicitUserPairing)
        let desc = PluginSettingsDescriptor(pluginID: "stub.controller", slotKind: .motorController, displayName: "Stub Ctrl", supportsBLEScanning: true)
        XCTAssertEqual(desc.id, "stub.controller")
        XCTAssertEqual(PluginSlotKind.allCases.count, 4)
    }
}

// MARK: - Opaque-Box Local Protocol Conformances (Area A2)

private final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private final class StubRideLogger: RideLoggerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String] = []
    private var lines: [String] = []

    func registerSecret(_ secret: String) {
        lock.lock()
        defer { lock.unlock() }
        if !secret.isEmpty { secrets.append(secret) }
    }

    func log(_ message: String, category: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append("[\(category)] \(redactLocked(message))")
    }

    func redact(_ text: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return redactLocked(text)
    }

    func exportText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    private func redactLocked(_ text: String) -> String {
        var result = text
        for s in secrets {
            result = result.replacingOccurrences(of: s, with: "[REDACTED]")
        }
        return result
    }
}

private final class StubBLELinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    let slotID: BLESlotID
    let permission: BLELinkPermission
    var state: BLELinkSessionState = .idle
    var connectedPeripheralID: UUID?
    var connectedPeripheralName: String?
    var discoveredCharacteristics: [String: [String]] = [:]

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    var onValueReceived: (@Sendable (String, Data) -> Void)?
    var onWriteFailure: (@Sendable (String, String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    init(slotID: BLESlotID, permission: BLELinkPermission) {
        self.slotID = slotID
        self.permission = permission
    }

    func connect(peripheralID: UUID) async throws {
        connectedPeripheralID = peripheralID
        connectedPeripheralName = "StubDevice"
        state = .connected(peripheralName: "StubDevice", peripheralID: peripheralID)
        onStateChanged?(state)
    }

    func disconnect() {
        state = .idle
        connectedPeripheralID = nil
        onStateChanged?(state)
    }

    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {}
    func readValue(characteristicUUID: String) {}
    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {}
}

private final class StubBLERadioBroker: BLERadioBrokerProtocol, @unchecked Sendable {
    var bluetoothAvailable: Bool = true
    var bluetoothStateDescription: String = "PoweredOn"
    var discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    var onBluetoothStateChanged: (@Sendable (Bool, String) -> Void)?
    private var leases: [UUID: BLESlotID] = [:]

    func startScan(for slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool) {}
    func stopScan(for slot: BLESlotID) {}
    func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral] { [] }

    func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool {
        if let existing = leases[peripheralID], existing != slot { return false }
        leases[peripheralID] = slot
        return true
    }

    func releaseLease(peripheralID: UUID, for slot: BLESlotID) {
        if leases[peripheralID] == slot { leases.removeValue(forKey: peripheralID) }
    }

    func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        leases[peripheralID]
    }

    func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol {
        StubBLELinkSession(slotID: slot, permission: permission)
    }
}

private final class StubVehicleHeadPlugin:
    VehicleHeadPlugin,
    DisplayWakeCapability,
    NativeOverlayAppearanceCapability,
    FieldYieldSubscriber,
    @unchecked Sendable
{
    let pluginID = "stub.head"
    let displayName = "Stub Vehicle Head"
    let linkProfile = BLELinkProfile(slotID: .vehicleHead, pluginID: "stub.head", serviceUUIDs: ["FFF0"])
    private(set) var isConnected = false
    private(set) var isAuthenticated = false
    private(set) var statusText = "未连接"

    var onObservation: (@Sendable (TelemetryObservation) -> Void)?
    var onConnectionStateChanged: (@Sendable (BLELinkSessionState, String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    var isDisplayWakeEnabled: Bool = true
    private(set) var displayWakeState: DisplayWakeState = .standby
    var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)?
    var onVehicleExitedDisplay: (@Sendable () -> Void)?

    private(set) var lastOverlayLightSetting: Bool?
    private(set) var yieldedOwnership: FieldOwnershipMap?

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral) -> Int {
        peripheral.advertisedServiceUUIDs.contains("FFF0") ? 80 : 0
    }

    func start(
        profile: VehicleProfile,
        broker: any BLERadioBrokerProtocol,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        statusText = "就绪"
    }

    func stop() {
        isConnected = false
        isAuthenticated = false
        statusText = "已停止"
    }

    func connect(deviceID: UUID) {
        isConnected = true
        isAuthenticated = true
        statusText = "已连接"
        onConnectionStateChanged?(.connected(peripheralName: "StubHead", peripheralID: deviceID), statusText)
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        onObservation?(TelemetryObservation(origin: origin, observedUptime: 1.0, batteryPercent: 88.0, vehicleMainPowerOn: true))
    }

    func reloadConfiguration(profile: VehicleProfile) {}

    func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool) {
        displayWakeState = .active(modeID: modeID ?? "default", rttMs: 12.0)
        onDisplayWakeStateChanged?(displayWakeState)
    }

    func requestDisplaySleep() {
        displayWakeState = .standby
        onDisplayWakeStateChanged?(displayWakeState)
    }

    func setNativeOverlayLightAppearance(_ isLight: Bool) {
        lastOverlayLightSetting = isLight
    }

    func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap) {
        yieldedOwnership = ownership
    }
}

private final class StubMotorControllerDriver: MotorControllerDriver, AutoParamSyncCapability, @unchecked Sendable {
    let pluginID = "stub.controller"
    let displayName = "Stub Controller"
    let linkProfile = BLELinkProfile(slotID: .controller, pluginID: "stub.controller", serviceUUIDs: ["FFF0"])
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs = 50
    var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        boundPeripheralID == peripheral.id ? 100 : 0
    }

    func configure(profile: VehicleProfile) {
        onAutoParamsDiscovered?(AutoSyncedVehicleParams(pluginID: pluginID, polePairs: 28, controllerModelName: "StubFOC"))
    }

    func initialHandshakeCommands() -> [Data] {
        [Data([0xAA, 0x55, 0x01])]
    }

    func pollCommand(speedKmh: Double?, powerWatts: Double?, nowUptime: TimeInterval) -> (command: Data, suggestedIntervalMs: Int)? {
        (Data([0xAA, 0x55, 0x22]), defaultPollIntervalMs)
    }

    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        return [TelemetryObservation(origin: origin, observedUptime: uptime, timestamp: timestamp, speedKmh: 28.0, powerWatts: 750.0)]
    }

    func resetSession() {}
}

private final class StubBatteryPlugin: BatteryPlugin, @unchecked Sendable {
    let pluginID = "stub.battery"
    let displayName = "Stub Battery"
    var onObservation: (@Sendable (TelemetryObservation) -> Void)?

    func start(profile: VehicleProfile) {
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        onObservation?(TelemetryObservation(origin: origin, observedUptime: 1.0, batteryPercent: 90.0))
    }

    func stop() {}
}

private final class StubSmartBMSDriver: SmartBMSDriver, @unchecked Sendable {
    let pluginID = "stub.bms"
    let displayName = "Stub Smart BMS"
    let linkProfile = BLELinkProfile(slotID: .batteryBMS, pluginID: "stub.bms", serviceUUIDs: ["FFE0"])
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs = 500

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int { 50 }
    func configure(profile: VehicleProfile) {}
    func initialHandshakeCommands() -> [Data] { [] }
    func pollCommand(nowUptime: TimeInterval) -> Data? { Data([0xDD, 0xA5, 0x03]) }

    func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] {
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return [TelemetryObservation(origin: origin, observedUptime: uptime, timestamp: timestamp, batteryPercent: 78.0, batteryVoltageVolts: 71.2)]
    }

    func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return TelemetryObservation(origin: origin, observedUptime: uptime, batteryPercent: 78.0)
    }

    func resetSession() {}
}

private final class StubDisplayOutputPort: DisplayOutputPort, @unchecked Sendable {
    let pluginID = "stub.display"
    let displayName = "Stub Display"
    let deliveryMode: DisplayDeliveryMode = .pushDriven(targetFps: 60)
    private(set) var currentScreenProfile: DashScreenProfile = .standard848x480
    let acceptsVideoFrames = true
    private(set) var currentStats = DisplayStats()

    var onStatsChanged: (@Sendable (DisplayStats) -> Void)?
    var onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)?
    var onDemandChanged: (@Sendable (Bool) -> Void)?
    var onPullFrameRequested: (@Sendable () -> DisplayFrame?)?
    var onLog: (@Sendable (String) -> Void)?

    func matchesNetworkContext(_ ctx: LocalNetworkContext) -> Bool {
        ctx.preferredLocalIP != nil
    }

    func probeReachability(context: LocalNetworkContext, config: DisplayStartConfig?) async -> Bool {
        matchesNetworkContext(context)
    }

    func start(config: DisplayStartConfig) {
        currentScreenProfile = config.screenProfile
        currentStats.isRunning = true
        currentStats.dashboardConnected = true
        onStatsChanged?(currentStats)
    }

    func stop() {
        currentStats.isRunning = false
        currentStats.dashboardConnected = false
        onStatsChanged?(currentStats)
    }

    func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool) {}

    func submitFrame(_ frame: DisplayFrame) {
        currentStats.framesSent += 1
        onStatsChanged?(currentStats)
    }
}
