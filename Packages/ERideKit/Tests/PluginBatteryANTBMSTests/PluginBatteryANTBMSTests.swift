// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryANTBMS
import XCTest

private struct SeededPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextBytes(count: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8(truncatingIfNeeded: nextUInt64() >> 24))
        }
        return bytes
    }
}

final class PluginBatteryANTBMSTests: XCTestCase {
    // Verified clean-room request vectors
    private let req7EA1StatusHex = "7EA1010000BE1855AA55"
    private let req7EA1DevInfoHex = "7EA1026C022058C4AA55"
    private let req7EA1SettingsHex = "7EA10200000219A0AA55"
    private let reqLegacyStatusHex = "DBDB00000000"

    // Vector A: 7E A1 0x11 16S Discharging (60.12V, raw -15.5A -> +15.5A discharge, SOC 78%, SOH 98%, 4 temps w/ 2x -40C sentinels)
    private let vec7EA1_16SDischargeHex = "7EA11100007800000410000000000000000000000000000000000000000000000000AB0EAC0EAE0EAD0EB00EAF0EAA0EAE0EB20EAD0EAB0EAC0EB10EAE0EAD0EAD0E1A001B00D8FFD8FF22001F007C1765FF4E0062000101000080C3C901400E65013CEA01005CFCFFFF4D0E000000000000B20E0900AA0E07000800AD0E8B1FAA55"

    // Vector B: 7E A1 0x11 20S Charging (82.44V, raw +12.0A -> -12.0A charge, SOC 92%, SOH 100%, 2 temps w/ 1x -40C sentinel)
    private let vec7EA1_20SChargeHex = "7EA11100007C00000214000000000000000000000000000000000000000000000000181019101A101B101C10181019101A101B101C10181019101A101B101C10181019101A101B101C101C00D8FF1D001C00342078005C00640001010100005A62020086310250340300DD030000201C0000000000001C1005001810010004001A1021B7AA55"

    // 7E A1 0x12 Device Info (`addr = 0x026C`, model = "ANT-BLE24BHUB", sw = "V2.1.0")
    private let vec7EA1_DeviceInfoHex = "7EA1126C0220414E542D424C4532344248554200000056322E312E3000000000000000000000921FAA55"

    // Vector C: Legacy AA 55 AA FF 140B 16S Discharging (54.1V, raw -18.5A -> +18.5A discharge, SOC 64%, 4 ext temps w/ 2x -40C sentinels)
    private let vecLegacy_16SDischargeHex = "AA55AAFF021D0D340D350D360D370D340D350D360D370D340D350D360D370D340D350D360D370000000000000000000000000000000000000000000000000000000000000000FFFFFF474001C9C3800124F8000510FF40000004D20020001E0019001AFFD8FFD80101000000000000FFFFFC17040D37010D340D35100000000000000000000000000000152D"

    // Vector D: Legacy AA 55 AA FF 140B 20S Charging (80.0V, raw +10.2A -> -10.2A charge, SOC 85%, 4 ext temps w/ 1x -40C sentinel)
    private let vecLegacy_20SChargeHex = "AA55AAFF03200FA00FA10FA20FA00FA10FA20FA00FA10FA20FA00FA10FA20FA00FA10FA20FA00FA10FA20FA00FA1000000000000000000000000000000000000000000000000000000665502625A000206CC8008583B00000015180023001F001B001C001AFFD8010101000000000000000330030FA2010FA00FA0140000000000000000000000000000163E"

