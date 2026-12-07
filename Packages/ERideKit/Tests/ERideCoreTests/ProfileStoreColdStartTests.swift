import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

final class ProfileStoreColdStartTests: XCTestCase {
    private struct SamplePluginConfig: Codable, Equatable {
        var pollMs: Int
        var customTag: String
    }

    func testColdStartEmptyProfilesAndDemoSimulatorWithPowerFX() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideColdStart-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ProfileStore(baseDirectory: dir)
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(store.activeProfileID)
        XCTAssertNil(store.activeProfile)

        // Cold-start DemoRideSimulator + PowerFXState work safely when activeProfile == nil
        let simulator = DemoRideSimulator(startUptime: 100.0)
        var fx = PowerFXState()
        for step in 0..<25 {
            let t = 100.0 + Double(step) * 0.4
            let snap = simulator.nextSnapshot(nowUptime: t, profile: store.activeProfile)
            XCTAssertTrue(snap.isSimulated)
            XCTAssertNotNil(snap.speedKmh)
            XCTAssertNotNil(snap.powerWatts)
            fx.step(snapshot: snap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: t)
        }
        XCTAssertGreaterThan(fx.displayedSpeed, 10.0)

        let ramp = PowerFXState.powerRampRGBA(fraction: 0.9)
        XCTAssertGreaterThan(ramp.r, 0.9)

        // Redline & max classification check
        var hotFX = PowerFXState()
        let hotSnap = UnifiedRideSnapshot(uptime: 10, speedKmh: 72, powerWatts: 2900)
        for step in 1...40 {
            hotFX.step(snapshot: hotSnap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: Double(step) * 0.05)
        }
        XCTAssertTrue(hotFX.redlineActive)
        XCTAssertEqual(hotFX.powerLevel, .max)
        XCTAssertGreaterThan(hotFX.redlineGlow, 0.5)
    }

    func testProfileStoreCRUDTypedPluginConfigAndCorruptBackup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideProfileCRUD-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ProfileStore(baseDirectory: dir)
        let p1 = VehicleProfile.template(name: "车一", controllerPluginID: "plugin.ctrl.a")
        let p2 = VehicleProfile.phoneOnlyPreset(name: "纯手机")

        store.add(p1)
        store.add(p2, activate: false)
        XCTAssertEqual(store.profiles.count, 2)
        XCTAssertEqual(store.activeProfileID, p1.id)

        try store.setPluginConfig(SamplePluginConfig(pollMs: 120, customTag: "ok"), forProfileID: p1.id, pluginID: "plugin.ctrl.a")
        let reloaded = ProfileStore(baseDirectory: dir)
        let loadedCfg = reloaded.pluginConfig(SamplePluginConfig.self, forProfileID: p1.id, pluginID: "plugin.ctrl.a")
        XCTAssertEqual(loadedCfg, SamplePluginConfig(pollMs: 120, customTag: "ok"))

        reloaded.setActiveProfile(id: p2.id)
        XCTAssertEqual(reloaded.activeProfile?.name, "纯手机")

        reloaded.delete(id: p2.id)
        XCTAssertEqual(reloaded.activeProfileID, p1.id)

        // Corrupt JSON triggers .corrupt.<ts> quarantine and resets to empty
        let profilesURL = dir.appendingPathComponent("eridekit_profiles.json")
        try Data("not_json".utf8).write(to: profilesURL)
        let corruptStore = ProfileStore(baseDirectory: dir)
        XCTAssertTrue(corruptStore.profiles.isEmpty)
        XCTAssertNil(corruptStore.activeProfileID)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files.filter { $0.hasPrefix("eridekit_profiles.json.corrupt.") }.count, 1)
    }

    func testScopedSecretsAndAppPreferencesStore() throws {
        let secretStore = InMemorySecretStore()
        let p1 = UUID()
        let p2 = UUID()

        XCTAssertEqual(secretStore.loadProfileSecret(profileID: p1, pluginID: "veh", key: "cred"), .notConfigured)
        try secretStore.saveProfileSecret(Data("secret_1".utf8), profileID: p1, pluginID: "veh", key: "cred")
        try secretStore.saveGlobalString("amap_key_123", scope: "nav", key: "amap")

        XCTAssertEqual(secretStore.loadProfileSecret(profileID: p1, pluginID: "veh", key: "cred"), .loaded(Data("secret_1".utf8)))
        XCTAssertEqual(secretStore.loadProfileSecret(profileID: p2, pluginID: "veh", key: "cred"), .notConfigured)
        XCTAssertEqual(secretStore.loadGlobalString(scope: "nav", key: "amap"), .loaded("amap_key_123"))

        secretStore.injectCorruptedProfileSecret(profileID: p1, pluginID: "veh", key: "cred", reason: "bad_item")
        XCTAssertEqual(
            secretStore.loadProfileSecret(profileID: p1, pluginID: "veh", key: "cred"),
            .corrupted(reason: "bad_item")
        )
        XCTAssertEqual(
            ScopedKeychainStore.profileService(profileID: p1, pluginID: "veh"),
            "com.eridekit.dashboard.profile.\(p1.uuidString).veh"
        )
        XCTAssertEqual(
            ScopedKeychainStore.globalService(scope: "nav"),
            "com.eridekit.dashboard.global.nav"
        )

        let suiteName = "com.eridekit.test.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AppPreferencesStore(defaults: defaults)
        XCTAssertFalse(prefs.httpPreviewEnabled)
        XCTAssertEqual(prefs.httpPreviewPort, 8080)
        XCTAssertTrue(prefs.weatherAlertEnabled)
        XCTAssertTrue(prefs.archiveNotificationEnabled)

        prefs.httpPreviewPort = 80
        XCTAssertEqual(prefs.httpPreviewPort, 1024)
        XCTAssertEqual(AppPreferencesStore.normalizeThemeID("  bmw "), "motoPro")
        XCTAssertEqual(AppPreferencesStore.normalizeThemeID(""), "cockpit")

        for i in 1...15 {
            prefs.addRecentDestination(NavigationPOI(
                id: "poi-\(i)",
                name: "地点\(i)",
                address: "地址\(i)",
                location: NavigationGeoPoint(latitude: 31.2, longitude: 121.4)
            ))
        }
        XCTAssertEqual(prefs.recentDestinations.count, 12)
        XCTAssertEqual(prefs.recentDestinations.first?.id, "poi-15")
    }
}
