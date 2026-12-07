import XCTest
@testable import ERideDomain

final class LossyPersistenceTests: XCTestCase {

    // MARK: - 1. Legacy lingbo_ride_history.json Record Decoding

    func testLegacyRideSessionRecordDecodesWithoutSchemaVersionOrProfileID() throws {
        let legacyJSON = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "startedAt": 750000000,
            "endedAt": 750000600,
            "distanceKm": 4.2,
            "durationSec": 600,
            "maxSpeedKmh": 42.5,
            "avgSpeedKmh": 25.2,
            "peakPowerWatts": 1850,
            "peakRegenWatts": 320,
            "circumferenceMeters": 0.8286,
            "primarySource": "lingbo_ble"
          }
        ]
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let records = try JSONDecoder().decode([RideSessionRecord].self, from: data)
        XCTAssertEqual(records.count, 1)

        let record = records[0]
        XCTAssertEqual(record.id, UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        XCTAssertEqual(record.schemaVersion, 1)
        XCTAssertNil(record.vehicleProfileID)
        XCTAssertEqual(record.vehicleNameSnapshot, "历史车辆")
        XCTAssertEqual(record.distanceKm, 4.2, accuracy: 0.001)
        XCTAssertEqual(record.durationSec, 600, accuracy: 0.001)
        XCTAssertEqual(record.maxSpeedKmh, 42.5, accuracy: 0.001)
        XCTAssertEqual(record.avgSpeedKmh, 25.2, accuracy: 0.001)
        XCTAssertEqual(record.peakPowerWatts, 1850, accuracy: 0.001)
        XCTAssertEqual(record.peakRegenWatts, 320, accuracy: 0.001)
        XCTAssertEqual(record.circumferenceMeters, 0.8286, accuracy: 0.0001)
        XCTAssertEqual(record.primarySourceRaw, "lingbo_ble")
        XCTAssertEqual(record.primaryDomain, .controller)
        XCTAssertTrue(record.hasAuthoritativePowerSource)
        XCTAssertNil(record.netEnergyWh)
        XCTAssertNil(record.avgWhPerKm)
    }

    // MARK: - 2. Legacy gps_imu Non-Mutation & Authoritative Power Inference

    func testLegacyGPSIMUNonMutationAndAuthoritativePowerInference() throws {
        let legacyJSON = """
        [
          {
            "id": "22222222-2222-2222-2222-222222222222",
            "startedAt": 750000000,
            "endedAt": 750000300,
            "distanceKm": 2.6,
            "durationSec": 300,
            "maxSpeedKmh": 47.7,
            "avgSpeedKmh": 21.3,
            "peakPowerWatts": 3101,
            "peakRegenWatts": 400,
            "circumferenceMeters": 0.8286,
            "primarySource": "gps_imu",
            "netEnergyWh": 69.3
          },
          {
            "id": "33333333-3333-3333-3333-333333333333",
            "startedAt": 750001000,
            "endedAt": 750001100,
            "distanceKm": 0.8,
            "durationSec": 100,
            "maxSpeedKmh": 25.0,
            "avgSpeedKmh": 18.0,
            "peakPowerWatts": 0,
            "peakRegenWatts": 0,
            "circumferenceMeters": 0.8286,
            "primarySource": "simulated"
          },
          {
            "id": "44444444-4444-4444-4444-444444444444",
            "startedAt": 750002000,
            "endedAt": 750002100,
            "distanceKm": 0.1,
            "durationSec": 100,
            "maxSpeedKmh": 5.0,
            "avgSpeedKmh": 3.6,
            "peakPowerWatts": 0,
            "peakRegenWatts": 0,
            "circumferenceMeters": 0.8286,
            "primarySource": "none"
          }
        ]
        """
        let records = try JSONDecoder().decode([RideSessionRecord].self, from: XCTUnwrap(legacyJSON.data(using: .utf8)))
        XCTAssertEqual(records.count, 3)

        // gps_imu must NOT be mutated even with high peakPowerWatts / netEnergyWh
        XCTAssertEqual(records[0].primarySourceRaw, "gps_imu")
        XCTAssertEqual(records[0].primaryDomain, .phoneSensor)
        XCTAssertFalse(records[0].hasAuthoritativePowerSource)

        XCTAssertEqual(records[1].primarySourceRaw, "simulated")
        XCTAssertEqual(records[1].primaryDomain, .simulator)
        XCTAssertFalse(records[1].hasAuthoritativePowerSource)

        XCTAssertEqual(records[2].primarySourceRaw, "none")
        XCTAssertNil(records[2].primaryDomain)
        XCTAssertFalse(records[2].hasAuthoritativePowerSource)
    }

    // MARK: - 3. Forward-Compatible Enum & Missing/Extra Field Tolerance on RideSessionRecord

    func testForwardCompatibleRideSessionRecordAndV2RoundTrip() throws {
        let forwardJSON = """
        {
          "schemaVersion": 99,
          "primarySource": "future_can_bus_v9",
          "primaryDomain": "warp_drive",
          "extraUnknownField": { "nested": [1, 2, 3] }
        }
        """
        let decoded = try JSONDecoder().decode(RideSessionRecord.self, from: XCTUnwrap(forwardJSON.data(using: .utf8)))
        XCTAssertEqual(decoded.schemaVersion, 99)
        XCTAssertEqual(decoded.primarySourceRaw, "future_can_bus_v9")
        XCTAssertEqual(decoded.primaryDomain, .unknown)
        XCTAssertTrue(decoded.hasAuthoritativePowerSource)
        XCTAssertEqual(decoded.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)
        XCTAssertEqual(decoded.distanceKm, 0)

        let emptyJSON = "{}"
        let minimal = try JSONDecoder().decode(RideSessionRecord.self, from: XCTUnwrap(emptyJSON.data(using: .utf8)))
        XCTAssertEqual(minimal.schemaVersion, 1)
        XCTAssertEqual(minimal.vehicleNameSnapshot, "历史车辆")
        XCTAssertFalse(minimal.hasAuthoritativePowerSource)

        // Full v2 round-trip
        let profileID = UUID()
        let rideID = UUID()
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let end = Date(timeIntervalSince1970: 1_760_000_500)
        let v2 = RideSessionRecord(
            id: rideID,
            vehicleProfileID: profileID,
            vehicleNameSnapshot: "城市通勤车",
            startedAt: start,
            endedAt: end,
            distanceKm: 5.5,
            durationSec: 500,
            maxSpeedKmh: 44.0,
            avgSpeedKmh: 33.0,
            peakPowerWatts: 2200,
            peakRegenWatts: 450,
            circumferenceMeters: 0.85,
            primarySourceRaw: "controller.serial",
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 90.0,
            avgWhPerKm: 16.4,
            startBatteryPercent: 90,
            endBatteryPercent: 80,
            minVoltageV: 50.0,
            maxVoltageV: 52.0,
            sampleCount: 500,
            hasGPSRoute: true
        )
        let encoded = try JSONEncoder().encode(v2)
        let roundTripped = try JSONDecoder().decode(RideSessionRecord.self, from: encoded)
        XCTAssertEqual(roundTripped, v2)
    }

    // MARK: - 4. RideDetailLog & RideSamplePoint Lossy Decoding + Utilities

    func testRideDetailLogAndSamplePointLossyDecodingAndExports() throws {
        let logJSON = """
        {
          "rideId": "55555555-5555-5555-5555-555555555555",
          "samples": [
            { "t": 0, "v": 20.5, "p": 650, "u": 52.1, "b": 90, "e": 26.0, "wh": 0.0, "lat": 31.23, "lon": 121.47, "alt": 12.0 },
            "corrupted_string_entry",
            { "t": 1, "extraUnknown": true },
            { "t": "bad_type_should_be_skipped", "v": 10 },
            { "t": 2, "v": 0, "p": 0, "u": 51.8, "b": 89, "e": 25.0, "wh": 0.2, "lat": 0, "lon": 0 },
            { "t": 3, "v": 30.0, "p": 1200, "u": 51.5, "b": 88, "e": 24.0, "wh": 0.5, "lat": 95.0, "lon": 121.47 },
            { "t": 4, "v": 35.0, "p": 1400, "u": 51.2, "b": 87, "e": 23.5, "wh": 0.9, "lat": 31.24, "lon": 121.48, "alt": 14.0 }
          ]
        }
        """
        let log = try JSONDecoder().decode(RideDetailLog.self, from: XCTUnwrap(logJSON.data(using: .utf8)))
        XCTAssertEqual(log.schemaVersion, 1)
        XCTAssertEqual(log.rideId, UUID(uuidString: "55555555-5555-5555-5555-555555555555"))
        // 5 decodable objects ("corrupted_string_entry" and {"t": "bad_type..."} are skipped cleanly)
        XCTAssertEqual(log.samples.count, 5)
        XCTAssertEqual(log.samples[0].elapsedSec, 0)
        XCTAssertEqual(log.samples[1].elapsedSec, 1)
        XCTAssertEqual(log.samples[1].speedKmh, 0)
        XCTAssertEqual(log.samples[4].elapsedSec, 4)

        // (0,0) and lat=95.0 must be filtered out of gpsSamples
        XCTAssertEqual(log.gpsSamples.count, 2)
        XCTAssertNil(RideSamplePoint(elapsedSec: 0, speedKmh: 0, powerWatts: 0, voltageV: 0, batteryPercent: 0, whPerKm: 0, cumulativeEnergyWh: 0, latitude: .nan, longitude: 120).coordinateWGS84)
        XCTAssertNil(RideSamplePoint(elapsedSec: 0, speedKmh: 0, powerWatts: 0, voltageV: 0, batteryPercent: 0, whPerKm: 0, cumulativeEnergyWh: 0, latitude: 31, longitude: .infinity).coordinateWGS84)

        // Downsampling preserves first, last, and peak points within maxPoints
        let largeSamples: [RideSamplePoint] = (0..<300).map { (i: Int) -> RideSamplePoint in
            let speed: Double = i == 150 ? 60.0 : 25.0
            let power: Double = i == 150 ? 2800.0 : 500.0
            return RideSamplePoint(
                elapsedSec: Double(i),
                speedKmh: speed,
                powerWatts: power,
                voltageV: 52.0,
                batteryPercent: 85.0,
                whPerKm: 25.0,
                cumulativeEnergyWh: Double(i) * 0.1
            )
        }
        let largeLog = RideDetailLog(rideId: UUID(), samples: largeSamples)
        let downsampled = largeLog.downsampled(maxPoints: 60)
        XCTAssertLessThanOrEqual(downsampled.count, 60)
        XCTAssertEqual(downsampled.first?.elapsedSec, 0)
        XCTAssertEqual(downsampled.last?.elapsedSec, 299)
        XCTAssertTrue(downsampled.contains(where: { $0.elapsedSec == 150 }))

        // CSV & GPX exports use ERideDash creator and escape XML
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let csv = log.exportDetailCSV(startedAt: start)
        XCTAssertTrue(csv.hasPrefix("timestamp,elapsed_sec,speed_kmh,power_w,voltage_v,battery_pct,wh_per_km,energy_wh,lat_wgs84,lon_wgs84,alt_m"))
        XCTAssertEqual(csv.split(separator: "\n").count, 6)

        let gpx = log.exportGPX(startedAt: start, name: "A & B <Test>")
        XCTAssertTrue(gpx.contains("creator=\"ERideDash\""))
        XCTAssertTrue(gpx.contains("<name>A &amp; B &lt;Test&gt;</name>"))
        XCTAssertTrue(gpx.contains("<trkpt lat=\"31.230000\" lon=\"121.470000\">"))
    }

    // MARK: - 5. VehicleProfile & Nested Policy Lossy Codable

    func testVehicleProfileMinimalLossyDecodingUnknownEnumsAndRoundTrip() throws {
        let minimalJSON = """
        {
          "id": "66666666-6666-6666-6666-666666666666",
          "name": "Test Bike"
        }
        """
        let minimal = try JSONDecoder().decode(VehicleProfile.self, from: XCTUnwrap(minimalJSON.data(using: .utf8)))
        XCTAssertEqual(minimal.id, UUID(uuidString: "66666666-6666-6666-6666-666666666666"))
        XCTAssertEqual(minimal.name, "Test Bike")
        XCTAssertEqual(minimal.batteryPack.platform, .auto)
        XCTAssertEqual(minimal.batteryPack.chemistry, .ncm)
        XCTAssertEqual(minimal.batteryPack.batteryPercentSourcePreference, .automatic)
        XCTAssertTrue(minimal.fieldAuthority.allowVoltageEstimatedSOCFallback)
        XCTAssertEqual(minimal.autoRide.gracePeriodSeconds, 30)
        XCTAssertEqual(minimal.pluginConfigs, [:])

        let unknownEnumJSON = """
        {
          "name": "Future Vehicle",
          "batteryPack": {
            "platform": 999,
            "chemistry": "solid_state",
            "batteryPercentSourcePreference": "ai"
          },
          "rangePolicy": {
            "mode": "future"
          },
          "fieldAuthority": {
            "speedPriority": ["controller", "quantum_link"],
            "batteryPercentPriority": ["future_bms", "vehicleHead"]
          },
          "autoRide": {
            "gracePeriodSeconds": 999
          },
          "calibration": {
            "circumferenceMeters": 99.0
          }
        }
        """
        let futureProfile = try JSONDecoder().decode(VehicleProfile.self, from: XCTUnwrap(unknownEnumJSON.data(using: .utf8)))
        XCTAssertEqual(futureProfile.batteryPack.platform, .auto)
        XCTAssertEqual(futureProfile.batteryPack.chemistry, .ncm)
        XCTAssertEqual(futureProfile.batteryPack.batteryPercentSourcePreference, .automatic)
        XCTAssertEqual(futureProfile.rangePolicy.mode, .dynamicMeasuredWhPerKm)
        XCTAssertEqual(futureProfile.fieldAuthority.speedPriority, [.controller, .unknown])
        XCTAssertEqual(futureProfile.fieldAuthority.batteryPercentPriority, [.unknown, .vehicleHead])
        XCTAssertEqual(futureProfile.autoRide.gracePeriodSeconds, 300)
        XCTAssertEqual(futureProfile.calibration.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)

        // 84V / 96V platforms, pluginConfigs, template & phoneOnlyPreset round-trip
        let configPayload = Data([0x01, 0x02, 0x03, 0x04])
        let custom = VehicleProfile.template(
            name: "长续航改装车",
            vehiclePluginID: "plugin.vehicle.generic",
            displayPluginID: "plugin.display.generic",
            controllerPluginID: "plugin.controller.generic",
            batteryPluginID: "plugin.battery.generic",
            batteryPack: BatteryPackSpec(
                platform: .v96,
                chemistry: .lfp,
                capacityAh: 55.0,
                baseWhPerKm: 32.0,
                batteryPercentSourcePreference: .preferVehicleOrBMS
            ),
            pluginConfigs: ["plugin.controller.generic": configPayload]
        )
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(VehicleProfile.self, from: encoded)
        XCTAssertEqual(decoded, custom)
        XCTAssertEqual(decoded.batteryPack.platform, .v96)
        XCTAssertEqual(decoded.pluginConfigs["plugin.controller.generic"], configPayload)

        let v84 = BatteryPackSpec(platform: .v84)
        let decodedV84 = try JSONDecoder().decode(BatteryPackSpec.self, from: JSONEncoder().encode(v84))
        XCTAssertEqual(decodedV84.platform, .v84)

        let phoneOnly = VehicleProfile.phoneOnlyPreset()
        XCTAssertEqual(phoneOnly.fieldAuthority.speedPriority, [.phoneSensor])
        XCTAssertFalse(phoneOnly.autoRide.enabled)
    }

    // MARK: - 6. CredentialLoadResult, Screen/Theme/Nav/Weather, CommandGuard, Ports

    func testCredentialLoadResultAndScreenAndThemeModels() throws {
        let notConfigured: CredentialLoadResult<String> = .notConfigured
        let loaded: CredentialLoadResult<String> = .loaded("secret-token")
        let corrupted: CredentialLoadResult<String> = .corrupted(reason: "Invalid UTF-8")
        XCTAssertNil(notConfigured.value)
        XCTAssertEqual(loaded.value, "secret-token")
        XCTAssertNil(corrupted.value)
        XCTAssertNotEqual(notConfigured, corrupted)

        // Pure Foundation Haversine accuracy
        let origin = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        XCTAssertEqual(origin.distanceMeters(to: origin), 0, accuracy: 0.001)

        let northDelta = NavigationGeoPoint(latitude: 31.2404, longitude: 121.4737)
        XCTAssertEqual(origin.distanceMeters(to: northDelta), 1111.9, accuracy: 5.0)
        XCTAssertEqual(origin.bearingDegrees(to: northDelta), 0.0, accuracy: 0.5)

        let southPoint = NavigationGeoPoint(latitude: -33.8688, longitude: 151.2093)
        XCTAssertGreaterThan(origin.distanceMeters(to: southPoint), 7_800_000)

        // WeatherAlertLevel unknown fallback & bannerAlpha cycle
        let unknownAlert = try JSONDecoder().decode(WeatherAlertLevel.self, from: XCTUnwrap("99".data(using: .utf8)))
        XCTAssertEqual(unknownAlert, .none)

        let weather = WeatherReading(
            conditionText: "小雨",
            temperatureC: 18.0,
            alertLevel: .rainingNow,
            alertText: "当前正在降雨，注意路滑",
            alertSinceUptime: 100.0
        )
        XCTAssertEqual(weather.bannerAlpha(atUptime: 99.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(weather.bannerAlpha(atUptime: 100.35), 1.0, accuracy: 0.001)
        XCTAssertEqual(weather.bannerAlpha(atUptime: 112.5), 0.0, accuracy: 0.001)
        // Repeats every 600s
        XCTAssertEqual(weather.bannerAlpha(atUptime: 700.35), 1.0, accuracy: 0.001)

        // TirePressureReading threshold boundaries
        XCTAssertTrue(TirePressureReading(frontPressureBar: 1.79).isFrontPressureAlert)
        XCTAssertFalse(TirePressureReading(frontPressureBar: 1.80).isFrontPressureAlert)
        XCTAssertFalse(TirePressureReading(rearPressureBar: 3.20).isRearPressureAlert)
        XCTAssertTrue(TirePressureReading(rearPressureBar: 3.21).isRearPressureAlert)
        XCTAssertFalse(TirePressureReading(frontTemperatureC: 59.9).isFrontTempAlert)
        XCTAssertTrue(TirePressureReading(frontTemperatureC: 60.0).isFrontTempAlert)
        XCTAssertTrue(TirePressureReading(rearTemperatureC: 60.0).hasAnyAlert)

        // UnifiedRideSnapshot nil handling
        let emptySnap = UnifiedRideSnapshot()
        XCTAssertEqual(emptySnap.cardinalHeading, "--")
        XCTAssertEqual(emptySnap.headingFormatted, "--")
        XCTAssertEqual(emptySnap.batteryStatusWord, "待读取")
        XCTAssertNil(emptySnap.speedKmh)
        XCTAssertNil(emptySnap.powerWatts)
    }

    func testCommandGuardDisplayFrameAndLocalNetworkContext() {
        let guardPolicy = DenyAllCommandGuardPolicy()
        let result = guardPolicy.validateOutbound(Data([0xAA, 0x55]), permission: .explicitUserPairing)
        XCTAssertFalse(result.isAllowed)

        XCTAssertLessThan(BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl)
        XCTAssertLessThan(BLELinkPermission.whitelistedDisplayControl, .explicitUserPairing)

        let frame = DisplayFrame(
            width: 848,
            height: 480,
            bytesPerRow: 848 * 4,
            pixelFormat: .bgra32,
            timestampUptime: 12.5,
            pixelData: Data(repeating: 0xFF, count: 16)
        )
        XCTAssertEqual(frame.width, 848)
        XCTAssertEqual(frame.height, 480)
        XCTAssertEqual(frame.pixelFormat, .bgra32)
        XCTAssertEqual(frame.pixelData?.count, 16)

        let net = LocalNetworkContext(
            wifiIP: nil,
            fallbackIP: "192.168.1.23",
            allIPv4Addresses: ["192.168.1.23"],
            hasCellular: true
        )
        XCTAssertEqual(net.preferredLocalIP, "192.168.1.23")
        XCTAssertTrue(LocalNetworkContext.isValidIPv4("192.168.1.23"))
        XCTAssertFalse(LocalNetworkContext.isValidIPv4("192.168.01.23"))
        XCTAssertFalse(LocalNetworkContext.isValidIPv4("999.1.1.1"))
        XCTAssertFalse(LocalNetworkContext.isValidIPv4("not-an-ip"))
    }

    // MARK: - 7. M1–M4 & L1–L2 Regression Tests

    func testM1NonFiniteAndOverflowFormattersDoNotTrap() {
        XCTAssertEqual(UnifiedRideSnapshot(tripDurationSec: .nan).durationFormatted, "00:00")
        XCTAssertEqual(UnifiedRideSnapshot(tripDurationSec: .infinity).durationFormatted, "00:00")
        XCTAssertEqual(UnifiedRideSnapshot(tripDurationSec: -.infinity).durationFormatted, "00:00")
        XCTAssertEqual(UnifiedRideSnapshot(tripDurationSec: -12.0).durationFormatted, "00:00")
        XCTAssertFalse(UnifiedRideSnapshot(tripDurationSec: 1e30).durationFormatted.isEmpty)
        XCTAssertEqual(UnifiedRideSnapshot(tripDurationSec: 3665).durationFormatted, "1:01:05")

        let badHUD = NavigationHUDState(
            distanceToManeuverMeters: .nan,
            remainingDistanceMeters: .infinity,
            remainingDurationSeconds: .infinity
        )
        XCTAssertEqual(badHUD.formattedManeuverDistance, "--")
        XCTAssertEqual(badHUD.formattedRemainingDistance, "--")
        XCTAssertEqual(badHUD.formattedRemainingTime, "--")

        let negativeHUD = NavigationHUDState(
            distanceToManeuverMeters: -5,
            remainingDistanceMeters: -.infinity,
            remainingDurationSeconds: -10
        )
        XCTAssertEqual(negativeHUD.formattedManeuverDistance, "--")
        XCTAssertEqual(negativeHUD.formattedRemainingDistance, "--")
        XCTAssertEqual(negativeHUD.formattedRemainingTime, "--")

        let boundaryHUD = NavigationHUDState(
            distanceToManeuverMeters: 999.9,
            remainingDistanceMeters: 999.9,
            remainingDurationSeconds: 1e30
        )
        XCTAssertEqual(boundaryHUD.formattedManeuverDistance, "1.0km")
        XCTAssertEqual(boundaryHUD.formattedRemainingDistance, "1.0km")
        XCTAssertFalse(boundaryHUD.formattedRemainingTime.isEmpty)

        let subKmHUD = NavigationHUDState(
            distanceToManeuverMeters: 994.0,
            remainingDistanceMeters: 994.0,
            remainingDurationSeconds: 90.0
        )
        XCTAssertEqual(subKmHUD.formattedManeuverDistance, "990米")
        XCTAssertEqual(subKmHUD.formattedRemainingDistance, "994m")
        XCTAssertEqual(subKmHUD.formattedRemainingTime, "约2分")
    }

    func testM2NavigationGeoPointPropagatesNaNForNonFiniteCoordinates() {
        let valid = NavigationGeoPoint(latitude: 31.23, longitude: 121.47)
        let nanLat = NavigationGeoPoint(latitude: .nan, longitude: 121.47)
        let infLon = NavigationGeoPoint(latitude: 31.23, longitude: .infinity)

        XCTAssertTrue(nanLat.distanceMeters(to: valid).isNaN)
        XCTAssertTrue(valid.distanceMeters(to: nanLat).isNaN)
        XCTAssertTrue(infLon.distanceMeters(to: valid).isNaN)
        XCTAssertTrue(nanLat.bearingDegrees(to: valid).isNaN)
        XCTAssertTrue(valid.bearingDegrees(to: infLon).isNaN)

        let bearing = valid.bearingDegrees(to: NavigationGeoPoint(latitude: 31.24, longitude: 121.47))
        XCTAssertGreaterThanOrEqual(bearing, 0.0)
        XCTAssertLessThan(bearing, 360.0)
    }

    func testM3DownsampledEnforcesMaxPointsAcrossAllBoundaries() {
        let samples: [RideSamplePoint] = (0..<10).map { (i: Int) -> RideSamplePoint in
            let speed: Double = i == 5 ? 60.0 : 20.0
            let power: Double = i == 5 ? 3000.0 : 400.0
            return RideSamplePoint(
                elapsedSec: Double(i),
                speedKmh: speed,
                powerWatts: power,
                voltageV: 52.0,
                batteryPercent: 80.0,
                whPerKm: 25.0,
                cumulativeEnergyWh: Double(i)
            )
        }
        let log = RideDetailLog(rideId: UUID(), samples: samples)

        for maxPts in -2...12 {
            let result = log.downsampled(maxPoints: maxPts)
            XCTAssertLessThanOrEqual(result.count, max(0, maxPts))
        }

        XCTAssertEqual(log.downsampled(maxPoints: 0), [])
        XCTAssertEqual(log.downsampled(maxPoints: 1).map(\.elapsedSec), [0])
        XCTAssertEqual(log.downsampled(maxPoints: 2).map(\.elapsedSec), [0, 9])
        XCTAssertEqual(log.downsampled(maxPoints: 3).map(\.elapsedSec), [0, 5, 9])

        let emptyLog = RideDetailLog(rideId: UUID(), samples: [])
        XCTAssertEqual(emptyLog.downsampled(maxPoints: 1), [])
        XCTAssertEqual(emptyLog.downsampled(maxPoints: 3), [])
    }

    func testM4FullTypeTolerantLossyCodable() throws {
        // 1. RideSessionRecord with wrong types, bad UUID, int primaryDomain, and ISO8601 dates
        let corruptRecordJSON = """
        {
          "id": "not-a-uuid",
          "vehicleProfileID": "bad-profile-uuid",
          "startedAt": "2026-12-05T12:00:00Z",
          "endedAt": "2026-12-05T12:10:00.500Z",
          "distanceKm": "wrong_string",
          "durationSec": true,
          "primaryDomain": 123,
          "hasAuthoritativePowerSource": "yes",
          "sampleCount": "many"
        }
        """
        let record = try JSONDecoder().decode(
            RideSessionRecord.self,
            from: XCTUnwrap(corruptRecordJSON.data(using: .utf8))
        )
        XCTAssertNil(record.vehicleProfileID)
        XCTAssertEqual(record.distanceKm, 0)
        XCTAssertEqual(record.durationSec, 0)
        XCTAssertEqual(record.primaryDomain, .unknown)
        XCTAssertFalse(record.hasAuthoritativePowerSource)
        XCTAssertNil(record.sampleCount)
        XCTAssertGreaterThan(record.endedAt.timeIntervalSince(record.startedAt), 600.0)

        // 2. VehicleProfile with per-entry pluginConfigs resilience, non-string array elements, non-array priority, ISO8601 date
        let validPayload = Data([0xAA, 0xBB, 0xCC]).base64EncodedString()
        let corruptProfileJSON = """
        {
          "id": "bad-uuid",
          "name": "Resilient Bike",
          "createdAt": "2026-12-05T08:00:00Z",
          "updatedAt": "not-a-date",
          "pluginConfigs": {
            "valid.plugin": "\(validPayload)",
            "corrupt.base64": "not_valid_base64!!!",
            "corrupt.number": 42,
            "corrupt.null": null
          },
          "fieldAuthority": {
            "speedPriority": [42, "controller", null, {"nested": true}, "quantum_link"],
            "powerPriority": "not_an_array",
            "batteryPercentPriority": []
          }
        }
        """
        let profile = try JSONDecoder().decode(
            VehicleProfile.self,
            from: XCTUnwrap(corruptProfileJSON.data(using: .utf8))
        )
        XCTAssertEqual(profile.name, "Resilient Bike")
        XCTAssertEqual(profile.pluginConfigs.count, 1)
        XCTAssertEqual(profile.pluginConfigs["valid.plugin"], Data([0xAA, 0xBB, 0xCC]))
        XCTAssertEqual(profile.fieldAuthority.speedPriority, [.controller, .unknown])
        XCTAssertEqual(profile.fieldAuthority.powerPriority, [.controller, .vehicleHead, .batteryBMS])
        XCTAssertEqual(profile.fieldAuthority.batteryPercentPriority, [])

        // 3. DashScreenProfile & RideDetailLog type mismatches
        let corruptScreenJSON = """
        {
          "width": "wide",
          "extraKeepouts": [123, {"id": "k1", "x": "bad"}]
        }
        """
        let screen = try JSONDecoder().decode(
            DashScreenProfile.self,
            from: XCTUnwrap(corruptScreenJSON.data(using: .utf8))
        )
        XCTAssertEqual(screen.width, 848)
        XCTAssertEqual(screen.extraKeepouts.count, 1)
        XCTAssertEqual(screen.extraKeepouts[0].id, "k1")
        XCTAssertEqual(screen.extraKeepouts[0].x, 0)

        let corruptLogJSON = """
        {
          "schemaVersion": "v2",
          "rideId": "bad-uuid",
          "samples": [
            {"t": 5, "v": "fast", "lat": "north"},
            {"t": "bad_t", "v": 20}
          ]
        }
        """
        let log = try JSONDecoder().decode(
            RideDetailLog.self,
            from: XCTUnwrap(corruptLogJSON.data(using: .utf8))
        )
        XCTAssertEqual(log.schemaVersion, 1)
        XCTAssertEqual(log.samples.count, 1)
        XCTAssertEqual(log.samples[0].elapsedSec, 5)
        XCTAssertEqual(log.samples[0].speedKmh, 0)
        XCTAssertNil(log.samples[0].latitude)
    }

    func testL1ExportsSanitizeNonFiniteValues() {
        let log = RideDetailLog(
            rideId: UUID(),
            samples: [
                RideSamplePoint(
                    elapsedSec: .nan,
                    speedKmh: .nan,
                    powerWatts: .infinity,
                    voltageV: -.infinity,
                    batteryPercent: .nan,
                    whPerKm: .infinity,
                    cumulativeEnergyWh: -.infinity,
                    latitude: 31.23,
                    longitude: 121.47,
                    altitudeM: .nan
                ),
                RideSamplePoint(
                    elapsedSec: 10.0,
                    speedKmh: 25.0,
                    powerWatts: 800.0,
                    voltageV: 52.0,
                    batteryPercent: 80.0,
                    whPerKm: 24.0,
                    cumulativeEnergyWh: 1.5,
                    latitude: .nan,
                    longitude: 121.47,
                    altitudeM: 12.0
                )
            ]
        )

        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let csv = log.exportDetailCSV(startedAt: start)
        let lowerCSV = csv.lowercased()
        XCTAssertFalse(lowerCSV.contains("nan"))
        XCTAssertFalse(lowerCSV.contains("inf"))
        let rows = csv.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(String(rows[1]), ",,,,,,,,31.230000,121.470000,")

        let gpx = log.exportGPX(startedAt: start, name: "Sanitized")
        let lowerGPX = gpx.lowercased()
        XCTAssertFalse(lowerGPX.contains("nan"))
        XCTAssertFalse(lowerGPX.contains("inf"))
        XCTAssertFalse(gpx.contains("<ele>"))
        XCTAssertFalse(gpx.contains("<time>"))
        XCTAssertTrue(gpx.contains("<trkpt lat=\"31.230000\" lon=\"121.470000\"></trkpt>"))
    }

    func testL2InitializerInvariantAlignmentWithCodable() throws {
        let directPack = BatteryPackSpec(capacityAh: -10, baseWhPerKm: -5)
        XCTAssertEqual(directPack.capacityAh, 30.0)
        XCTAssertEqual(directPack.baseWhPerKm, 28.0)

        let nanPack = BatteryPackSpec(capacityAh: .nan, baseWhPerKm: .infinity)
        XCTAssertEqual(nanPack.capacityAh, 30.0)
        XCTAssertEqual(nanPack.baseWhPerKm, 28.0)

        let decodedPack = try JSONDecoder().decode(
            BatteryPackSpec.self,
            from: XCTUnwrap("{\"capacityAh\":-10,\"baseWhPerKm\":-5}".data(using: .utf8))
        )
        XCTAssertEqual(decodedPack, directPack)

        let directCal = CalibrationSpec(circumferenceMeters: -1, previousCircumferenceMeters: .infinity)
        XCTAssertEqual(directCal.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters)
        XCTAssertEqual(directCal.previousCircumferenceMeters, CalibrationSpec.defaultCircumferenceMeters)

        let directScale = ScaleSpec(maxSpeedScale: 999, maxPowerWatts: .infinity)
        XCTAssertEqual(directScale.maxSpeedScale, 80)
        XCTAssertEqual(directScale.maxPowerWatts, 3000.0)

        let directAutoRide = AutoRidePolicy(
            gracePeriodSeconds: -50,
            promotionMinSpeedKmh: .nan,
            promotionMinPowerWatts: .infinity,
            archiveMinDistanceKm: -1.0
        )
        XCTAssertEqual(directAutoRide.gracePeriodSeconds, 10)
        XCTAssertEqual(directAutoRide.promotionMinSpeedKmh, 5.0)
        XCTAssertEqual(directAutoRide.promotionMinPowerWatts, 150.0)
        XCTAssertEqual(directAutoRide.archiveMinDistanceKm, 0.10)
    }

    func testDisplayWakeStateIsActiveOrWaking() {
        XCTAssertFalse(DisplayWakeState.disabled.isActiveOrWaking)
        XCTAssertFalse(DisplayWakeState.standby.isActiveOrWaking)
        XCTAssertTrue(DisplayWakeState.waking(modeID: "standard").isActiveOrWaking)
        XCTAssertFalse(DisplayWakeState.waking(modeID: "standard").isActive)
        XCTAssertTrue(DisplayWakeState.active(modeID: "standard", rttMs: 18.0).isActiveOrWaking)
        XCTAssertTrue(DisplayWakeState.active(modeID: "standard", rttMs: 18.0).isActive)
        XCTAssertFalse(DisplayWakeState.exitedByVehicle.isActiveOrWaking)
        XCTAssertFalse(DisplayWakeState.failed("timeout").isActiveOrWaking)
    }
}