    func testRequestFramesAndAutoPollLifecycle() throws {
        let reqStatus = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1StatusHex))
        let reqInfo = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1DevInfoHex))
        let reqSettings = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1SettingsHex))
        let reqLegacy = try XCTUnwrap(ANTBMSProtocol.data(fromHex: reqLegacyStatusHex))

        XCTAssertEqual(ANTBMSProtocol.query7EA1Status, reqStatus)
        XCTAssertEqual(ANTBMSProtocol.query7EA1DeviceInfo, reqInfo)
        XCTAssertEqual(ANTBMSProtocol.build7EA1ReadRequest(address: 0x0000, length: 0x02), reqSettings)
        XCTAssertEqual(ANTBMSProtocol.queryLegacyStatus, reqLegacy)
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Request(reqStatus))
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Request(reqInfo))
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Request(reqSettings))

        let driver = ANTBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.ant_bms")
        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [ANTBMSProtocol.serviceUUIDString])
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(ANTBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(ANTBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertEqual(driver.initialHandshakeCommands(), [reqInfo, reqStatus, reqLegacy])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), reqStatus)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), reqLegacy)
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BLE24BHUB", rssi: -50), uptime: 1.0))

        // Receiving a 7E A1 frame locks .auto polling to 7E A1
        let vecA = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        _ = driver.ingestNotification(data: vecA, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .new7EA1)
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.0), reqStatus)
        XCTAssertEqual(driver.pollCommand(nowUptime: 5.0), reqStatus)

        // Reset unlocks auto detection; receiving legacy frame locks .auto polling to legacy
        driver.resetSession()
        XCTAssertNil(driver.detectedProtocolVariant)
        XCTAssertNil(driver.lastStatus)
        let vecC = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_16SDischargeHex))
        _ = driver.ingestNotification(data: vecC, characteristicUUID: "FFE1", timestamp: Date(), uptime: 6.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .legacyAA55)
        XCTAssertEqual(driver.initialHandshakeCommands(), [reqLegacy])
        XCTAssertEqual(driver.pollCommand(nowUptime: 7.0), reqLegacy)
    }

    func testDecode7EA1AndLegacyHexVectorsAndBadChecksums() throws {
        let driver = ANTBMSDriver()

        // 1. 7E A1 0x12 Device Info
        let infoData = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_DeviceInfoHex))
        let obsInfo = driver.ingestNotification(data: infoData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 9.0)
        XCTAssertEqual(obsInfo.count, 1)
        XCTAssertEqual(obsInfo[0].diagnostics["ant.frameType"], "0x12")
        XCTAssertEqual(obsInfo[0].diagnostics["ant.deviceModel"], "ANT-BLE24BHUB")
        XCTAssertEqual(obsInfo[0].diagnostics["ant.swVersion"], "V2.1.0")
        XCTAssertEqual(driver.lastDeviceInfo?.deviceModel, "ANT-BLE24BHUB")
        XCTAssertEqual(driver.lastDeviceInfo?.softwareVersion, "V2.1.0")

        // 2. 7E A1 0x11 16S Discharging (Vector A)
        let vecA = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        let obsA = driver.ingestNotification(data: vecA, characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obsA.count, 1)
        XCTAssertEqual(obsA[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsA[0].origin.pluginID, "battery.ant_bms")
        XCTAssertEqual(obsA[0].batteryVoltageVolts ?? 0, 60.12, accuracy: 0.001)
        XCTAssertEqual(obsA[0].lineCurrentAmps ?? 0, 15.5, accuracy: 0.01)
        XCTAssertEqual(obsA[0].powerWatts ?? 0, 931.86, accuracy: 0.05)
        XCTAssertEqual(obsA[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)
        XCTAssertEqual(obsA[0].controllerTempC ?? 0, 34.0, accuracy: 0.01)
        XCTAssertEqual(obsA[0].diagnostics["ant.rawCurrentAmps"], "-15.5")
        XCTAssertEqual(obsA[0].diagnostics["ant.temp1C"], "26")
        XCTAssertEqual(obsA[0].diagnostics["ant.temp2C"], "27")
        XCTAssertNil(obsA[0].diagnostics["ant.temp3C"])
        XCTAssertNil(obsA[0].diagnostics["ant.temp4C"])
        XCTAssertEqual(obsA[0].diagnostics["ant.deviceModel"], "ANT-BLE24BHUB")

        let statusA = try XCTUnwrap(driver.lastStatus)
        XCTAssertEqual(statusA.cellCount, 16)
        XCTAssertEqual(statusA.cellVoltagesVolts.count, 16)
        XCTAssertEqual(statusA.temperatureSensorsC, [26.0, 27.0, nil, nil])
        XCTAssertEqual(statusA.balancerTempC ?? 0, 31.0, accuracy: 0.01)
        XCTAssertEqual(statusA.sohPercent ?? 0, 98.0, accuracy: 0.01)
        XCTAssertEqual(statusA.totalCapacityAh ?? 0, 30.0, accuracy: 0.01)
        XCTAssertEqual(statusA.remainingCapacityAh ?? 0, 23.4, accuracy: 0.01)
        XCTAssertEqual(statusA.cycleCapacityAh ?? 0, 125.5, accuracy: 0.01)
        XCTAssertEqual(statusA.runtimeSeconds, 3661)
        XCTAssertEqual(statusA.maxCellVoltageVolts ?? 0, 3.762, accuracy: 0.001)
        XCTAssertEqual(statusA.maxCellIndex, 9)
        XCTAssertEqual(statusA.minCellVoltageVolts ?? 0, 3.754, accuracy: 0.001)
        XCTAssertEqual(statusA.minCellIndex, 7)
        XCTAssertEqual(statusA.deltaCellVoltageVolts ?? 0, 0.008, accuracy: 0.001)
        XCTAssertEqual(statusA.averageCellVoltageVolts ?? 0, 3.757, accuracy: 0.001)

        // 3. 7E A1 0x11 20S Charging (Vector B)
        let vecB = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_20SChargeHex))
        let obsB = driver.ingestNotification(data: vecB, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obsB.count, 1)
        XCTAssertEqual(obsB[0].batteryVoltageVolts ?? 0, 82.44, accuracy: 0.001)
        XCTAssertEqual(obsB[0].lineCurrentAmps ?? 0, -12.0, accuracy: 0.01)
        XCTAssertEqual(obsB[0].powerWatts ?? 0, -989.28, accuracy: 0.05)
        XCTAssertEqual(obsB[0].batteryPercent ?? 0, 92.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastStatus?.cellCount, 20)
        XCTAssertEqual(driver.lastStatus?.temperatureSensorsC, [28.0, nil])
        XCTAssertEqual(driver.lastStatus?.sohPercent ?? 0, 100.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastStatus?.balanceStatus, 1)

        // 4. Legacy AA 55 AA FF 140B 16S Discharging (Vector C)
        let vecC = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_16SDischargeHex))
        let obsC = driver.ingestNotification(data: vecC, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.0)
        XCTAssertEqual(obsC.count, 1)
        XCTAssertEqual(obsC[0].batteryVoltageVolts ?? 0, 54.1, accuracy: 0.01)
        XCTAssertEqual(obsC[0].lineCurrentAmps ?? 0, 18.5, accuracy: 0.01)
        XCTAssertEqual(obsC[0].powerWatts ?? 0, 1000.85, accuracy: 0.05)
        XCTAssertEqual(obsC[0].batteryPercent ?? 0, 64.0, accuracy: 0.01)
        XCTAssertEqual(obsC[0].controllerTempC ?? 0, 32.0, accuracy: 0.01)
        XCTAssertEqual(obsC[0].diagnostics["ant.protocol"], "legacy_aa55")
        XCTAssertEqual(driver.lastStatus?.cellCount, 16)
        XCTAssertEqual(driver.lastStatus?.temperatureSensorsC, [25.0, 26.0, nil, nil])
        XCTAssertEqual(driver.lastStatus?.totalCapacityAh ?? 0, 30.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastStatus?.remainingCapacityAh ?? 0, 19.2, accuracy: 0.01)

        // 5. Legacy AA 55 AA FF 140B 20S Charging (Vector D)
        let vecD = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_20SChargeHex))
        let obsD = driver.ingestNotification(data: vecD, characteristicUUID: "FFE1", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obsD.count, 1)
        XCTAssertEqual(obsD[0].batteryVoltageVolts ?? 0, 80.0, accuracy: 0.01)
        XCTAssertEqual(obsD[0].lineCurrentAmps ?? 0, -10.2, accuracy: 0.01)
        XCTAssertEqual(obsD[0].powerWatts ?? 0, -816.0, accuracy: 0.05)
        XCTAssertEqual(obsD[0].batteryPercent ?? 0, 85.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastStatus?.cellCount, 20)
        XCTAssertEqual(driver.lastStatus?.temperatureSensorsC, [27.0, 28.0, 26.0, nil])
        XCTAssertEqual(driver.lastStatus?.balanceStatus, 1)

        // 6. Bad CRC-16 (7E A1) and bad sum16 (AA 55 AA FF) rejections
        var bad7E = [UInt8](vecA)
        bad7E[bad7E.count - 4] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(bad7E), characteristicUUID: "FFE1", timestamp: Date(), uptime: 14.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)

        var badLegacy = [UInt8](vecC)
        badLegacy[139] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(badLegacy), characteristicUUID: "FFE1", timestamp: Date(), uptime: 15.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 2)

        // 7. Strict variant filtering & 0x12 settings register frame
        XCTAssertNil(ANTBMSProtocol.parseFrame(vecC, variant: .new7EA1))
        XCTAssertNil(ANTBMSProtocol.parseFrame(vecA, variant: .legacyAA55))
        let settingsPayload: [UInt8] = [0xA1, 0x12, 0x00, 0x00, 0x02, 0x34, 0x12]
        let settingsCRC = ANTBMSProtocol.crc16Modbus(settingsPayload)
        let settingsFrame = Data([0x7E] + settingsPayload + [UInt8(settingsCRC & 0xFF), UInt8(settingsCRC >> 8), 0xAA, 0x55])
        let obsSettings = driver.ingestNotification(data: settingsFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 15.5)
        XCTAssertEqual(obsSettings.count, 1)
        XCTAssertEqual(obsSettings[0].diagnostics["ant.address"], "0x0000")
        XCTAssertEqual(driver.lastSettings?.address, 0x0000)
        XCTAssertEqual(driver.lastSettings?.payloadBytes, [0x34, 0x12])

        // 8. invertCurrentPolarity option flips ERideKit polarity while keeping raw wire current intact
        let invertedProfile = VehicleProfile(
            name: "ANT Inverted",
            batteryPluginID: ANTBMSDriver.pluginID,
            pluginConfigs: [
                ANTBMSDriver.pluginID: ANTBMSConfig(invertCurrentPolarity: true).encodedData()!
            ]
        )
        driver.configure(profile: invertedProfile)
        let obsInverted = driver.ingestNotification(data: vecA, characteristicUUID: "FFE1", timestamp: Date(), uptime: 16.0)
        XCTAssertEqual(obsInverted.count, 1)
        XCTAssertEqual(obsInverted[0].lineCurrentAmps ?? 0, -15.5, accuracy: 0.01)
        XCTAssertEqual(obsInverted[0].powerWatts ?? 0, -931.86, accuracy: 0.05)
    }

    func testCharacteristicPresetsLinkProfileConfigureAndNotificationFiltering() throws {
        let expectedPairs: [(ANTBMSCharacteristicPreset, String, String, String, String)] = [
            (.ffe1Shared, ANTBMSProtocol.ffe1UUIDString, ANTBMSProtocol.ffe1UUIDString, "FFE1", "FFE2"),
            (.ffe1NotifyFfe2Write, ANTBMSProtocol.ffe1UUIDString, ANTBMSProtocol.ffe2UUIDString, "FFE1", "FFE4"),
            (.ffe4NotifyFfe2Write, ANTBMSProtocol.ffe4UUIDString, ANTBMSProtocol.ffe2UUIDString, "FFE4", "FFE1"),
            (.ffe4NotifyFfe1Write, ANTBMSProtocol.ffe4UUIDString, ANTBMSProtocol.ffe1UUIDString, "FFE4", "FFE2"),
            (.ffe2Shared, ANTBMSProtocol.ffe2UUIDString, ANTBMSProtocol.ffe2UUIDString, "FFE2", "FFE1"),
            (.ffe4Shared, ANTBMSProtocol.ffe4UUIDString, ANTBMSProtocol.ffe4UUIDString, "FFE4", "FFE2")
        ]

        let vecA = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        let driver = ANTBMSDriver()

        for (preset, expectedNotify, expectedWrite, shortNotify, wrongNotify) in expectedPairs {
            let cfgData = try XCTUnwrap(ANTBMSConfig(characteristicPreset: preset).encodedData())
            let profile = VehicleProfile(
                name: "Preset \(preset.rawValue)",
                batteryPluginID: ANTBMSDriver.pluginID,
                pluginConfigs: [ANTBMSDriver.pluginID: cfgData]
            )
            driver.configure(profile: profile)

            let link = driver.linkProfile
            XCTAssertEqual(link.notifyCharacteristicUUIDs, [expectedNotify])
            XCTAssertEqual(link.writeCharacteristicUUIDs, [expectedWrite])
            XCTAssertEqual(link.writeCharacteristicUUIDs.first, expectedWrite)

            // Reject unrelated characteristic notifications
            let rejected = driver.ingestNotification(data: vecA, characteristicUUID: wrongNotify, timestamp: Date(), uptime: 1.0)
            XCTAssertTrue(rejected.isEmpty, "Preset \(preset.rawValue) must reject \(wrongNotify)")

            // Accept configured notify characteristic (short and full UUID)
            let acceptedShort = driver.ingestNotification(data: vecA, characteristicUUID: shortNotify, timestamp: Date(), uptime: 2.0)
            XCTAssertEqual(acceptedShort.count, 1, "Preset \(preset.rawValue) must accept \(shortNotify)")
            let acceptedFull = driver.ingestNotification(data: vecA, characteristicUUID: expectedNotify.lowercased(), timestamp: Date(), uptime: 3.0)
            XCTAssertEqual(acceptedFull.count, 1, "Preset \(preset.rawValue) must accept full UUID \(expectedNotify)")
        }
    }

    func testMTU20ByteFragmentationSplitPreamblesEchoAndGarbageResync() throws {
        let vecA = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        let vecC = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_16SDischargeHex))
        let reqStatus = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1StatusHex))

        // Build stream with garbage, split 7E | A1 preamble, echoed request, corrupted 7E A1 frame containing nested valid vecC (split AA 55 AA | FF)
        var acc = ANTBMSFrameAccumulator()
        var stream: [UInt8] = Array(repeating: 0x00, count: 19)
        stream.append(0x7E) // ends chunk 1 right at 0x7E
        stream.append(contentsOf: Array([UInt8](vecA).dropFirst(1)))
        stream.append(contentsOf: [UInt8](reqStatus)) // echoed 10B request ignored cleanly
        stream.append(contentsOf: [0x7E, 0xA1, 0x11, 0x00, 0x00, 0x10]) // corrupted header (expectedLen=26) before nested legacy
        stream.append(contentsOf: [UInt8](vecC))

        var decoded: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            decoded.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(decoded, [vecA, vecC])
        XCTAssertEqual(acc.validFrames, 2)

        // Explicit split preambles across 1-byte/2-byte boundaries: [AA, 55, AA] then [FF, ...]
        acc.reset()
        let legacyBytes = [UInt8](vecC)
        XCTAssertTrue(acc.feed(Data([0x11, 0x22, 0xAA, 0x55])).isEmpty)
        XCTAssertTrue(acc.feed(Data([0xAA])).isEmpty)
        let out = acc.feed(Data(legacyBytes[3..<legacyBytes.count]))
        XCTAssertEqual(out, [vecC])
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let reqStatus = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1StatusHex))
        let slicedReq = (Data([0xDE, 0xAD]) + reqStatus).dropFirst(2)
        XCTAssertNotEqual(slicedReq.startIndex, 0)
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Request(slicedReq))
        let guardPolicy = ANTBMSCommandGuardPolicy()
        XCTAssertEqual(guardPolicy.validateOutbound(slicedReq, permission: .readOnlyTelemetry), .allowed)

        let reqLegacy = try XCTUnwrap(ANTBMSProtocol.data(fromHex: reqLegacyStatusHex))
        let slicedLegacyReq = (Data([0xAA, 0xBB]) + reqLegacy).dropFirst(2)
        XCTAssertNotEqual(slicedLegacyReq.startIndex, 0)
        XCTAssertEqual(guardPolicy.validateOutbound(slicedLegacyReq, permission: .readOnlyTelemetry), .allowed)

        let vecA = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        let slicedA = (Data([0xBE, 0xEF, 0x42]) + vecA).dropFirst(3)
        XCTAssertNotEqual(slicedA.startIndex, 0)
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Response(slicedA))
        XCTAssertNotNil(ANTBMSProtocol.parseFrame(slicedA))

        let vecC = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_16SDischargeHex))
        let slicedC = (Data([0x12, 0x34]) + vecC).dropFirst(2)
        XCTAssertNotEqual(slicedC.startIndex, 0)
        XCTAssertTrue(ANTBMSProtocol.verifyLegacyResponse(slicedC))
        XCTAssertNotNil(ANTBMSProtocol.parseFrame(slicedC))

        var acc = ANTBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedA), [vecA])
        XCTAssertEqual(acc.feed(slicedC), [vecC])

        let driver = ANTBMSDriver()
        let obs = driver.ingestNotification(data: slicedA, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(ANTBMSConfig(autoConnect: false, protocolVariant: .legacyAA55, characteristicPreset: .ffe4NotifyFfe2Write, pollIntervalMs: 500).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(ANTBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolVariant, .legacyAA55)
        XCTAssertEqual(decodedCfg.characteristicPreset, .ffe4NotifyFfe2Write)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 500)
    }

    func testSentinelClampingAndBoundsSanitization() throws {
        // Construct a 7E A1 0x11 frame with 2 cells (out of range 200mV & 6000mV), 4 temp sensors (-40C, 0x7FFF, Int16.min, 151C),
        // MOS=Int16.min, Bal=0x7FFF, PackV=250.00V (>200V), Current=1500.0A (>1000A), SOC=101, SOH=101
        let M = 4
        let N = 2
        let offset = 2 * N + 2 * M // 12
        let dataLen = 86 + offset - 6 // 92
        var bytes = [UInt8](repeating: 0, count: 6 + dataLen + 4)
        bytes[0] = 0x7E; bytes[1] = 0xA1; bytes[2] = 0x11
        bytes[5] = UInt8(dataLen)
        bytes[8] = UInt8(M)
        bytes[9] = UInt8(N)
        // Cell 1 = 200 mV, Cell 2 = 6000 mV
        bytes[34] = 0xC8; bytes[35] = 0x00
        bytes[36] = 0x70; bytes[37] = 0x17
        // Temps: -40 (0xFFD8), 0x7FFF, Int16.min (0x8000), 151 (0x0097)
        let tempBase = 34 + 2 * N
        bytes[tempBase + 0] = 0xD8; bytes[tempBase + 1] = 0xFF
        bytes[tempBase + 2] = 0xFF; bytes[tempBase + 3] = 0x7F
        bytes[tempBase + 4] = 0x00; bytes[tempBase + 5] = 0x80
        bytes[tempBase + 6] = 0x97; bytes[tempBase + 7] = 0x00
        // MOS = Int16.min, Bal = 0x7FFF
        bytes[34 + offset + 0] = 0x00; bytes[34 + offset + 1] = 0x80
        bytes[36 + offset + 0] = 0xFF; bytes[36 + offset + 1] = 0x7F
        // PackV = 25000 (250.00 V > 200 V)
        bytes[38 + offset + 0] = 0xA8; bytes[38 + offset + 1] = 0x61
        // Current = 15000 (1500.0 A > 1000 A)
        bytes[40 + offset + 0] = 0x98; bytes[40 + offset + 1] = 0x3A
        // SOC = 101, SOH = 101
        bytes[42 + offset + 0] = 101; bytes[44 + offset + 0] = 101

        let crc = ANTBMSProtocol.crc16Modbus(Array(bytes[1..<(bytes.count - 4)]))
        bytes[bytes.count - 4] = UInt8(crc & 0xFF)
        bytes[bytes.count - 3] = UInt8(crc >> 8)
        bytes[bytes.count - 2] = 0xAA
        bytes[bytes.count - 1] = 0x55

        let driver = ANTBMSDriver()
        let obs = driver.ingestNotification(data: Data(bytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertNil(obs[0].batteryVoltageVolts)
        XCTAssertNil(obs[0].lineCurrentAmps)
        XCTAssertNil(obs[0].powerWatts)
        XCTAssertNil(obs[0].batteryPercent)
        XCTAssertNil(obs[0].controllerTempC)
        XCTAssertEqual(driver.lastStatus?.cellVoltagesVolts, [])
        XCTAssertEqual(driver.lastStatus?.temperatureSensorsC, [nil, nil, nil, nil])
        XCTAssertNil(driver.lastStatus?.sohPercent)
        XCTAssertNil(driver.lastStatus?.balancerTempC)

        // Invalid cellCount == 0 or > 32 rejected cleanly without OOB
        var badCount = bytes
        badCount[9] = 0
        let crc0 = ANTBMSProtocol.crc16Modbus(Array(badCount[1..<(badCount.count - 4)]))
        badCount[badCount.count - 4] = UInt8(crc0 & 0xFF)
        badCount[badCount.count - 3] = UInt8(crc0 >> 8)
        XCTAssertNil(ANTBMSProtocol.parseFrame(Data(badCount)))

        var badCount33 = bytes
        badCount33[9] = 33
        let crc33 = ANTBMSProtocol.crc16Modbus(Array(badCount33[1..<(badCount33.count - 4)]))
        badCount33[badCount33.count - 4] = UInt8(crc33 & 0xFF)
        badCount33[badCount33.count - 3] = UInt8(crc33 >> 8)
        XCTAssertNil(ANTBMSProtocol.parseFrame(Data(badCount33)))
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = ANTBMSCommandGuardPolicy()
        let reqStatus = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1StatusHex))
        let reqInfo = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1DevInfoHex))
        let reqSettings = try XCTUnwrap(ANTBMSProtocol.data(fromHex: req7EA1SettingsHex))
        let reqLegacy = try XCTUnwrap(ANTBMSProtocol.data(fromHex: reqLegacyStatusHex))

        // Allowed ONLY under .readOnlyTelemetry
        for allowedReq in [reqStatus, reqInfo, reqSettings, reqLegacy] {
            XCTAssertEqual(policy.validateOutbound(allowedReq, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(allowedReq, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(allowedReq, permission: .explicitUserPairing).isAllowed)
        }

        // Rejected under ALL 3 permissions: 0x51 FET/reset, 0x03 write, 0x23 auth, bad len/CRC/trailer
        let forbiddenHexes = [
            "7EA151010000D8E5AA55", // 0x51 discharge MOS off
            "7EA1510300007925AA55", // 0x51 discharge MOS on
            "7EA151040000C8E4AA55", // 0x51 charge MOS off
            "7EA1510600006924AA55", // 0x51 charge MOS on
            "7EA1510900005927AA55", // 0x51 reset/zero
            "7EA103000002185CAA55", // 0x03 param write
            "7EA123000000925DAA55", // 0x23 auth write
            "7EA1010000BE1854AA55", // bad CRC
            "7EA1010000BE1855AA54", // bad trailer
            "7EA1010000BE1855AA",   // truncated 9B
            "DBDB0000000000"        // 7B legacy
        ]
        var forbidden: [Data] = try forbiddenHexes.map { try XCTUnwrap(ANTBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())
        forbidden.append(ANTBMSProtocol.build7EA1ReadRequest(address: 0x0000, length: 0))
        forbidden.append(ANTBMSProtocol.build7EA1ReadRequest(address: 0x0000, length: 33))

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndWhitelist() {
        let driver = ANTBMSDriver(config: ANTBMSConfig(whitelistedNameKeywords: ["CUSTOMANT"]))
        let boundID = UUID()

        // Unbound generic / unnamed FFE0 -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HC-08", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        // Cross-vendor excluded names -> 0 even if bound!
        let excludedNames = [
            "JK-BD6A24S10P", "JIKONG-BMS", "JK_B2A",
            "FARD-72680", "FD-84530", "YQ-FOC", "YUANQU-01", "YUNQU-02", "ControlDM",
            "DALY-BMS", "DL-12345", "JBD-SP24S",
            "LINGBO-FOC", "LBMC-072", "NINEBOT-GT2", "SEGWAY-P100", "MISCOOTER1234", "M365-PRO"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Restricted UART 6E400001* -> 0 even if bound and named ANT-*
        let nus = BLEDiscoveredPeripheral(id: boundID, name: "ANT-BLE24BHUB", rssi: -40, advertisedServiceUUIDs: ["6e400001-b5a3-f393-e0a9-e50e24dcca9e"])
        XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)

        // Valid whitelisted names
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BMS-01", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BLE24BHUB", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANT_20S", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANTBMS", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BLE16ZMUB", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomANT-Pack", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)

        // Valid bound custom-renamed peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyCustomPack", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"protocolVariant":"unknown_variant","characteristicPreset":"unknown_preset","pollIntervalMs":999999,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  ant_custom ","","ANT_CUSTOM"],"boundPeripheralName":"  MyANT  "}"#
        let decoded = try JSONDecoder().decode(ANTBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolVariant, .auto)
        XCTAssertEqual(decoded.characteristicPreset, .ffe1Shared)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["ANT_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyANT")

        let lowPoll = try JSONDecoder().decode(ANTBMSConfig.self, from: Data(#"{"pollIntervalMs":10}"#.utf8))
        XCTAssertEqual(lowPoll.pollIntervalMs, 250)

        var profile = VehicleProfile(name: "ANT Test", batteryPluginID: ANTBMSDriver.pluginID)
        profile.pluginConfigs[ANTBMSDriver.pluginID] = decoded.encodedData()
        let driver = ANTBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        // Corrupt config falls back safely
        XCTAssertNil(ANTBMSConfig.decode(from: Data()))
        profile.pluginConfigs[ANTBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 1000)
        XCTAssertEqual(driver.currentConfig.characteristicPreset, .ffe1Shared)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testANTBMSConfigAutoConnectDefaultsTrueAndPersistsFalse() throws {
        let legacyJSON = #"{"protocolVariant":"auto","pollIntervalMs":1000}"#
        let decodedLegacy = try JSONDecoder().decode(ANTBMSConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        let driver = ANTBMSDriver()
        XCTAssertTrue(driver.currentConfig.autoConnect)

        var profile = VehicleProfile(name: "ANT AutoConnect False", batteryPluginID: ANTBMSDriver.pluginID)
        profile.pluginConfigs[ANTBMSDriver.pluginID] = ANTBMSConfig(autoConnect: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertFalse(ANTBMSConfig.decode(from: profile).autoConnect)
    }

    func testANTBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x414E_5442_4D53_3031)
        var acc = ANTBMSFrameAccumulator()
        let driver = ANTBMSDriver()
        let guardPolicy = ANTBMSCommandGuardPolicy()
        let real7E = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vec7EA1_16SDischargeHex))
        let realLegacy = try XCTUnwrap(ANTBMSProtocol.data(fromHex: vecLegacy_16SDischargeHex))

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Random byte noise with non-zero Data slice offset
                let bytes = prng.nextBytes(count: prng.nextInt(260) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Random 7E A1 / AA 55 AA FF header with arbitrary length & payload
                var bytes: [UInt8] = (i % 2 == 0) ? [0x7E, 0xA1, 0x11, 0x00, 0x00, UInt8(prng.nextInt(256))] : [0xAA, 0x55, 0xAA, 0xFF]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(180)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated valid frames with trailing garbage
                let base = (i % 2 == 0) ? real7E : realLegacy
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Mutated concatenated 7E A1 + legacy frames sliced at non-zero startIndex
                var combined = [UInt8](real7E) + [UInt8](realLegacy)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Valid CRC-16/MODBUS 7E A1 frame with fuzzed M/N cell & temp counts
                let dataLen = 40 + prng.nextInt(120)
                var body: [UInt8] = [0xA1, 0x11, 0x00, 0x00, UInt8(dataLen)]
                body.append(contentsOf: prng.nextBytes(count: dataLen))
                let crc = ANTBMSProtocol.crc16Modbus(body)
                let frame: [UInt8] = [0x7E] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8), 0xAA, 0x55]
                rawData = Data([0x99] + frame).dropFirst(1)
            }

            _ = ANTBMSProtocol.verify7EA1Request(rawData)
            _ = ANTBMSProtocol.verify7EA1Response(rawData)
            _ = ANTBMSProtocol.verifyLegacyResponse(rawData)
            _ = ANTBMSProtocol.parseFrame(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFE1", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = ANTBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
