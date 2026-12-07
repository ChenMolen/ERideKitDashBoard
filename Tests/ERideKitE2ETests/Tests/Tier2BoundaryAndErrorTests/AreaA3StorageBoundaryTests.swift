import Foundation
import XCTest
import ERideDomain
import ERideCore
import E2ETestSupport

final class AreaA3StorageBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A3_01 (F9)

    func test_E2E_T2_A3_01_CorruptHistoryJSONRenamesToCorruptTimestampNoOverwrite() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideE2E-A3-01-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let historyURL = dir.appendingPathComponent("eridekit_ride_history.json")
        let firstCorruptPayload = Data("{not-a-valid-json-array!!!".utf8)
        try firstCorruptPayload.write(to: historyURL)

        let store1 = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(store1.records.isEmpty)
        XCTAssertNotNil(store1.lastLoadWarning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))

        let backupsAfterFirst = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }
            .sorted()
        XCTAssertEqual(backupsAfterFirst.count, 1)
        let firstBackupName = try XCTUnwrap(backupsAfterFirst.first)
        let firstSuffix = firstBackupName.replacingOccurrences(of: "eridekit_ride_history.json.corrupt.", with: "")
        XCTAssertNotNil(Int(firstSuffix))
        XCTAssertEqual(
            try Data(contentsOf: dir.appendingPathComponent(firstBackupName)),
            firstCorruptPayload
        )

        // Second corrupt file must NOT overwrite the first .corrupt.<ts> backup
        let secondCorruptPayload = Data("[456, \"not_a_record\"]".utf8) // non-empty array with all elements failing decode
        try secondCorruptPayload.write(to: historyURL)

        let store2 = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(store2.records.isEmpty)
        XCTAssertNotNil(store2.lastLoadWarning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))

        let backupsAfterSecond = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }
            .sorted()
        XCTAssertEqual(backupsAfterSecond.count, 2)
        XCTAssertEqual(
            try Data(contentsOf: dir.appendingPathComponent(firstBackupName)),
            firstCorruptPayload
        )
        let secondBackupName = try XCTUnwrap(backupsAfterSecond.first(where: { $0 != firstBackupName }))
        XCTAssertEqual(
            try Data(contentsOf: dir.appendingPathComponent(secondBackupName)),
            secondCorruptPayload
        )

        // Appending a valid record after quarantine creates a fresh history file without disturbing backups
        let validRecord = RideSessionRecord(
            vehicleNameSnapshot: "Recovered Bike",
            startedAt: Date(timeIntervalSince1970: 1_760_000_000),
            endedAt: Date(timeIntervalSince1970: 1_760_000_600),
            distanceKm: 2.5,
            durationSec: 600,
            maxSpeedKmh: 35.0,
            avgSpeedKmh: 15.0,
            peakPowerWatts: 900,
            peakRegenWatts: 0,
            circumferenceMeters: 1.36,
            primarySourceRaw: "controller.lingbo",
            primaryDomain: .controller
        )
        store2.append(validRecord)
        XCTAssertTrue(FileManager.default.fileExists(atPath: historyURL.path))
        XCTAssertEqual(store2.records.count, 1)

        let store3 = RideHistoryStore(baseDirectory: dir)
        XCTAssertEqual(store3.records.count, 1)
        XCTAssertEqual(store3.records.first?.id, validRecord.id)

        // Verify ProfileStore also quarantines corrupt JSON to .corrupt.<ts> without overwriting
        let profilesURL = dir.appendingPathComponent("eridekit_profiles.json")
        let corruptProfile1 = Data("not json".utf8)
        try corruptProfile1.write(to: profilesURL)
        let profileStore1 = ProfileStore(baseDirectory: dir)
        XCTAssertTrue(profileStore1.profiles.isEmpty)
        XCTAssertNil(profileStore1.activeProfileID)
        XCTAssertNotNil(profileStore1.lastLoadWarning)

        let corruptProfile2 = Data("{\"profiles\": [123]}".utf8)
        try corruptProfile2.write(to: profilesURL)
        let profileStore2 = ProfileStore(baseDirectory: dir)
        XCTAssertTrue(profileStore2.profiles.isEmpty)

        let profileBackups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("eridekit_profiles.json.corrupt.") }
        XCTAssertEqual(profileBackups.count, 2)
    }

    // MARK: - E2E_T2_A3_02 (F8, F9)

    func test_E2E_T2_A3_02_LegacyGPSIMUWithHighPowerNotMutatedToLingbo() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideE2E-A3-02-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RideHistoryStore(baseDirectory: dir)
        let profileID = UUID()

        // 1. Import bundled legacy fixture
        let fixtureData = try FixtureLoader.legacyLingboRideHistoryData()
        let importedCount = try store.importLegacyJSON(
            data: fixtureData,
            fallbackVehicleName: "Legacy Scooter",
            assignProfileID: profileID
        )
        XCTAssertEqual(importedCount, 2)

        let lingboRec = try XCTUnwrap(store.records.first(where: { $0.primarySourceRaw == "lingbo_ble" }))
        XCTAssertEqual(lingboRec.primaryDomain, .controller)
        XCTAssertTrue(lingboRec.hasAuthoritativePowerSource)
        XCTAssertEqual(lingboRec.vehicleProfileID, profileID)

        let fixtureGpsRec = try XCTUnwrap(store.records.first(where: { $0.primarySourceRaw == "gps_imu" }))
        XCTAssertEqual(fixtureGpsRec.primaryDomain, .phoneSensor)
        XCTAssertFalse(fixtureGpsRec.hasAuthoritativePowerSource)

        // 2. High-power (> 3000W) gps_imu legacy record must NEVER be mutated to Lingbo / .controller
        let highPowerGPSJSON = """
        [
          {
            "id": "33333333-3333-3333-3333-333333333333",
            "startedAt": 750020000,
            "endedAt": 750021200,
            "distanceKm": 10.0,
            "durationSec": 1200,
            "maxSpeedKmh": 58.0,
            "avgSpeedKmh": 30.0,
            "peakPowerWatts": 3600.0,
            "peakRegenWatts": 450.0,
            "circumferenceMeters": 1.36,
            "primarySource": "gps_imu",
            "netEnergyWh": 300.0,
            "avgWhPerKm": 30.0
          }
        ]
        """
        let secondImportCount = try store.importLegacyJSON(
            data: XCTUnwrap(highPowerGPSJSON.data(using: .utf8)),
            assignProfileID: profileID
        )
        XCTAssertEqual(secondImportCount, 1)

        let highPowerGPS = try XCTUnwrap(
            store.records.first(where: { $0.id == UUID(uuidString: "33333333-3333-3333-3333-333333333333") })
        )
        XCTAssertEqual(highPowerGPS.primarySourceRaw, "gps_imu")
        XCTAssertEqual(highPowerGPS.primaryDomain, .phoneSensor)
        XCTAssertFalse(highPowerGPS.hasAuthoritativePowerSource)

        // Learned Wh/km must exclude non-authoritative gps_imu records even when netEnergyWh is in 10...90 Wh/km
        XCTAssertNil(RideHistoryStore.computeLearnedWhPerKm(from: store.records, forProfileID: profileID))

        // 3. Invalid non-array JSON must throw invalidJSONArray
        XCTAssertThrowsError(try store.importLegacyJSON(data: XCTUnwrap("{\"not\": \"array\"}".data(using: .utf8)))) { error in
            XCTAssertEqual(error as? RideHistoryStore.ImportError, .invalidJSONArray)
        }
    }

    // MARK: - E2E_T2_A3_03 (F11)

    func test_E2E_T2_A3_03_ProfileStoreColdStartZeroVehicles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideE2E-A3-03-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ProfileStore(baseDirectory: dir)
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(store.activeProfileID)
        XCTAssertNil(store.activeProfile)
        XCTAssertNil(store.lastLoadWarning)
        XCTAssertNil(store.profile(for: UUID()))

        // Operations against nonexistent profile IDs on cold start remain safe no-ops
        let missingID = UUID()
        store.setActiveProfile(id: missingID)
        XCTAssertNil(store.activeProfileID)

        store.delete(id: missingID)
        XCTAssertTrue(store.profiles.isEmpty)

        let phantom = VehicleProfile.phoneOnlyPreset(name: "Phantom")
        store.update(phantom)
        XCTAssertTrue(store.profiles.isEmpty)
    }

    // MARK: - E2E_T2_A3_04 (F10)

    func test_E2E_T2_A3_04_ScopedKeychainCorruptPayloadDoesNotReturnNotConfigured() throws {
        let profileA = UUID()
        let profileB = UUID()
        let pluginID = "vehicle.ninebot"
        let key = "ninebot_enc2_credential_v1"

        // 1. E2EFaultSecretStore boundary checks
        let faultStore = E2EFaultSecretStore()
        XCTAssertEqual(faultStore.loadProfileSecret(profileID: profileA, pluginID: pluginID, key: key), .notConfigured)
        faultStore.injectCorruptProfilePayload(profileID: profileA, pluginID: pluginID, key: key, reason: "Corrupt blob")
        let faultProfileRes = faultStore.loadProfileSecret(profileID: profileA, pluginID: pluginID, key: key)
        XCTAssertNotEqual(faultProfileRes, .notConfigured)
        XCTAssertEqual(faultProfileRes, .corrupted(reason: "Corrupt blob"))
        XCTAssertEqual(faultStore.loadProfileSecret(profileID: profileB, pluginID: pluginID, key: key), .notConfigured)

        // 2. ERideCore.InMemorySecretStore corrupt injection & invalid UTF-8 string boundary
        let coreStore = InMemorySecretStore()
        XCTAssertEqual(coreStore.loadProfileSecret(profileID: profileA, pluginID: pluginID, key: key), .notConfigured)
        XCTAssertEqual(coreStore.loadGlobalSecret(scope: "amap", key: "web_service_key"), .notConfigured)

        coreStore.injectCorruptedProfileSecret(profileID: profileA, pluginID: pluginID, key: key, reason: "errSecDecode")
        let coreProfileRes = coreStore.loadProfileSecret(profileID: profileA, pluginID: pluginID, key: key)
        XCTAssertNotEqual(coreProfileRes, .notConfigured)
        XCTAssertEqual(coreProfileRes, .corrupted(reason: "errSecDecode"))

        coreStore.injectCorruptedGlobalSecret(scope: "amap", key: "web_service_key", reason: "Keychain item damaged")
        let coreGlobalRes = coreStore.loadGlobalString(scope: "amap", key: "web_service_key")
        XCTAssertNotEqual(coreGlobalRes, .notConfigured)
        XCTAssertEqual(coreGlobalRes, .corrupted(reason: "Keychain item damaged"))

        // Invalid UTF-8 bytes stored in global secret -> loadGlobalString returns .corrupted (never .notConfigured)
        try coreStore.saveGlobalSecret(Data([0xFF, 0xFE, 0x80, 0xC0]), scope: "amap", key: "web_service_key")
        if case .corrupted(let reason) = coreStore.loadGlobalString(scope: "amap", key: "web_service_key") {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected invalid UTF-8 bytes to yield .corrupted, not .notConfigured or .loaded")
        }

        // Verify ScopedKeychainStore service naming isolates per profile and plugin
        let svcA = ScopedKeychainStore.profileService(profileID: profileA, pluginID: pluginID)
        let svcB = ScopedKeychainStore.profileService(profileID: profileB, pluginID: pluginID)
        let svcOtherPlugin = ScopedKeychainStore.profileService(profileID: profileA, pluginID: "controller.lingbo")
        let svcGlobal = ScopedKeychainStore.globalService(scope: "amap")
        XCTAssertNotEqual(svcA, svcB)
        XCTAssertNotEqual(svcA, svcOtherPlugin)
        XCTAssertNotEqual(svcA, svcGlobal)
    }

    // MARK: - E2E_T2_A3_05 (F13)

    func test_E2E_T2_A3_05_AppLoggerCaseInsensitiveAndHexRedactionEdges() {
        let logger = AppLogger(maxCount: 5)

        // Short (< 6 chars after trim) secret must NOT be registered
        logger.registerSecret("  12345  ")
        XCTAssertEqual(logger.redact("keep 12345 intact"), "keep 12345 intact")

        // Secret >= 6 chars is redacted case-insensitively
        logger.registerSecret("  SecretToken99  ")
        let mixedCase = "lower secrettoken99 upper SECRETTOKEN99 mixed SeCrEtToKeN99"
        let redactedSecret = logger.redact(mixedCase)
        XCTAssertFalse(redactedSecret.lowercased().contains("secrettoken99"))
        XCTAssertEqual(
            redactedSecret,
            "lower [REDACTED_KEY] upper [REDACTED_KEY] mixed [REDACTED_KEY]"
        )

        // URL query key redaction (?key= and &key=, case-insensitive)
        let urlSample = "GET https://restapi.amap.com/v3/weather?city=110000&KEY=amapWebKey12345&extensions=all"
        let redactedURL = logger.redact(urlSample)
        XCTAssertFalse(redactedURL.contains("amapWebKey12345"))
        XCTAssertTrue(redactedURL.contains("&KEY=[REDACTED]&extensions=all"))

        let firstParamURL = "https://restapi.amap.com/v3/tips?key=secret987654&keywords=park"
        XCTAssertEqual(
            logger.redact(firstParamURL),
            "https://restapi.amap.com/v3/tips?key=[REDACTED]&keywords=park"
        )

        // Key-value regex (SN, pwd, authParam, key1, token) case-insensitive & idempotent
        let kvLine = "sn=N2GTC2401A pwd=MyPass123 AUTHPARAM=abcd1234 key1=Ninebot_Bike TOKEN=tok_abc_999"
        let redactedKV = logger.redact(kvLine)
        XCTAssertEqual(
            redactedKV,
            "sn=[REDACTED] pwd=[REDACTED] AUTHPARAM=[REDACTED] key1=[REDACTED] TOKEN=[REDACTED]"
        )
        XCTAssertEqual(logger.redact(redactedKV), redactedKV)

        // 32-hex and 64-hex redaction vs non-matching lengths (31-hex, 33-hex) and UUID with hyphens
        let hex32 = "0123456789abcdefABCDEF0123456789"
        let hex64 = hex32 + hex32
        let hex31 = String(hex32.dropLast())
        let hex33 = hex32 + "a"
        let uuidStr = "11111111-2222-3333-4444-555555555555"

        let hexLine = "h32=\(hex32) h64=\(hex64) h31=\(hex31) h33=\(hex33) uuid=\(uuidStr)"
        let redactedHex = logger.redact(hexLine)
        XCTAssertTrue(redactedHex.contains("h32=[REDACTED_HEX]"))
        XCTAssertTrue(redactedHex.contains("h64=[REDACTED_HEX]"))
        XCTAssertFalse(redactedHex.contains("h32=\(hex32)"))
        XCTAssertFalse(redactedHex.contains("h64=\(hex64)"))
        XCTAssertTrue(redactedHex.contains("h31=\(hex31)"))
        XCTAssertTrue(redactedHex.contains("h33=\(hex33)"))
        XCTAssertTrue(redactedHex.contains("uuid=\(uuidStr)"))

        // Ring buffer maxCount = 5 eviction
        for i in 1...8 {
            logger.log("entry-\(i) token=secret\(i)000", category: "TEST")
        }
        XCTAssertEqual(logger.allEntries.count, 5)
        XCTAssertTrue(logger.allEntries.first?.message.contains("entry-4") == true)
        XCTAssertTrue(logger.allEntries.last?.message.contains("entry-8") == true)
        XCTAssertFalse(logger.exportText().contains("secret8000"))
    }

    // MARK: - E2E_T2_A3_06 (F9, F12)

    func test_E2E_T2_A3_06_RideHistory100RecordCapAndTrackCleanup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideE2E-A3-06-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RideHistoryStore(baseDirectory: dir)
        var createdIDs: [UUID] = []

        for index in 0..<105 {
            let rideID = UUID()
            createdIDs.append(rideID)
            let start = Date(timeIntervalSince1970: 1_760_000_000 + Double(index * 1000))
            let record = RideSessionRecord(
                id: rideID,
                vehicleNameSnapshot: "Scooter #\(index)",
                startedAt: start,
                endedAt: start.addingTimeInterval(300),
                distanceKm: 2.0 + Double(index) * 0.01,
                durationSec: 300,
                maxSpeedKmh: 38.0,
                avgSpeedKmh: 24.0,
                peakPowerWatts: 1100.0,
                peakRegenWatts: 0.0,
                circumferenceMeters: 1.36,
                primarySourceRaw: "controller.lingbo",
                primaryDomain: .controller,
                sampleCount: 1,
                hasGPSRoute: true
            )
            let detail = RideDetailLog(
                rideId: rideID,
                samples: [
                    RideSamplePoint(
                        elapsedSec: 1.0,
                        speedKmh: 24.0,
                        powerWatts: 600.0,
                        voltageV: 52.0,
                        batteryPercent: 80.0,
                        whPerKm: 25.0,
                        cumulativeEnergyWh: 1.0,
                        latitude: 31.23,
                        longitude: 121.47
                    )
                ]
            )
            store.append(record, detail: detail)
        }

        XCTAssertEqual(store.records.count, RideHistoryStore.maxStoredRecords)
        XCTAssertEqual(store.records.count, 100)

        // Oldest 5 records (indices 0..<5) must have been evicted AND their track JSON files deleted
        let tracksDir = dir.appendingPathComponent("ride_tracks", isDirectory: true)
        for evictedID in createdIDs.prefix(5) {
            XCTAssertFalse(store.records.contains(where: { $0.id == evictedID }))
            XCTAssertNil(store.loadDetail(for: evictedID))
            let trackFile = tracksDir.appendingPathComponent("\(evictedID.uuidString).json")
            XCTAssertFalse(FileManager.default.fileExists(atPath: trackFile.path))
        }

        // Newest 100 records remain sorted descending with intact track logs
        XCTAssertEqual(store.records.first?.id, createdIDs.last)
        XCTAssertEqual(store.records.last?.id, createdIDs[5])
        for retainedID in createdIDs.dropFirst(5) {
            XCTAssertNotNil(store.loadDetail(for: retainedID))
        }

        // Verify F12 AppPreferencesStore port clamping, recentDestinations cap, and theme alias normalization
        let suiteName = "com.eridekit.e2e.a3.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AppPreferencesStore(defaults: defaults)
        prefs.httpPreviewPort = 0
        XCTAssertEqual(prefs.httpPreviewPort, 1024)
        prefs.httpPreviewPort = 80
        XCTAssertEqual(prefs.httpPreviewPort, 1024)
        prefs.httpPreviewPort = 65_535
        XCTAssertEqual(prefs.httpPreviewPort, 65_535)

        prefs.selectedThemeID = "  BMW "
        XCTAssertEqual(prefs.selectedThemeID, "motoPro")
        prefs.selectedThemeID = "   "
        XCTAssertEqual(prefs.selectedThemeID, AppPreferencesStore.defaultThemeID)

        for i in 0..<15 {
            prefs.addRecentDestination(
                NavigationPOI(
                    id: "poi-\(i)",
                    name: "Destination \(i)",
                    address: "Road \(i)",
                    location: NavigationGeoPoint(latitude: 31.23, longitude: 121.47)
                )
            )
        }
        XCTAssertEqual(prefs.recentDestinations.count, AppPreferencesStore.maxRecentDestinations)
        XCTAssertEqual(prefs.recentDestinations.first?.id, "poi-14")
    }
}
