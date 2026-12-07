import Foundation
import XCTest
import ERideDomain
import ERideCore
import E2ETestSupport

final class AreaA3StorageLoggerTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("eride-e2e-a3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - E2E_T1_A3_01 (F9)

    func test_E2E_T1_A3_01_RideHistoryStoreGlobalAndPerProfileFilter() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNil(store.lastLoadWarning)

        let changedCount = LockedBox<Int>(0)
        store.onChange = { records in
            changedCount.set(records.count)
        }

        let profileA = UUID()
        let profileB = UUID()
        let rideA1ID = UUID()
        let rideB1ID = UUID()
        let legacyID = UUID()

        let startA1 = Date(timeIntervalSince1970: 1_760_000_000)
        let recA1 = RideSessionRecord(
            id: rideA1ID,
            vehicleProfileID: profileA,
            vehicleNameSnapshot: "Commuter 72V",
            startedAt: startA1,
            endedAt: startA1.addingTimeInterval(600),
            distanceKm: 6.0,
            durationSec: 600,
            maxSpeedKmh: 45.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 2200.0,
            peakRegenWatts: 300.0,
            primarySourceRaw: "controller.lingbo",
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 180.0,
            avgWhPerKm: 30.0,
            startBatteryPercent: 90.0,
            endBatteryPercent: 78.0,
            minVoltageV: 71.2,
            maxVoltageV: 81.4,
            sampleCount: 3,
            hasGPSRoute: true
        )
        let detailA1 = RideDetailLog(
            rideId: rideA1ID,
            samples: [
                RideSamplePoint(elapsedSec: 0, speedKmh: 12.0, powerWatts: 500, voltageV: 79.0, batteryPercent: 90, whPerKm: 30.0, cumulativeEnergyWh: 0.5, latitude: 31.2304, longitude: 121.4737, altitudeM: 12.0),
                RideSamplePoint(elapsedSec: 5, speedKmh: 38.0, powerWatts: 1800, voltageV: 76.5, batteryPercent: 86, whPerKm: 31.0, cumulativeEnergyWh: 4.0, latitude: 31.2310, longitude: 121.4745, altitudeM: 13.5),
                RideSamplePoint(elapsedSec: 10, speedKmh: 20.0, powerWatts: -250, voltageV: 78.2, batteryPercent: 85, whPerKm: 30.0, cumulativeEnergyWh: 4.5, latitude: 31.2318, longitude: 121.4752, altitudeM: 14.0),
            ]
        )

        let recB1 = RideSessionRecord(
            id: rideB1ID,
            vehicleProfileID: profileB,
            vehicleNameSnapshot: "Scooter 60V",
            startedAt: startA1.addingTimeInterval(3600),
            endedAt: startA1.addingTimeInterval(4200),
            distanceKm: 4.5,
            durationSec: 600,
            maxSpeedKmh: 38.0,
            avgSpeedKmh: 27.0,
            peakPowerWatts: 1400.0,
            peakRegenWatts: 120.0,
            primarySourceRaw: "vehicle.ninebot",
            primaryDomain: .vehicleHead,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 108.0,
            avgWhPerKm: 24.0
        )

        let recLegacy = RideSessionRecord(
            id: legacyID,
            vehicleProfileID: nil,
            vehicleNameSnapshot: "历史车辆",
            startedAt: startA1.addingTimeInterval(-3600),
            endedAt: startA1.addingTimeInterval(-3000),
            distanceKm: 2.5,
            durationSec: 600,
            maxSpeedKmh: 28.0,
            avgSpeedKmh: 15.0,
            peakPowerWatts: 900.0,
            peakRegenWatts: 0.0,
            primarySourceRaw: "gps_imu",
            primaryDomain: .phoneSensor,
            hasAuthoritativePowerSource: false
        )

        store.append(recA1, detail: detailA1)
        store.append(recB1, detail: nil)
        store.append(recLegacy, detail: nil)

        XCTAssertEqual(changedCount.get(), 3)
        XCTAssertEqual(store.records.count, 3)
        XCTAssertEqual(store.records(forProfileID: nil).count, 3)
        XCTAssertEqual(store.records(forProfileID: profileA).map(\.id), [rideA1ID])
        XCTAssertEqual(store.records(forProfileID: profileB).map(\.id), [rideB1ID])

        // Re-open from disk to confirm persistence & detail file loading
        let reloaded = RideHistoryStore(baseDirectory: dir)
        XCTAssertEqual(reloaded.records.count, 3)
        XCTAssertEqual(reloaded.records(forProfileID: profileA).count, 1)
        let loadedDetail = try XCTUnwrap(reloaded.loadDetail(for: rideA1ID))
        XCTAssertEqual(loadedDetail.samples.count, 3)
        XCTAssertEqual(loadedDetail.gpsSamples.count, 3)

        // Summary CSV export + detail CSV + GPX export
        let summaryCSV = reloaded.exportCSV(records: reloaded.records(forProfileID: profileA))
        XCTAssertTrue(summaryCSV.contains("Commuter 72V"))
        XCTAssertFalse(summaryCSV.contains("Scooter 60V"))
        XCTAssertTrue(summaryCSV.contains("6.00"))

        let detailCSV = loadedDetail.exportDetailCSV(startedAt: startA1)
        XCTAssertTrue(detailCSV.hasPrefix("timestamp,elapsed_sec,speed_kmh,power_w"))
        XCTAssertTrue(detailCSV.contains("38.00,1800.0"))

        let gpx = loadedDetail.exportGPX(startedAt: startA1, name: "Commuter & Test <1>")
        XCTAssertTrue(gpx.contains("<gpx version=\"1.1\" creator=\"ERideDash\""))
        XCTAssertTrue(gpx.contains("<name>Commuter &amp; Test &lt;1&gt;</name>"))
        XCTAssertTrue(gpx.contains("lat=\"31.230400\" lon=\"121.473700\""))
        XCTAssertTrue(gpx.contains("<ele>12.0</ele>"))

        // Delete one record and confirm detail file cleanup
        reloaded.delete(id: rideA1ID)
        XCTAssertNil(reloaded.loadDetail(for: rideA1ID))
        XCTAssertEqual(reloaded.records.count, 2)
    }

    // MARK: - E2E_T1_A3_02 (F9)

    func test_E2E_T1_A3_02_RideHistoryPerProfileWhPerKmLearning() {
        let profileA = UUID()
        let profileB = UUID()
        let now = Date(timeIntervalSince1970: 1_760_100_000)

        // Profile A: 2 high-efficiency rides (22 Wh/km, 24 Wh/km)
        // Profile B: 2 heavy-load rides (42 Wh/km, 46 Wh/km)
        // Phone-only ride on Profile A (non-authoritative) must be ignored by learning
        let records: [RideSessionRecord] = [
            RideSessionRecord(
                vehicleProfileID: profileA,
                vehicleNameSnapshot: "Light Commuter",
                startedAt: now.addingTimeInterval(-3600),
                endedAt: now.addingTimeInterval(-3000),
                distanceKm: 5.0,
                durationSec: 600,
                maxSpeedKmh: 38,
                avgSpeedKmh: 30,
                peakPowerWatts: 1200,
                peakRegenWatts: 100,
                primarySourceRaw: "controller.lingbo",
                primaryDomain: .controller,
                hasAuthoritativePowerSource: true,
                netEnergyWh: 110.0,
                avgWhPerKm: 22.0
            ),
            RideSessionRecord(
                vehicleProfileID: profileA,
                vehicleNameSnapshot: "Light Commuter",
                startedAt: now.addingTimeInterval(-7200),
                endedAt: now.addingTimeInterval(-6600),
                distanceKm: 5.0,
                durationSec: 600,
                maxSpeedKmh: 38,
                avgSpeedKmh: 30,
                peakPowerWatts: 1200,
                peakRegenWatts: 100,
                primarySourceRaw: "controller.lingbo",
                primaryDomain: .controller,
                hasAuthoritativePowerSource: true,
                netEnergyWh: 120.0,
                avgWhPerKm: 24.0
            ),
            RideSessionRecord(
                vehicleProfileID: profileA,
                vehicleNameSnapshot: "Light Commuter",
                startedAt: now.addingTimeInterval(-1800),
                endedAt: now.addingTimeInterval(-1200),
                distanceKm: 8.0,
                durationSec: 600,
                maxSpeedKmh: 35,
                avgSpeedKmh: 28,
                peakPowerWatts: 0,
                peakRegenWatts: 0,
                primarySourceRaw: "gps_imu",
                primaryDomain: .phoneSensor,
                hasAuthoritativePowerSource: false,
                netEnergyWh: 800.0,
                avgWhPerKm: 100.0
            ),
            RideSessionRecord(
                vehicleProfileID: profileB,
                vehicleNameSnapshot: "Heavy Cargo",
                startedAt: now.addingTimeInterval(-2000),
                endedAt: now.addingTimeInterval(-1400),
                distanceKm: 6.0,
                durationSec: 600,
                maxSpeedKmh: 52,
                avgSpeedKmh: 36,
                peakPowerWatts: 3600,
                peakRegenWatts: 400,
                primarySourceRaw: "controller.lingbo",
                primaryDomain: .controller,
                hasAuthoritativePowerSource: true,
                netEnergyWh: 252.0,
                avgWhPerKm: 42.0
            ),
            RideSessionRecord(
                vehicleProfileID: profileB,
                vehicleNameSnapshot: "Heavy Cargo",
                startedAt: now.addingTimeInterval(-9000),
                endedAt: now.addingTimeInterval(-8400),
                distanceKm: 4.0,
                durationSec: 600,
                maxSpeedKmh: 50,
                avgSpeedKmh: 34,
                peakPowerWatts: 3500,
                peakRegenWatts: 300,
                primarySourceRaw: "controller.lingbo",
                primaryDomain: .controller,
                hasAuthoritativePowerSource: true,
                netEnergyWh: 184.0,
                avgWhPerKm: 46.0
            ),
        ]

        let learnedA = RideHistoryStore.computeLearnedWhPerKm(
            from: records,
            forProfileID: profileA,
            fallbackPrior: 28.0
        )
        let learnedB = RideHistoryStore.computeLearnedWhPerKm(
            from: records,
            forProfileID: profileB,
            fallbackPrior: 28.0
        )

        XCTAssertNotNil(learnedA)
        XCTAssertNotNil(learnedB)
        XCTAssertEqual(learnedA?.sampleCount, 2)
        XCTAssertEqual(learnedA?.totalDistanceKm ?? 0, 10.0, accuracy: 0.001)
        XCTAssertEqual(learnedB?.sampleCount, 2)
        XCTAssertEqual(learnedB?.totalDistanceKm ?? 0, 10.0, accuracy: 0.001)

        // Learned A stays in low 20s (unaffected by Profile B's 44 Wh/km or phone-only 100 Wh/km),
        // while Learned B stays in 40s.
        XCTAssertLessThan(learnedA?.whPerKm ?? 999, 27.0)
        XCTAssertGreaterThan(learnedB?.whPerKm ?? 0, 35.0)
        XCTAssertNil(RideHistoryStore.computeLearnedWhPerKm(from: records, forProfileID: UUID()))
    }

    // MARK: - E2E_T1_A3_03 (F10)

    func test_E2E_T1_A3_03_ScopedKeychainStoreIsolation() throws {
        let profileA = UUID()
        let profileB = UUID()

        // 1. Service namespace scoping format
        let svcA1 = ScopedKeychainStore.profileService(profileID: profileA, pluginID: "vehicle.ninebot")
        let svcA2 = ScopedKeychainStore.profileService(profileID: profileA, pluginID: "controller.lingbo")
        let svcB1 = ScopedKeychainStore.profileService(profileID: profileB, pluginID: "vehicle.ninebot")
        let svcGlobal = ScopedKeychainStore.globalService(scope: "amap")

        XCTAssertNotEqual(svcA1, svcA2)
        XCTAssertNotEqual(svcA1, svcB1)
        XCTAssertTrue(svcA1.contains(profileA.uuidString))
        XCTAssertTrue(svcA1.contains("vehicle.ninebot"))
        XCTAssertEqual(svcGlobal, "com.eridekit.dashboard.global.amap")

        // 2. Verify full isolation on both ERideCore.InMemorySecretStore and E2EFaultSecretStore
        let stores: [any SecretStoreProtocol] = [
            ERideCore.InMemorySecretStore(),
            E2EFaultSecretStore(),
        ]
        for store in stores {
            try store.saveProfileSecret(Data("secret-A".utf8), profileID: profileA, pluginID: "vehicle.ninebot", key: "pwd")
            try store.saveProfileSecret(Data("secret-B".utf8), profileID: profileB, pluginID: "vehicle.ninebot", key: "pwd")
            try store.saveGlobalString("amap-key-123456", scope: "amap", key: "web_service_key")

            XCTAssertEqual(
                store.loadProfileSecret(profileID: profileA, pluginID: "vehicle.ninebot", key: "pwd"),
                .loaded(Data("secret-A".utf8))
            )
            XCTAssertEqual(
                store.loadProfileSecret(profileID: profileB, pluginID: "vehicle.ninebot", key: "pwd"),
                .loaded(Data("secret-B".utf8))
            )
            XCTAssertEqual(
                store.loadProfileSecret(profileID: profileA, pluginID: "controller.lingbo", key: "pwd"),
                .notConfigured
            )
            XCTAssertEqual(
                store.loadGlobalString(scope: "amap", key: "web_service_key"),
                .loaded("amap-key-123456")
            )

            // Deleting profileA secret must not disturb profileB or global scope
            try store.deleteProfileSecret(profileID: profileA, pluginID: "vehicle.ninebot", key: "pwd")
            XCTAssertEqual(store.loadProfileSecret(profileID: profileA, pluginID: "vehicle.ninebot", key: "pwd"), .notConfigured)
            XCTAssertEqual(
                store.loadProfileSecret(profileID: profileB, pluginID: "vehicle.ninebot", key: "pwd"),
                .loaded(Data("secret-B".utf8))
            )
            XCTAssertEqual(
                store.loadGlobalString(scope: "amap", key: "web_service_key"),
                .loaded("amap-key-123456")
            )
        }

        // 3. Safely probe real ScopedKeychainStore (tolerates unsigned macOS -34018 entitlement absence)
        let keychain = ScopedKeychainStore()
        let probeKey = "e2e_probe_\(UUID().uuidString)"
        do {
            try keychain.saveProfileSecret(Data("probe".utf8), profileID: profileA, pluginID: "vehicle.ninebot", key: probeKey)
            defer {
                try? keychain.deleteProfileSecret(profileID: profileA, pluginID: "vehicle.ninebot", key: probeKey)
            }
            XCTAssertEqual(
                keychain.loadProfileSecret(profileID: profileA, pluginID: "vehicle.ninebot", key: probeKey),
                .loaded(Data("probe".utf8))
            )
            XCTAssertEqual(
                keychain.loadProfileSecret(profileID: profileB, pluginID: "vehicle.ninebot", key: probeKey),
                .notConfigured
            )
        } catch let error as ScopedKeychainError {
            switch error {
            case .osStatus(let code):
                // -34018 (errSecMissingEntitlement) or -25308 (interaction not allowed) on unsigned macOS CLI test runner
                XCTAssertTrue([-34018, -25308, -25293].contains(code), "Unexpected Keychain OSStatus: \(code)")
            case .invalidPayload:
                XCTFail("Unexpected invalidPayload error during Keychain save probe")
            }
        }
    }

    // MARK: - E2E_T1_A3_04 (F9, F11)

    func test_E2E_T1_A3_04_ProfileStoreCRUDAndDeleteRetainsHistory() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let profileStore = ProfileStore(baseDirectory: dir)
        let historyStore = RideHistoryStore(baseDirectory: dir)

        XCTAssertTrue(profileStore.profiles.isEmpty)
        XCTAssertNil(profileStore.activeProfileID)

        let vehicleA = VehicleProfile.template(
            name: "Alpha 72V",
            vehiclePluginID: "vehicle.ninebot",
            displayPluginID: "display.ninebot",
            controllerPluginID: "controller.lingbo",
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40)
        )
        let vehicleB = VehicleProfile.phoneOnlyPreset(name: "Beta Phone")

        profileStore.add(vehicleA, activate: true)
        profileStore.add(vehicleB, activate: false)

        XCTAssertEqual(profileStore.profiles.count, 2)
        XCTAssertEqual(profileStore.activeProfileID, vehicleA.id)
        XCTAssertEqual(profileStore.activeProfile?.name, "Alpha 72V")

        // Plugin config round-trip on ProfileStore
        struct MockCfg: Codable, Equatable { let pollMs: Int }
        try profileStore.setPluginConfig(MockCfg(pollMs: 150), forProfileID: vehicleA.id, pluginID: "controller.lingbo")
        XCTAssertEqual(
            profileStore.pluginConfig(MockCfg.self, forProfileID: vehicleA.id, pluginID: "controller.lingbo"),
            MockCfg(pollMs: 150)
        )

        // Update & activate switching
        var updatedA = try XCTUnwrap(profileStore.profile(for: vehicleA.id))
        updatedA.name = "Alpha 72V Pro"
        profileStore.update(updatedA)
        XCTAssertEqual(profileStore.profile(for: vehicleA.id)?.name, "Alpha 72V Pro")

        profileStore.setActiveProfile(id: vehicleB.id)
        XCTAssertEqual(profileStore.activeProfileID, vehicleB.id)

        // Record ride for Vehicle A, then delete Vehicle A
        let rideA = RideSessionRecord(
            vehicleProfileID: vehicleA.id,
            vehicleNameSnapshot: "Alpha 72V Pro",
            startedAt: Date(timeIntervalSince1970: 1_760_200_000),
            endedAt: Date(timeIntervalSince1970: 1_760_200_900),
            distanceKm: 7.5,
            durationSec: 900,
            maxSpeedKmh: 46,
            avgSpeedKmh: 30,
            peakPowerWatts: 2100,
            peakRegenWatts: 250,
            primarySourceRaw: "controller.lingbo",
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true
        )
        historyStore.append(rideA)

        profileStore.delete(id: vehicleA.id)
        XCTAssertNil(profileStore.profile(for: vehicleA.id))
        XCTAssertEqual(profileStore.profiles.count, 1)

        // History must survive profile deletion with snapshot preserved
        let reloadedHistory = RideHistoryStore(baseDirectory: dir)
        let retained = reloadedHistory.records(forProfileID: vehicleA.id)
        XCTAssertEqual(retained.count, 1)
        XCTAssertEqual(retained.first?.vehicleNameSnapshot, "Alpha 72V Pro")

        // Reload ProfileStore from disk
        let reloadedProfiles = ProfileStore(baseDirectory: dir)
        XCTAssertEqual(reloadedProfiles.profiles.map(\.id), [vehicleB.id])
        XCTAssertEqual(reloadedProfiles.activeProfileID, vehicleB.id)
    }

    // MARK: - E2E_T1_A3_05 (F12)

    func test_E2E_T1_A3_05_AppPreferencesStoreGlobalSettings() throws {
        let suiteName = "com.eridekit.e2e.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppPreferencesStore(defaults: defaults)
        let changeObserved = LockedBox<AppPreferencesStore.Snapshot?>(nil)
        store.onChange = { snap in
            changeObserved.set(snap)
        }

        // Defaults
        XCTAssertEqual(store.selectedThemeID, AppPreferencesStore.defaultThemeID)
        XCTAssertEqual(store.httpPreviewPort, 8080)
        XCTAssertTrue(store.keepAliveEnabled)
        XCTAssertTrue(store.gpsFallbackEnabled)
        XCTAssertTrue(store.archiveNotificationEnabled)

        // Mutations + port clamping + alias normalization
        store.appearanceMode = .dark
        store.selectedThemeID = "bmw" // normalizes via aliasMap to motoPro
        store.demoModeEnabled = true
        store.keepoutDebugOverlay = true
        store.keepAliveEnabled = false
        store.gpsFallbackEnabled = false
        store.archiveNotificationEnabled = false
        store.httpPreviewEnabled = true
        store.httpPreviewPort = 80 // clamped to >= 1024
        store.navSimpleMode = true
        store.navTravelMode = .bike
        store.weatherAlertEnabled = false

        XCTAssertEqual(store.selectedThemeID, "motoPro")
        XCTAssertEqual(store.httpPreviewPort, 1024)
        XCTAssertEqual(changeObserved.get()?.navTravelMode, .bike)

        // Recent destinations capped at maxRecentDestinations and deduplicated
        for idx in 0..<15 {
            store.addRecentDestination(
                NavigationPOI(
                    id: "poi-\(idx)",
                    name: "Dest \(idx)",
                    address: "Addr \(idx)",
                    location: NavigationGeoPoint(latitude: 31.2 + Double(idx) * 0.001, longitude: 121.4)
                )
            )
        }
        XCTAssertEqual(store.recentDestinations.count, AppPreferencesStore.maxRecentDestinations)
        XCTAssertEqual(store.recentDestinations.first?.id, "poi-14")

        // Reload in new AppPreferencesStore instance backed by same suite
        let reloaded = AppPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.snapshot, store.snapshot)
        XCTAssertEqual(reloaded.appearanceMode, .dark)
        XCTAssertEqual(reloaded.httpPreviewPort, 1024)
        XCTAssertEqual(reloaded.navTravelMode, .bike)
        XCTAssertFalse(reloaded.weatherAlertEnabled)
    }

    // MARK: - E2E_T1_A3_06 (F13)

    func test_E2E_T1_A3_06_AppLoggerRedactionAndRingBuffer() {
        let logger = AppLogger(maxCount: 5)
        let registeredSecret = "MyTopSecretApiKey9876"
        logger.registerSecret(registeredSecret)

        let rawMsg = "Request https://restapi.amap.com/v5/direction?key=abcdef1234567890&token=tok_xyz_999 pwd=00112233445566778899aabbccddeeff SN=N9Test001 authParam=11223344556677889900aabbccddeeff extra=\(registeredSecret.lowercased())"
        logger.log(rawMsg, category: "NET")

        let exported = logger.exportText()
        XCTAssertFalse(exported.contains("abcdef1234567890"))
        XCTAssertFalse(exported.contains("tok_xyz_999"))
        XCTAssertFalse(exported.contains("00112233445566778899aabbccddeeff"))
        XCTAssertFalse(exported.contains("N9Test001"))
        XCTAssertFalse(exported.contains(registeredSecret.lowercased()))
        XCTAssertTrue(exported.contains("[REDACTED]"))
        XCTAssertTrue(exported.contains("[REDACTED_KEY]"))

        // Verify ring buffer evicts oldest entries beyond maxCount
        for idx in 1...6 {
            logger.log("Message #\(idx)", category: "RING")
        }
        XCTAssertEqual(logger.allEntries.count, 5)
        XCTAssertEqual(logger.allEntries.first?.message, "Message #2")
        XCTAssertEqual(logger.allEntries.last?.message, "Message #6")

        logger.clear()
        XCTAssertTrue(logger.allEntries.isEmpty)
        XCTAssertEqual(logger.exportText(), "")
    }
}
