import Foundation
import XCTest
import ERideDomain
import E2ETestSupport

final class AreaA2DomainBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A2_01 (F7, F8)

    func test_E2E_T2_A2_01_CorruptVehicleProfileAndMissingPluginID() throws {
        // 1. Completely empty JSON recovers cleanly with defaults and nil plugin IDs
        let emptyProfile = try JSONDecoder().decode(
            VehicleProfile.self,
            from: XCTUnwrap("{}".data(using: .utf8))
        )
        XCTAssertEqual(emptyProfile.schemaVersion, 1)
        XCTAssertEqual(emptyProfile.name, "未命名车辆")
        XCTAssertNil(emptyProfile.vehiclePluginID)
        XCTAssertNil(emptyProfile.displayPluginID)
        XCTAssertNil(emptyProfile.controllerPluginID)
        XCTAssertNil(emptyProfile.batteryPluginID)
        XCTAssertEqual(emptyProfile.batteryPack.platform, .auto)
        XCTAssertEqual(emptyProfile.batteryPack.chemistry, .ncm)
        XCTAssertEqual(emptyProfile.pluginConfigs, [:])

        // 2. Corrupt fields, bad UUID, empty name, unknown enums, mixed array/config entries
        let validConfigBase64 = Data([0xDE, 0xAD, 0xBE, 0xEF]).base64EncodedString()
        let corruptJSON = """
        {
          "schemaVersion": "v2_string",
          "id": "not-a-valid-uuid",
          "name": "",
          "vehiclePluginID": null,
          "controllerPluginID": 12345,
          "createdAt": "not-a-date",
          "updatedAt": "2026-12-05T12:00:00Z",
          "batteryPack": {
            "platform": 999,
            "chemistry": "solid_state",
            "capacityAh": -12.0,
            "baseWhPerKm": "bad_double",
            "batteryPercentSourcePreference": "unknown_pref"
          },
          "fieldAuthority": {
            "speedPriority": [42, "controller", null, {"nested": true}, "unknown_bus"],
            "powerPriority": "not_an_array",
            "batteryPercentPriority": []
          },
          "pluginConfigs": {
            "valid.plugin": "\(validConfigBase64)",
            "corrupt.base64": "!!!not-base64!!!",
            "corrupt.number": 99,
            "corrupt.null": null
          }
        }
        """

        let recovered = try JSONDecoder().decode(
            VehicleProfile.self,
            from: XCTUnwrap(corruptJSON.data(using: .utf8))
        )
        XCTAssertEqual(recovered.schemaVersion, 1)
        XCTAssertEqual(recovered.name, "")
        XCTAssertNil(recovered.vehiclePluginID)
        XCTAssertNil(recovered.displayPluginID)
        XCTAssertNil(recovered.controllerPluginID)
        XCTAssertNil(recovered.batteryPluginID)
        XCTAssertEqual(recovered.batteryPack.platform, .auto)
        XCTAssertEqual(recovered.batteryPack.chemistry, .ncm)
        XCTAssertEqual(recovered.batteryPack.capacityAh, 30.0)
        XCTAssertEqual(recovered.batteryPack.baseWhPerKm, 28.0)
        XCTAssertEqual(recovered.batteryPack.batteryPercentSourcePreference, .automatic)
        XCTAssertEqual(recovered.fieldAuthority.speedPriority, [.controller, .unknown])
        XCTAssertEqual(recovered.fieldAuthority.powerPriority, [.controller, .vehicleHead, .batteryBMS])
        XCTAssertEqual(recovered.fieldAuthority.batteryPercentPriority, [])
        XCTAssertEqual(recovered.pluginConfigs, ["valid.plugin": Data([0xDE, 0xAD, 0xBE, 0xEF])])
    }

    // MARK: - E2E_T2_A2_02 (F6, F8)

    func test_E2E_T2_A2_02_RideSessionRecordUnknownEnumAndCorruptSample() throws {
        // 1. Unknown primarySource + primaryDomain + mismatched field types
        let corruptRecordJSON = """
        {
          "id": "invalid-uuid",
          "vehicleProfileID": "invalid-profile-uuid",
          "distanceKm": "NaN_string",
          "durationSec": true,
          "maxSpeedKmh": null,
          "primarySource": "alien_bus",
          "primaryDomain": "subspace_link",
          "sampleCount": "many"
        }
        """
        let record = try JSONDecoder().decode(
            RideSessionRecord.self,
            from: XCTUnwrap(corruptRecordJSON.data(using: .utf8))
        )
        XCTAssertNil(record.vehicleProfileID)
        XCTAssertEqual(record.primarySourceRaw, "alien_bus")
        XCTAssertEqual(record.primaryDomain, .unknown)
        XCTAssertTrue(record.hasAuthoritativePowerSource)
        XCTAssertEqual(record.distanceKm, 0)
        XCTAssertEqual(record.durationSec, 0)
        XCTAssertEqual(record.maxSpeedKmh, 0)
        XCTAssertNil(record.sampleCount)

        // 2. Legacy gps_imu with high power must stay .phoneSensor and non-authoritative
        let gpsHighPowerJSON = """
        {
          "primarySource": "gps_imu",
          "peakPowerWatts": 2500.0,
          "netEnergyWh": 45.0
        }
        """
        let gpsRecord = try JSONDecoder().decode(
            RideSessionRecord.self,
            from: XCTUnwrap(gpsHighPowerJSON.data(using: .utf8))
        )
        XCTAssertEqual(gpsRecord.primaryDomain, .phoneSensor)
        XCTAssertFalse(gpsRecord.hasAuthoritativePowerSource)

        // 3. RideDetailLog lossy array recovery + RideSamplePoint coordinateWGS84 boundary checks
        let logJSON = """
        {
          "schemaVersion": "invalid",
          "rideId": "bad-ride-uuid",
          "samples": [
            { "t": 0, "v": 15.0, "p": 400, "u": 52.0, "b": 90, "e": 25, "wh": 0, "lat": 0.0, "lon": 0.0 },
            "corrupted_string",
            { "t": "bad_t", "v": 20.0 },
            42,
            null,
            { "t": 1, "v": 25.0, "p": 600, "u": 51.8, "b": 89, "e": 24, "wh": 0.2, "lat": 90.0001, "lon": 121.47 },
            { "t": 2, "v": 26.0, "p": 620, "u": 51.7, "b": 89, "e": 24, "wh": 0.4, "lat": 31.23, "lon": -180.0001 },
            { "t": 3, "v": 28.0, "p": 700, "u": 51.5, "b": 88, "e": 23, "wh": 0.6, "lat": 31.23, "lon": 121.47, "alt": 10.0 }
          ]
        }
        """
        let log = try JSONDecoder().decode(
            RideDetailLog.self,
            from: XCTUnwrap(logJSON.data(using: .utf8))
        )
        XCTAssertEqual(log.schemaVersion, 1)
        XCTAssertEqual(log.samples.count, 4)
        // (0,0), lat > 90, and lon < -180 must all be excluded from gpsSamples
        XCTAssertEqual(log.gpsSamples.count, 1)
        XCTAssertEqual(log.gpsSamples[0].elapsedSec, 3)

        // Direct coordinateWGS84 non-finite & boundary tests
        XCTAssertNil(Self.sample(lat: 0, lon: 0).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: 90.1, lon: 10).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: -90.1, lon: 10).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: 10, lon: 180.1).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: 10, lon: -180.1).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: .nan, lon: 121.47).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: 31.23, lon: .infinity).coordinateWGS84)
        XCTAssertNil(Self.sample(lat: 31.23, lon: -.infinity).coordinateWGS84)
        XCTAssertNotNil(Self.sample(lat: 90.0, lon: -180.0).coordinateWGS84)

        // Non-finite export sanitization & downsampling edge bounds
        let nonFiniteLog = RideDetailLog(
            rideId: UUID(),
            samples: [
                RideSamplePoint(
                    elapsedSec: .nan,
                    speedKmh: .infinity,
                    powerWatts: -.infinity,
                    voltageV: .nan,
                    batteryPercent: .nan,
                    whPerKm: .infinity,
                    cumulativeEnergyWh: .nan,
                    latitude: 31.23,
                    longitude: 121.47,
                    altitudeM: .nan
                )
            ]
        )
        let csv = nonFiniteLog.exportDetailCSV(startedAt: Date(timeIntervalSince1970: 1_760_000_000))
        XCTAssertFalse(csv.lowercased().contains("nan"))
        XCTAssertFalse(csv.lowercased().contains("inf"))
        let gpx = nonFiniteLog.exportGPX(startedAt: Date(timeIntervalSince1970: 1_760_000_000), name: "Edge <Ride>")
        XCTAssertFalse(gpx.lowercased().contains("nan"))
        XCTAssertFalse(gpx.lowercased().contains("inf"))
        XCTAssertTrue(gpx.contains("<name>Edge &lt;Ride&gt;</name>"))
        XCTAssertEqual(nonFiniteLog.downsampled(maxPoints: 0), [])
        XCTAssertEqual(nonFiniteLog.downsampled(maxPoints: -5), [])
    }

    // MARK: - E2E_T2_A2_03 (F7)

    func test_E2E_T2_A2_03_BatteryPackSpecBoundaryVoltages() throws {
        // Explicit nominal platforms
        for platform in [BatteryVoltagePlatform.auto, .v48, .v60, .v72, .v84, .v96] {
            let spec = BatteryPackSpec(platform: platform, chemistry: .ncm, capacityAh: 40.0, baseWhPerKm: 28.0)
            let decoded = try JSONDecoder().decode(BatteryPackSpec.self, from: JSONEncoder().encode(spec))
            XCTAssertEqual(decoded.platform, platform)
        }

        // Unknown platform integers fall back to .auto
        let unknownPlatform = try JSONDecoder().decode(BatteryVoltagePlatform.self, from: XCTUnwrap("999".data(using: .utf8)))
        XCTAssertEqual(unknownPlatform, .auto)
        let negativePlatform = try JSONDecoder().decode(BatteryVoltagePlatform.self, from: XCTUnwrap("-48".data(using: .utf8)))
        XCTAssertEqual(negativePlatform, .auto)

        // Boundary sanitization for capacityAh (must be > 1.0 else 30.0) and baseWhPerKm (must be > 5.0 else 28.0)
        let zeroPack = BatteryPackSpec(platform: .v48, capacityAh: 0, baseWhPerKm: 0)
        XCTAssertEqual(zeroPack.capacityAh, 30.0)
        XCTAssertEqual(zeroPack.baseWhPerKm, 28.0)

        let thresholdEqualPack = BatteryPackSpec(platform: .v60, capacityAh: 1.0, baseWhPerKm: 5.0)
        XCTAssertEqual(thresholdEqualPack.capacityAh, 30.0)
        XCTAssertEqual(thresholdEqualPack.baseWhPerKm, 28.0)

        let justAbovePack = BatteryPackSpec(platform: .v72, capacityAh: 1.01, baseWhPerKm: 5.01)
        XCTAssertEqual(justAbovePack.capacityAh, 1.01, accuracy: 0.0001)
        XCTAssertEqual(justAbovePack.baseWhPerKm, 5.01, accuracy: 0.0001)

        let extremeInvalidPack = BatteryPackSpec(platform: .v96, capacityAh: .nan, baseWhPerKm: .infinity)
        XCTAssertEqual(extremeInvalidPack.capacityAh, 30.0)
        XCTAssertEqual(extremeInvalidPack.baseWhPerKm, 28.0)

        let extremeLargePack = BatteryPackSpec(platform: .v96, capacityAh: 500.0, baseWhPerKm: 250.0)
        XCTAssertEqual(extremeLargePack.capacityAh, 500.0)
        XCTAssertEqual(extremeLargePack.baseWhPerKm, 250.0)

        // JSON decode of invalid negative/zero pack matches initializer invariants
        let decodedInvalid = try JSONDecoder().decode(
            BatteryPackSpec.self,
            from: XCTUnwrap("{\"platform\":72,\"capacityAh\":-5,\"baseWhPerKm\":0}".data(using: .utf8))
        )
        XCTAssertEqual(decodedInvalid.platform, .v72)
        XCTAssertEqual(decodedInvalid.capacityAh, 30.0)
        XCTAssertEqual(decodedInvalid.baseWhPerKm, 28.0)

        // CalibrationSpec [0.20, 3.50], ScaleSpec, and AutoRidePolicy boundary clamping
        XCTAssertEqual(CalibrationSpec(circumferenceMeters: 0.19).circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters)
        XCTAssertEqual(CalibrationSpec(circumferenceMeters: 0.20).circumferenceMeters, 0.20, accuracy: 0.0001)
        XCTAssertEqual(CalibrationSpec(circumferenceMeters: 3.50).circumferenceMeters, 3.50, accuracy: 0.0001)
        XCTAssertEqual(CalibrationSpec(circumferenceMeters: 3.51).circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters)
        XCTAssertEqual(CalibrationSpec(circumferenceMeters: .nan).circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters)

        let scale = ScaleSpec(maxSpeedScale: 77, maxPowerWatts: 100.0)
        XCTAssertEqual(scale.maxSpeedScale, 80)
        XCTAssertEqual(scale.maxPowerWatts, 3000.0)

        let autoRide = AutoRidePolicy(gracePeriodSeconds: 500, promotionMinSpeedKmh: -1, powerOffDebounceSeconds: .nan)
        XCTAssertEqual(autoRide.gracePeriodSeconds, 300)
        XCTAssertEqual(AutoRidePolicy(gracePeriodSeconds: -5).gracePeriodSeconds, 10)
        XCTAssertEqual(autoRide.promotionMinSpeedKmh, 5.0)
        XCTAssertEqual(autoRide.powerOffDebounceSeconds, 3.0)
    }

    // MARK: - E2E_T2_A2_04 (F6, F10)

    func test_E2E_T2_A2_04_CredentialLoadResultCorruptedVsNotConfigured() throws {
        let notConfigured: CredentialLoadResult<Data> = .notConfigured
        let corrupted: CredentialLoadResult<Data> = .corrupted(reason: "Malformed JSON")
        let loaded: CredentialLoadResult<Data> = .loaded(Data([0x01, 0x02]))

        XCTAssertNotEqual(notConfigured, corrupted)
        XCTAssertNotEqual(notConfigured, loaded)
        XCTAssertNotEqual(corrupted, loaded)
        XCTAssertNil(notConfigured.value)
        XCTAssertNil(corrupted.value)
        XCTAssertEqual(loaded.value, Data([0x01, 0x02]))

        let store = E2EFaultSecretStore()
        let profileA = UUID()
        let profileB = UUID()

        // Unconfigured keys return .notConfigured
        XCTAssertEqual(store.loadProfileSecret(profileID: profileA, pluginID: "head", key: "cred"), .notConfigured)
        XCTAssertEqual(store.loadGlobalSecret(scope: "nav", key: "api"), .notConfigured)

        // Corrupt payload injection returns .corrupted (never .notConfigured)
        store.injectCorruptProfilePayload(profileID: profileA, pluginID: "head", key: "cred", reason: "Truncated blob")
        XCTAssertEqual(
            store.loadProfileSecret(profileID: profileA, pluginID: "head", key: "cred"),
            .corrupted(reason: "Truncated blob")
        )
        XCTAssertEqual(store.loadProfileSecret(profileID: profileB, pluginID: "head", key: "cred"), .notConfigured)

        store.injectCorruptGlobalPayload(scope: "nav", key: "api", reason: "Checksum mismatch")
        XCTAssertEqual(store.loadGlobalSecret(scope: "nav", key: "api"), .corrupted(reason: "Checksum mismatch"))
        XCTAssertEqual(store.loadGlobalString(scope: "nav", key: "api"), .corrupted(reason: "Checksum mismatch"))

        // Invalid UTF-8 bytes saved into global secret -> loadGlobalSecret returns .loaded, loadGlobalString returns .corrupted
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0xC0])
        try store.saveGlobalSecret(invalidUTF8, scope: "nav", key: "api")
        XCTAssertEqual(store.loadGlobalSecret(scope: "nav", key: "api"), .loaded(invalidUTF8))
        if case .corrupted(let reason) = store.loadGlobalString(scope: "nav", key: "api") {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected invalid UTF-8 string secret to return .corrupted")
        }

        // Deleting restores .notConfigured
        try store.deleteGlobalSecret(scope: "nav", key: "api")
        try store.deleteProfileSecret(profileID: profileA, pluginID: "head", key: "cred")
        XCTAssertEqual(store.loadGlobalSecret(scope: "nav", key: "api"), .notConfigured)
        XCTAssertEqual(store.loadProfileSecret(profileID: profileA, pluginID: "head", key: "cred"), .notConfigured)

        // Verify FixtureLoader credential fixtures & missing-fixture error path
        let legacyCredData = try FixtureLoader.legacyNinebotCredentialData()
        let legacyCred = try FixtureLoader.loadLegacyNinebotCredential()
        XCTAssertEqual(legacyCred.nusChannel, "nordic")
        XCTAssertEqual(legacyCred.pwd.count, 32)
        try store.saveProfileSecret(legacyCredData, profileID: profileA, pluginID: "head", key: "cred")
        XCTAssertEqual(store.loadProfileSecret(profileID: profileA, pluginID: "head", key: "cred"), .loaded(legacyCredData))

        let unknownNusCred = try FixtureLoader.loadLegacyNinebotUnknownNUS()
        XCTAssertEqual(unknownNusCred.nusChannel, "future_channel_v9")
        let credText = try FixtureLoader.loadString(named: "legacy_ninebot_unknown_nus.json")
        XCTAssertTrue(credText.contains("future_channel_v9"))

        XCTAssertThrowsError(try FixtureLoader.loadData(named: "nonexistent_fixture.json")) { error in
            XCTAssertEqual(error as? FixtureLoaderError, .missingFixture("nonexistent_fixture.json"))
        }
    }

    // MARK: - E2E_T2_A2_05 (F6)

    func test_E2E_T2_A2_05_PowerEvidenceIneligibleTierNeverPromotes() throws {
        let triggeringTiers: Set<PowerEvidence.EligibilityTier> = [.ignitionSwitched, .motionDerived, .displayLink]
        let nonTriggeringTiers: [PowerEvidence.EligibilityTier] = [.ineligible, .unknown]

        for tier in nonTriggeringTiers {
            XCTAssertFalse(triggeringTiers.contains(tier))
        }

        // Even with state == .on, an .ineligible tier must remain .ineligible (BMS / phone GPS / standby BLE)
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: "plugin.bms", displayLabel: "Smart BMS")
        let ineligibleOn = PowerEvidence(
            origin: bmsOrigin,
            state: .on,
            tier: .ineligible,
            observedUptime: 50.0,
            reason: "BMS passive broadcast while parked"
        )
        XCTAssertEqual(ineligibleOn.state, .on)
        XCTAssertEqual(ineligibleOn.tier, .ineligible)
        XCTAssertFalse(triggeringTiers.contains(ineligibleOn.tier))

        let obs = TelemetryObservation(
            origin: bmsOrigin,
            observedUptime: 50.0,
            batteryPercent: 80.0,
            powerEvidence: ineligibleOn
        )
        XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
        XCTAssertEqual(obs.powerEvidence?.state, .on)

        // Unknown future tier/state in Codable must fall back to .unknown (never promote to a triggering tier)
        let unknownEvidenceJSON = """
        {
          "origin": { "domain": "batteryBMS", "pluginID": "plugin.bms", "displayLabel": "BMS" },
          "state": "on",
          "tier": "future_passive_tier",
          "observedUptime": "invalid",
          "reason": "future"
        }
        """
        let decodedEvidence = try JSONDecoder().decode(
            PowerEvidence.self,
            from: XCTUnwrap(unknownEvidenceJSON.data(using: .utf8))
        )
        XCTAssertEqual(decodedEvidence.state, .on)
        XCTAssertEqual(decodedEvidence.tier, .unknown)
        XCTAssertFalse(triggeringTiers.contains(decodedEvidence.tier))
        XCTAssertEqual(decodedEvidence.observedUptime, 0)

        // Verify powerEvidence field is tracked in TelemetryField and FieldOwnershipMap
        XCTAssertTrue(TelemetryField.allCases.contains(.powerEvidence))
        let ownership = FieldOwnershipMap(owners: [.powerEvidence: bmsOrigin])
        XCTAssertEqual(ownership[.powerEvidence], bmsOrigin)
    }

    // MARK: - Helpers

    private static func sample(lat: Double, lon: Double) -> RideSamplePoint {
        RideSamplePoint(
            elapsedSec: 0,
            speedKmh: 0,
            powerWatts: 0,
            voltageV: 52.0,
            batteryPercent: 80.0,
            whPerKm: 25.0,
            cumulativeEnergyWh: 0,
            latitude: lat,
            longitude: lon
        )
    }
}
