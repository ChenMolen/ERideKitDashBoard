import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

final class RideHistoryAndMultiVehicleTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideCore-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testTripRecorderPerSecondDetailGPSFilterGraceFreezeAndThinning() throws {
        let recorder = TripRecorder()
        let profile = VehicleProfile.template(name: "城市主力车")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
        let vehOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "veh.a", displayLabel: "车机")
        let gpsOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "core.gps", displayLabel: "GPS")
        let ownership = FieldOwnershipMap(owners: [
            .speed: ctrlOrigin,
            .power: ctrlOrigin,
            .batteryPercent: vehOrigin,
            .batteryVoltage: ctrlOrigin
        ])

        var now: TimeInterval = 100.0
        for step in 0..<40 {
            now += 1.0
            let isRegen = step >= 30 && step < 36
            let speed = isRegen ? 16.0 : 32.0
            let power = isRegen ? -638.0 : 1080.0
            let voltage = isRegen ? 53.2 : (step < 15 ? 49.4 : 50.8)
            let badGPS = (step == 10)

            let snap = UnifiedRideSnapshot(
                uptime: now,
                ownership: ownership,
                speedKmh: speed,
                powerWatts: power,
                busVoltageVolts: voltage,
                batteryPercent: max(50.0, 92.0 - Double(step) * 0.25),
                batteryVoltageVolts: voltage,
                altitudeMeters: 12.5,
                gpsAccuracyMeters: badGPS ? 120.0 : 6.0,
                hasGPSFix: true,
                latitudeWGS84: 31.2304 + Double(step) * 0.00012,
                longitudeWGS84: 121.4737 + Double(step) * 0.00015
            )
            _ = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: now
            )
        }

        // During powerOffGrace, allowGPSRecording = false freezes GPS coordinates and phoneSensor speed
        let graceSnap = UnifiedRideSnapshot(
            uptime: now + 1.0,
            ownership: FieldOwnershipMap(owners: [.speed: gpsOrigin]),
            speedKmh: 5.0,
            gpsAccuracyMeters: 5.0,
            hasGPSFix: true,
            latitudeWGS84: 31.9999,
            longitudeWGS84: 121.9999
        )
        _ = recorder.recordStep(
            snapshot: graceSnap,
            profile: profile,
            phase: .powerOffGrace(remainingSec: 25),
            allowTripIntegration: true,
            allowGPSRecording: false,
            nowUptime: now + 1.0
        )

        let archived = recorder.makeArchiveRecord(circumferenceMeters: 0.8286, profile: profile)
        XCTAssertEqual(archived.record.vehicleProfileID, profile.id)
        XCTAssertEqual(archived.record.vehicleNameSnapshot, "城市主力车")
        XCTAssertEqual(archived.record.primaryDomain, .controller)
        XCTAssertTrue(archived.record.hasAuthoritativePowerSource)
        XCTAssertEqual(archived.record.minVoltageV ?? 0, 49.4, accuracy: 0.05)
        XCTAssertEqual(archived.record.maxVoltageV ?? 0, 53.2, accuracy: 0.05)
        XCTAssertGreaterThan(archived.record.peakRegenWatts, 500)
        // Bad GPS spike (step == 10, 120m) and grace sample must NOT appear in gpsSamples
        XCTAssertFalse(archived.detail.gpsSamples.contains { ($0.latitude ?? 0) > 31.5 })
        XCTAssertEqual(archived.detail.samples.count, 39)
        XCTAssertEqual(archived.detail.gpsSamples.count, 38)

        let csv = archived.detail.exportDetailCSV(startedAt: archived.record.startedAt)
        XCTAssertTrue(csv.hasPrefix("timestamp,elapsed_sec,speed_kmh"))
        let gpx = archived.detail.exportGPX(startedAt: archived.record.startedAt, name: "测试路线")
        XCTAssertTrue(gpx.contains("creator=\"ERideDash\""))
    }

    func testTripRecorderThinningAt14400SampleCap() {
        let recorder = TripRecorder()
        let profile = VehicleProfile.template(name: "长途耐力车")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin])

        var now = 100.0
        for i in 0...14_405 {
            now += 1.0
            let snap = UnifiedRideSnapshot(
                uptime: now,
                ownership: ownership,
                speedKmh: 25.0,
                powerWatts: 500.0,
                busVoltageVolts: 52.0,
                batteryPercent: 80.0
            )
            _ = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: now
            )
            if i == 14_404 {
                XCTAssertLessThanOrEqual(recorder.currentSampleCount, TripRecorder.maxStoredSamplesPerRide)
            }
        }
        let archived = recorder.makeArchiveRecord(circumferenceMeters: 0.8286, profile: profile)
        XCTAssertLessThanOrEqual(archived.detail.samples.count, TripRecorder.maxStoredSamplesPerRide)
        XCTAssertGreaterThan(archived.detail.samples.count, 7_000)
    }

    func testMultiVehicleTimelineDeleteKeepsHistoryAndIsolatedWhPerKmLearning() throws {
        let dir = try makeTempDir("MultiVehicle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profileStore = ProfileStore(baseDirectory: dir)
        let historyStore = RideHistoryStore(baseDirectory: dir)

        let bikeA = VehicleProfile.template(name: "重炮通勤")
        let bikeB = VehicleProfile.template(name: "轻便代步")
        profileStore.add(bikeA)
        profileStore.add(bikeB)

        // Bike A: 50 Wh/km authoritative rides
        let now = Date()
        for i in 0..<3 {
            historyStore.append(RideSessionRecord(
                vehicleProfileID: bikeA.id,
                vehicleNameSnapshot: bikeA.name,
                startedAt: now.addingTimeInterval(Double(-1000 * (i + 1))),
                endedAt: now.addingTimeInterval(Double(-1000 * (i + 1) + 300)),
                distanceKm: 5.0,
                durationSec: 300,
                maxSpeedKmh: 55,
                avgSpeedKmh: 35,
                peakPowerWatts: 2800,
                peakRegenWatts: 400,
                primarySourceRaw: "ctrl.a",
                primaryDomain: .controller,
                hasAuthoritativePowerSource: true,
                netEnergyWh: 250.0
            ))
        }

        // Bike B: 1 ride at 22 Wh/km + 1 phoneSensor (non-authoritative) ride
        historyStore.append(RideSessionRecord(
            vehicleProfileID: bikeB.id,
            vehicleNameSnapshot: bikeB.name,
            startedAt: now.addingTimeInterval(-500),
            endedAt: now.addingTimeInterval(-200),
            distanceKm: 5.0,
            durationSec: 300,
            maxSpeedKmh: 32,
            avgSpeedKmh: 24,
            peakPowerWatts: 900,
            peakRegenWatts: 100,
            primarySourceRaw: "ctrl.b",
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 110.0
        ))
        historyStore.append(RideSessionRecord(
            vehicleProfileID: bikeB.id,
            vehicleNameSnapshot: bikeB.name,
            startedAt: now.addingTimeInterval(-100),
            endedAt: now,
            distanceKm: 4.0,
            durationSec: 300,
            maxSpeedKmh: 25,
            avgSpeedKmh: 20,
            peakPowerWatts: 0,
            peakRegenWatts: 0,
            primarySourceRaw: "gps_imu",
            primaryDomain: .phoneSensor,
            hasAuthoritativePowerSource: false,
            netEnergyWh: 999.0 // ignored because non-authoritative
        ))

        XCTAssertEqual(historyStore.records(forProfileID: nil).count, 5)
        XCTAssertEqual(historyStore.records(forProfileID: bikeA.id).count, 3)
        XCTAssertEqual(historyStore.records(forProfileID: bikeB.id).count, 2)

        let learnedA = try XCTUnwrap(RideHistoryStore.computeLearnedWhPerKm(from: historyStore.records, forProfileID: bikeA.id))
        XCTAssertEqual(learnedA.sampleCount, 3)
        XCTAssertEqual(learnedA.whPerKm, 50.0, accuracy: 0.1)

        let learnedB = try XCTUnwrap(RideHistoryStore.computeLearnedWhPerKm(from: historyStore.records, forProfileID: bikeB.id))
        XCTAssertEqual(learnedB.sampleCount, 1)
        // 1 ride at 22 Wh/km blended 1/3 with 28.0 prior = 26.0 Wh/km
        XCTAssertEqual(learnedB.whPerKm, 26.0, accuracy: 0.1)

        // Delete bikeA from ProfileStore -> history & vehicleNameSnapshot must remain intact!
        profileStore.delete(id: bikeA.id)
        XCTAssertNil(profileStore.profile(for: bikeA.id))
        let retainedA = historyStore.records(forProfileID: bikeA.id)
        XCTAssertEqual(retainedA.count, 3)
        XCTAssertEqual(retainedA.first?.vehicleNameSnapshot, "重炮通勤")
    }

    func testCorruptHistoryBackupIsolationAndNoGPSMutationAndLegacyImport() throws {
        let dir = try makeTempDir("CorruptAndImport")
        defer { try? FileManager.default.removeItem(at: dir) }

        let historyURL = dir.appendingPathComponent("eridekit_ride_history.json")
        try Data("{corrupt json!!!".utf8).write(to: historyURL)

        let store1 = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(store1.records.isEmpty)
        XCTAssertNotNil(store1.lastLoadWarning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))

        let filesAfter1 = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let backups1 = filesAfter1.filter { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }
        XCTAssertEqual(backups1.count, 1)

        // Second corruption within same second must create a distinct backup without overwriting first!
        try Data("[not valid json".utf8).write(to: historyURL)
        let store2 = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(store2.records.isEmpty)
        let filesAfter2 = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let backups2 = filesAfter2.filter { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }
        XCTAssertEqual(backups2.count, 2)

        // Import legacy JSON: gps_imu MUST stay .phoneSensor with hasAuthoritativePowerSource == false!
        let legacyJSON = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "startedAt": 750000000,
            "endedAt": 750000600,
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
            "id": "22222222-2222-2222-2222-222222222222",
            "startedAt": 750001000,
            "endedAt": 750001500,
            "distanceKm": 5.0,
            "durationSec": 500,
            "maxSpeedKmh": 42.0,
            "avgSpeedKmh": 30.0,
            "peakPowerWatts": 1800,
            "peakRegenWatts": 200,
            "circumferenceMeters": 0.8286,
            "primarySource": "controller_ble",
            "netEnergyWh": 150.0
          }
        ]
        """.data(using: .utf8)!

        let targetBikeID = UUID()
        let imported = try store2.importLegacyJSON(
            data: legacyJSON,
            fallbackVehicleName: "导入车辆",
            assignProfileID: targetBikeID
        )
        XCTAssertEqual(imported, 2)

        // Re-importing same payload deduplicates to 0 new entries
        let reimported = try store2.importLegacyJSON(data: legacyJSON)
        XCTAssertEqual(reimported, 0)

        let gpsRecord = try XCTUnwrap(store2.records.first { $0.id == UUID(uuidString: "11111111-1111-1111-1111-111111111111") })
        XCTAssertEqual(gpsRecord.primaryDomain, .phoneSensor)
        XCTAssertEqual(gpsRecord.primarySourceRaw, "gps_imu")
        XCTAssertFalse(gpsRecord.hasAuthoritativePowerSource)
        XCTAssertEqual(gpsRecord.vehicleNameSnapshot, "导入车辆")
        XCTAssertEqual(gpsRecord.vehicleProfileID, targetBikeID)
    }

    func testTripRecorderOutOfOrderUptimeAndArmedPreBufferCapConsistency() {
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin])

        // 1. Out-of-order .riding steps must not double-count
        let recorder = TripRecorder()
        let times: [TimeInterval] = [10.0, 11.0, 9.5, 12.0]
        for t in times {
            let snap = UnifiedRideSnapshot(uptime: t, ownership: ownership, speedKmh: 36.0)
            _ = recorder.recordStep(
                snapshot: snap,
                profile: nil,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: t
            )
        }
        XCTAssertEqual(recorder.currentTripDistanceKm, 0.020, accuracy: 0.0005)
        XCTAssertEqual(recorder.currentTripActiveSeconds, 2.0, accuracy: 0.01)

        // 2. Out-of-order .armed steps must not double-count or corrupt pre-buffer
        let recorder2 = TripRecorder()
        recorder2.beginArmedPreBuffer()
        for t in times {
            let snap = UnifiedRideSnapshot(uptime: t, ownership: ownership, speedKmh: 3.6)
            _ = recorder2.recordStep(
                snapshot: snap,
                profile: nil,
                phase: .armed,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: t
            )
        }
        XCTAssertEqual(recorder2.armedDistanceMeters, 2.0, accuracy: 0.01)
        XCTAssertEqual(recorder2.armedSampleCount, 3)

        // 3. 240-sample cap eviction keeps armedDistanceMeters consistent with commitArmedPreBuffer
        let recorder3 = TripRecorder()
        recorder3.beginArmedPreBuffer()
        for i in 0..<260 {
            let t = 100.0 + Double(i) * 0.1
            let snap = UnifiedRideSnapshot(uptime: t, ownership: ownership, speedKmh: 3.6)
            _ = recorder3.recordStep(
                snapshot: snap,
                profile: nil,
                phase: .armed,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: t
            )
        }
        XCTAssertEqual(recorder3.armedSampleCount, 240)
        let preArmed = recorder3.armedDistanceMeters
        XCTAssertEqual(preArmed, 23.9, accuracy: 0.01)
        recorder3.commitArmedPreBuffer(profile: nil)
        XCTAssertEqual(recorder3.currentTripDistanceKm * 1000.0, preArmed, accuracy: 0.001)
    }

    func testCorruptDictionaryQuarantineAndMixedArrayFiltering() throws {
        // 1. Unrelated JSON dict array must quarantine rather than fabricating 0 km ghost rides
        let dir1 = try makeTempDir("UnrelatedDict")
        defer { try? FileManager.default.removeItem(at: dir1) }
        try Data(#"[{"foo": "bar", "unrelated": 123}]"#.utf8)
            .write(to: dir1.appendingPathComponent("eridekit_ride_history.json"))
        let store1 = RideHistoryStore(baseDirectory: dir1)
        XCTAssertTrue(store1.records.isEmpty)
        XCTAssertNotNil(store1.lastLoadWarning)
        let backups1 = try FileManager.default.contentsOfDirectory(atPath: dir1.path)
            .filter { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }
        XCTAssertEqual(backups1.count, 1)

        // 2. Corrupt startedAt string must quarantine
        let dir2 = try makeTempDir("BadStartedAt")
        defer { try? FileManager.default.removeItem(at: dir2) }
        try Data(#"[{"corrupt": true, "startedAt": "not-a-date", "bad": [1, 2]}]"#.utf8)
            .write(to: dir2.appendingPathComponent("eridekit_ride_history.json"))
        let store2 = RideHistoryStore(baseDirectory: dir2)
        XCTAssertTrue(store2.records.isEmpty)
        XCTAssertNotNil(store2.lastLoadWarning)

        // 3. CFBoolean startedAt/endedAt must be rejected and quarantined
        let dir3 = try makeTempDir("BoolDates")
        defer { try? FileManager.default.removeItem(at: dir3) }
        try Data(#"[{"startedAt": true, "endedAt": true}]"#.utf8)
            .write(to: dir3.appendingPathComponent("eridekit_ride_history.json"))
        let store3 = RideHistoryStore(baseDirectory: dir3)
        XCTAssertTrue(store3.records.isEmpty)
        XCTAssertNotNil(store3.lastLoadWarning)

        // 4. Mixed array filters out corrupt entries while preserving valid ride records
        let dir4 = try makeTempDir("MixedArray")
        defer { try? FileManager.default.removeItem(at: dir4) }
        let validID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let mixedJSON = """
        [
          {
            "id": "\(validID.uuidString)",
            "startedAt": 750000000,
            "endedAt": 750000300,
            "distanceKm": 3.2,
            "durationSec": 300
          },
          {"corrupt": true, "startedAt": "not-a-date", "bad": [1, 2]},
          {"foo": "bar"},
          "garbage_string"
        ]
        """
        try Data(mixedJSON.utf8).write(to: dir4.appendingPathComponent("eridekit_ride_history.json"))
        let store4 = RideHistoryStore(baseDirectory: dir4)
        XCTAssertEqual(store4.records.count, 1)
        XCTAssertEqual(store4.records.first?.id, validID)
        XCTAssertNil(store4.lastLoadWarning)

        // 5. importLegacyJSON rejects invalid dictionaries cleanly
        let importedCount = try store4.importLegacyJSON(data: Data("""
        [
          {
            "id": "44444444-4444-4444-4444-444444444444",
            "startedAt": 750001000,
            "endedAt": 750001200,
            "distanceKm": 1.5,
            "durationSec": 200
          },
          {"foo": "bar"},
          {"startedAt": "not-a-date"}
        ]
        """.utf8))
        XCTAssertEqual(importedCount, 1)
    }

    func testTripRecorderFallbackLongitudinalGRecoversAfterPauseGap() {
        let recorder = TripRecorder()
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin])

        func step(at uptime: TimeInterval, speedKmh: Double) -> TripMetricsInput {
            let snap = UnifiedRideSnapshot(uptime: uptime, ownership: ownership, speedKmh: speedKmh)
            return recorder.recordStep(
                snapshot: snap,
                profile: nil,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: uptime
            )
        }

        // Initial anchor at t=10.0, then 0.5s acceleration -> valid G
        let m0 = step(at: 10.0, speedKmh: 0.0)
        XCTAssertNil(m0.fallbackLongitudinalG)
        let m1 = step(at: 10.5, speedKmh: 10.0)
        XCTAssertNotNil(m1.fallbackLongitudinalG)
        XCTAssertGreaterThan(m1.fallbackLongitudinalG ?? 0, 0.4)

        // Pause >= 3.0s (t=14.5) re-anchors cleanly with nil G, then next 0.5s step recovers non-nil G
        let mPause = step(at: 14.5, speedKmh: 0.0)
        XCTAssertNil(mPause.fallbackLongitudinalG)
        let mRecovered = step(at: 15.0, speedKmh: 10.0)
        XCTAssertNotNil(mRecovered.fallbackLongitudinalG)
        XCTAssertGreaterThan(mRecovered.fallbackLongitudinalG ?? 0, 0.4)
    }

    func testConcurrentLoadDetailVsAppendAndDeleteDoesNotCrashOrCorrupt() async throws {
        let dir = try makeTempDir("ConcurrentDetail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RideHistoryStore(baseDirectory: dir)
        let seedIDs = (0..<20).map { _ in UUID() }
        let baseDate = Date()

        for (idx, rideID) in seedIDs.enumerated() {
            let rec = RideSessionRecord(
                id: rideID,
                vehicleNameSnapshot: "并发测试车",
                startedAt: baseDate.addingTimeInterval(Double(-idx * 10)),
                endedAt: baseDate.addingTimeInterval(Double(-idx * 10 + 5)),
                distanceKm: 1.5,
                durationSec: 60,
                maxSpeedKmh: 30,
                avgSpeedKmh: 20,
                peakPowerWatts: 800,
                peakRegenWatts: 100
            )
            let detail = RideDetailLog(
                rideId: rideID,
                samples: [
                    RideSamplePoint(elapsedSec: 1, speedKmh: 20, powerWatts: 400, voltageV: 52.0, batteryPercent: 80, whPerKm: 20.0, cumulativeEnergyWh: 10.0)
                ]
            )
            store.append(rec, detail: detail)
        }

        await withTaskGroup(of: Void.self) { group in
            // Concurrent readers calling loadDetail(for:)
            for worker in 0..<4 {
                group.addTask {
                    for iter in 0..<80 {
                        let targetID = seedIDs[(worker + iter) % seedIDs.count]
                        if let loaded = store.loadDetail(for: targetID) {
                            XCTAssertEqual(loaded.rideId, targetID)
                            XCTAssertEqual(loaded.samples.count, 1)
                        }
                    }
                }
            }

            // Concurrent writers appending (triggering eviction past maxStoredRecords) and deleting
            group.addTask {
                for i in 0..<110 {
                    let id = UUID()
                    let rec = RideSessionRecord(
                        id: id,
                        vehicleNameSnapshot: "并发写入",
                        startedAt: baseDate.addingTimeInterval(Double(i + 1)),
                        endedAt: baseDate.addingTimeInterval(Double(i + 2)),
                        distanceKm: 2.0,
                        durationSec: 120,
                        maxSpeedKmh: 35,
                        avgSpeedKmh: 25,
                        peakPowerWatts: 900,
                        peakRegenWatts: 120
                    )
                    let detail = RideDetailLog(
                        rideId: id,
                        samples: [RideSamplePoint(elapsedSec: 1, speedKmh: 25, powerWatts: 500, voltageV: 54.0, batteryPercent: 75, whPerKm: 22.0, cumulativeEnergyWh: 12.0)]
                    )
                    store.append(rec, detail: detail)
                    if i % 5 == 0 {
                        store.delete(id: seedIDs[(i / 5) % seedIDs.count])
                    }
                }
            }
        }

        XCTAssertLessThanOrEqual(store.records.count, RideHistoryStore.maxStoredRecords)
    }

    func testUpdateVehicleNameSyncsMatchingProfileRidesPreservesOthersAndSurvivesDelete() throws {
        let dir = try makeTempDir("VehicleRenameSync")
        defer { try? FileManager.default.removeItem(at: dir) }

        let profileStore = ProfileStore(baseDirectory: dir)
        var bikeA = VehicleProfile(name: "写错名字的爱车", controllerPluginID: "ctrl.a")
        let bikeB = VehicleProfile(name: "日常买菜车", vehiclePluginID: "vh.b")
        profileStore.add(bikeA, activate: true)
        profileStore.add(bikeB, activate: false)

        let historyStore = RideHistoryStore(baseDirectory: dir)
        let now = Date()
        let rideA1 = RideSessionRecord(
            vehicleProfileID: bikeA.id,
            vehicleNameSnapshot: bikeA.name,
            startedAt: now.addingTimeInterval(-3600),
            endedAt: now.addingTimeInterval(-3000),
            distanceKm: 5.2,
            durationSec: 600,
            maxSpeedKmh: 45,
            avgSpeedKmh: 31,
            peakPowerWatts: 1800,
            peakRegenWatts: 300
        )
        let rideA2 = RideSessionRecord(
            vehicleProfileID: bikeA.id,
            vehicleNameSnapshot: bikeA.name,
            startedAt: now.addingTimeInterval(-1800),
            endedAt: now.addingTimeInterval(-1200),
            distanceKm: 3.1,
            durationSec: 400,
            maxSpeedKmh: 42,
            avgSpeedKmh: 28,
            peakPowerWatts: 1500,
            peakRegenWatts: 200
        )
        let rideB = RideSessionRecord(
            vehicleProfileID: bikeB.id,
            vehicleNameSnapshot: bikeB.name,
            startedAt: now.addingTimeInterval(-900),
            endedAt: now.addingTimeInterval(-600),
            distanceKm: 2.0,
            durationSec: 300,
            maxSpeedKmh: 30,
            avgSpeedKmh: 24,
            peakPowerWatts: 800,
            peakRegenWatts: 100
        )
        let legacyRide = RideSessionRecord(
            vehicleProfileID: nil,
            vehicleNameSnapshot: "老版本导入车",
            startedAt: now.addingTimeInterval(-7200),
            endedAt: now.addingTimeInterval(-6600),
            distanceKm: 4.0,
            durationSec: 600,
            maxSpeedKmh: 38,
            avgSpeedKmh: 24,
            peakPowerWatts: 1200,
            peakRegenWatts: 0
        )
        historyStore.append(rideA1)
        historyStore.append(rideA2)
        historyStore.append(rideB)
        historyStore.append(legacyRide)

        // Also start an in-flight ride on bikeA before renaming
        let recorder = TripRecorder()
        recorder.beginArmedPreBuffer(profile: bikeA)
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin])
        _ = recorder.recordStep(
            snapshot: UnifiedRideSnapshot(uptime: 10, ownership: ownership, speedKmh: 20),
            profile: bikeA,
            phase: .riding,
            allowTripIntegration: true,
            allowGPSRecording: false,
            nowUptime: 10
        )

        // Rename bikeA in ProfileStore and synchronize history + in-flight recorder
        bikeA.name = "主力旗舰电摩"
        profileStore.update(bikeA)
        recorder.updateVehicleName(forProfileID: bikeA.id, newName: bikeA.name)
        let updatedCount = historyStore.updateVehicleName(forProfileID: bikeA.id, newName: bikeA.name)
        XCTAssertEqual(updatedCount, 2)
        // Idempotent no-op when already synced
        XCTAssertEqual(historyStore.updateVehicleName(forProfileID: bikeA.id, newName: bikeA.name), 0)

        // Verify persistence across reload and isolation from other vehicles
        let reloadedHistory = RideHistoryStore(baseDirectory: dir)
        let reloadedA = reloadedHistory.records(forProfileID: bikeA.id)
        XCTAssertEqual(reloadedA.count, 2)
        XCTAssertTrue(reloadedA.allSatisfy { $0.vehicleNameSnapshot == "主力旗舰电摩" })
        XCTAssertEqual(reloadedHistory.records(forProfileID: bikeB.id).first?.vehicleNameSnapshot, "日常买菜车")
        XCTAssertEqual(reloadedHistory.records.first(where: { $0.id == legacyRide.id })?.vehicleNameSnapshot, "老版本导入车")

        // In-flight ride archives with corrected name even if profile arg is nil
        let archivedInFlight = recorder.makeArchiveRecord(circumferenceMeters: 0.8286, profile: nil)
        XCTAssertEqual(archivedInFlight.record.vehicleProfileID, bikeA.id)
        XCTAssertEqual(archivedInFlight.record.vehicleNameSnapshot, "主力旗舰电摩")

        // CSV export prefers live resolver name over stale snapshot and falls back to snapshot when deleted
        let csvWithLiveOverride = reloadedHistory.exportCSV(records: [rideA1, rideB]) { pid in
            pid == bikeA.id ? "实时最新车名" : nil
        }
        XCTAssertTrue(csvWithLiveOverride.contains("实时最新车名"))
        XCTAssertTrue(csvWithLiveOverride.contains("日常买菜车"))

        // Deleting bikeA preserves the corrected snapshot (never reverts to the old typo)
        profileStore.delete(id: bikeA.id)
        XCTAssertNil(profileStore.profile(for: bikeA.id))
        let afterDelete = RideHistoryStore(baseDirectory: dir)
        XCTAssertTrue(afterDelete.records(forProfileID: bikeA.id).allSatisfy { $0.vehicleNameSnapshot == "主力旗舰电摩" })
    }
}
