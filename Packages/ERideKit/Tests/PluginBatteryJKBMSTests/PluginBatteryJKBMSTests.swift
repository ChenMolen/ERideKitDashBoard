// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryJKBMS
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

final class PluginBatteryJKBMSTests: XCTestCase {
    // Verified clean-room JK02 20-byte request vectors (`AA 55 90 EB ... sum8`)
    private let req96Hex = "AA5590EB96000000000000000000000000000010"
    private let req97Hex = "AA5590EB97000000000000000000000000000011"

    // Verified clean-room JK02 300-byte response vectors (`55 AA EB 90 ... sum8`)
    // 0x02 24S Discharging: 16 cells (3.850..3.865V), 61.720V, -15.000A raw (discharge +15.000A), T1=26.5C, T2=25.8C, MOS=34.2C, SOC=78%
    private let v02_24sDischargeHex = "55AAEB9002010A0F0B0F0C0F0D0F0E0F0F0F100F110F120F130F140F150F160F170F180F190F00000000000000000000000000000000FFFF0000110F0F000F0032003200320032003200320032003200320032003200320032003200320032000000000000000000000000000000000000000000000018F1000068200E0068C5FFFF09010201560100000000004E685B0000307500002A000000E03913006200000000000000010100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000007F"

    // 0x02 24S Charging + Fault + Disconnected T2: 61.720V, +12.500A raw (charge -12.500A), T1=26.5C, T2=0x8000 (nil), MOS=34.2C, errors=0x1008
    private let v02_24sChargeFaultHex = "55AAEB9002020A0F0B0F0C0F0D0F0E0F0F0F100F110F120F130F140F150F160F170F180F190F00000000000000000000000000000000FFFF0000110F0F000F0032003200320032003200320032003200320032003200320032003200320032000000000000000000000000000000000000000000000018F10000ACC50B00D430000009010080560108100000004E685B0000307500002A000000E0391300620000000000000001010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000D4"

    // 0x02 32S 28-cell Charging: 101.178V, +20.000A raw (charge -20.000A), T1=24.0C, T2=-5.5C, MOS@144=38.5C, bal=+1.250A, balAct=1, SOC=64%
    private let v02_32sChargeHex = "55AAEB900203100E110E120E130E140E150E160E170E180E190E1A0E1B0E1C0E1D0E1E0E1F0E200E210E220E230E240E250E260E270E280E290E2A0E2B0E0000000000000000FFFFFF0F1E0E1B001B002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D0000000000000000008101000000003A8B010088E01E00204E0000F000C9FF00000000E2040140007D000050C3000012000000A0BB0D006300000000A302000101000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000CA"

    // 0x01 Settings: 16 cells, UVP=2.800V, OVP=4.200V, maxChg=20A, maxDsg=80A, all switches ON
    private let v01_settingsHex = "55AAEB900101800C0000F00A0000B80B000068100000361000000A00000054100000B80B000068100000000000008C0A0000204E00000000000000000000803801000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001000000001000000010000000100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000FC"

    // 0x03 Device Info: Vendor="JK-B2A24S20P", HW="11.XW", SW="11.26", uptime=172800s, powerOn=15, devName="JK-B2A24S20P", mfg="240515", SN="JK240515001"
    private let v03_deviceInfoHex = "55AAEB9003014A4B2D4232413234533230500000000031312E585700000031312E323600000000A302000F0000004A4B2D423241323453323050000000003132333400000000000000000000000032343035313500004A4B3234303531353030313132333400000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000049"

    func testRequestFramesAndLinkProfileContracts() throws {
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let req97 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req97Hex))
        XCTAssertEqual(JKBMSProtocol.queryCellInfo, req96)
        XCTAssertEqual(JKBMSProtocol.queryDeviceInfo, req97)
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(req96))
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(req97))

        let driver = JKBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.jk_bms")
        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [JKBMSProtocol.notifyCharacteristicUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs.first, JKBMSProtocol.writeCharacteristicUUIDString)
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JKBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JKBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertEqual(driver.initialHandshakeCommands(), [req97, req96])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), req96)
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S", rssi: -50), uptime: 1.0))
    }

    func testDecodeHexVectors24S32SSettingsDeviceInfoAndBadChecksum() throws {
        let driver = JKBMSDriver()

        // 1. 0x02 24S Discharging
        let dsgData = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let obsDsg = driver.ingestNotification(data: dsgData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsDsg[0].origin.pluginID, "battery.jk_bms")
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 61.720, accuracy: 0.001)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)
        // ERideKit convention: +discharge / -charge
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 15.0, accuracy: 0.001)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 925.8, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].controllerTempC ?? 0, 34.2, accuracy: 0.05)
        XCTAssertEqual(obsDsg[0].diagnostics["jk.rawCurrentAmps"], "-15.000")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.variant"], "jk02_24s")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.temp1C"], "26.5")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.temp2C"], "25.8")

        let cell24 = try XCTUnwrap(driver.lastCellInfo)
        XCTAssertEqual(cell24.variant, .jk02_24s)
        XCTAssertEqual(cell24.activeCellCount, 16)
        XCTAssertEqual(cell24.minCellVoltageVolts ?? 0, 3.850, accuracy: 0.001)
        XCTAssertEqual(cell24.maxCellVoltageVolts ?? 0, 3.865, accuracy: 0.001)
        XCTAssertEqual(cell24.minCellIndex, 1)
        XCTAssertEqual(cell24.maxCellIndex, 16)
        XCTAssertEqual(cell24.remainingCapacityAh ?? 0, 23.4, accuracy: 0.001)
        XCTAssertEqual(cell24.nominalCapacityAh ?? 0, 30.0, accuracy: 0.001)
        XCTAssertEqual(cell24.cycleCount, 42)
        XCTAssertEqual(cell24.sohPercent ?? 0, 98.0, accuracy: 0.01)
        XCTAssertEqual(cell24.chargingMOSFETEnabled, true)
        XCTAssertEqual(cell24.dischargingMOSFETEnabled, true)

        // 2. 0x02 24S Charging + Fault + Disconnected T2 (0x8000 -> nil)
        let chgData = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sChargeFaultHex))
        let obsChg = driver.ingestNotification(data: chgData, characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obsChg.count, 1)
        XCTAssertEqual(obsChg[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.001)
        XCTAssertEqual(obsChg[0].powerWatts ?? 0, -771.5, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].diagnostics["jk.rawCurrentAmps"], "12.500")
        XCTAssertNil(obsChg[0].diagnostics["jk.temp2C"])
        XCTAssertEqual(obsChg[0].diagnostics["jk.errors"], "0x00001008")
        XCTAssertEqual(driver.lastCellInfo?.errorsBitmask, 0x1008)
        XCTAssertEqual(driver.lastCellInfo?.activeErrors, ["Cell Undervoltage", "Cell Overvoltage"])
        XCTAssertNil(driver.lastCellInfo?.temp2C)

        // 3. 0x03 Device Info (passcodes never exposed)
        let f03Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v03_deviceInfoHex))
        let obs03 = driver.ingestNotification(data: f03Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.0)
        XCTAssertEqual(obs03.count, 1)
        XCTAssertEqual(obs03[0].diagnostics["jk.frameType"], "0x03")
        XCTAssertEqual(obs03[0].diagnostics["jk.vendorID"], "JK-B2A24S20P")
        XCTAssertEqual(obs03[0].diagnostics["jk.hwVersion"], "11.XW")
        XCTAssertEqual(obs03[0].diagnostics["jk.swVersion"], "11.26")
        XCTAssertEqual(obs03[0].diagnostics["jk.serialNumber"], "JK240515001")
        XCTAssertFalse(obs03[0].diagnostics.values.contains("1234"))
        XCTAssertEqual(driver.lastDeviceInfo?.uptimeSeconds, 172_800)
        XCTAssertEqual(driver.lastDeviceInfo?.powerOnCount, 15)
        XCTAssertEqual(driver.lastDeviceInfo?.inferredVariant, .jk02_32s)

        // 4. 0x02 32S 28-cell Charging (MOS@144 = 38.5C, errors32@166 = 0, bal = +1.25A, SOC = 64%)
        let f32Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))
        let obs32 = driver.ingestNotification(data: f32Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obs32.count, 1)
        XCTAssertEqual(obs32[0].batteryVoltageVolts ?? 0, 101.178, accuracy: 0.001)
        XCTAssertEqual(obs32[0].lineCurrentAmps ?? 0, -20.0, accuracy: 0.001)
        XCTAssertEqual(obs32[0].powerWatts ?? 0, -2023.56, accuracy: 0.01)
        XCTAssertEqual(obs32[0].batteryPercent ?? 0, 64.0, accuracy: 0.01)
        XCTAssertEqual(obs32[0].controllerTempC ?? 0, 38.5, accuracy: 0.05)
        XCTAssertEqual(obs32[0].diagnostics["jk.variant"], "jk02_32s")
        XCTAssertEqual(obs32[0].diagnostics["jk.temp2C"], "-5.5")
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 28)
        XCTAssertEqual(driver.lastCellInfo?.balancingCurrentAmps ?? 0, 1.25, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellInfo?.balancingAction, .charging)

        // 5. 0x01 Settings
        let f01Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v01_settingsHex))
        let obs01 = driver.ingestNotification(data: f01Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 14.0)
        XCTAssertEqual(obs01.count, 1)
        XCTAssertEqual(obs01[0].diagnostics["jk.frameType"], "0x01")
        XCTAssertEqual(obs01[0].diagnostics["jk.cellCount"], "16")
        XCTAssertEqual(driver.lastSettings?.cellUVPVolts ?? 0, 2.800, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.cellOVPVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.maxChargeCurrentAmps ?? 0, 20.0, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.maxDischargeCurrentAmps ?? 0, 80.0, accuracy: 0.001)

        // 6. Unrelated characteristic ignored
        XCTAssertTrue(driver.ingestNotification(data: dsgData, characteristicUUID: "FFF1", timestamp: Date(), uptime: 15.0).isEmpty)

        // 7. Bad checksum rejected & increments checksumErrors
        var badBytes = [UInt8](dsgData)
        badBytes[299] ^= 0xFF
        let badObs = driver.ingestNotification(data: Data(badBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 16.0)
        XCTAssertTrue(badObs.isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)
    }

    func testAutoDetection32SWithoutPriorDeviceInfoAndResetClearsHints() throws {
        // Feed 32S frame directly with NO prior 0x03/0x01 hint -> structural cross-check detects .jk02_32s
        let driver = JKBMSDriver()
        let f32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))
        let obs32 = driver.ingestNotification(data: f32, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs32.count, 1)
        XCTAssertEqual(driver.lastCellInfo?.variant, .jk02_32s)
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 28)

        // Feed 24S frame even after 32S hint -> structural cross-check handles 24S cleanly
        driver.resetSession()
        XCTAssertNil(driver.lastCellInfo)
        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let obs24 = driver.ingestNotification(data: f24, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs24.count, 1)
        XCTAssertEqual(driver.lastCellInfo?.variant, .jk02_24s)
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 16)
    }

    func testMTU20ByteFragmentationSplitPreambleGarbageResyncAndTrailingBytes() throws {
        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let f32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))

        // Garbage prefix ending right before split preamble (`55 AA | EB 90`), plus 20B trailing echo after f24, plus noise, plus f32
        var stream: [UInt8] = [0x01, 0x02, 0x55, 0xAA, 0x00, 0xFF]
        stream.append(contentsOf: [UInt8](f24))
        stream.append(contentsOf: [0xAA, 0x55, 0x90, 0xEB, 0x96, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10])
        stream.append(contentsOf: [0x55, 0xAA, 0xEB, 0x90, 0x02]) // False truncated preamble before f32
        stream.append(contentsOf: [UInt8](f32))

        var acc = JKBMSFrameAccumulator()
        var decoded: [Data] = []
        // Feed in 20-byte BLE MTU chunks (also forces split across 55 AA | EB 90)
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            decoded.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(decoded, [f24, f32])
        XCTAssertEqual(acc.validFrames, 2)
        XCTAssertGreaterThanOrEqual(acc.checksumErrors, 1)

        // Trailing bytes attached to a single parseFrame call (320 bytes total)
        let padded320 = f24 + Data(repeating: 0xAA, count: 20)
        XCTAssertTrue(JKBMSProtocol.verifyResponseChecksum(padded320))
        XCTAssertNotNil(JKBMSProtocol.parseFrame(padded320))
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllEntryPoints() throws {
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let slicedReq = (Data([0xDE, 0xAD]) + req96).dropFirst(2)
        XCTAssertNotEqual(slicedReq.startIndex, 0)
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(slicedReq))
        let guardPolicy = JKBMSCommandGuardPolicy()
        XCTAssertEqual(guardPolicy.validateOutbound(slicedReq, permission: .readOnlyTelemetry), .allowed)

        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let slicedResp = (Data([0xBE, 0xEF, 0x42]) + f24).dropFirst(3)
        XCTAssertNotEqual(slicedResp.startIndex, 0)
        XCTAssertTrue(JKBMSProtocol.verifyResponseChecksum(slicedResp))
        XCTAssertNotNil(JKBMSProtocol.parseFrame(slicedResp))

        var acc = JKBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedResp), [f24])

        let driver = JKBMSDriver()
        let obs = driver.ingestNotification(data: slicedResp, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(JKBMSConfig(autoConnect: false, protocolVariant: .jk02_32s, pollIntervalMs: 500).encodedData())
        let slicedCfg = (Data([0x11, 0x22]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(JKBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolVariant, .jk02_32s)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 500)
    }

    func testSentinelClampingAndBoundsSanitization() throws {
        // Construct a 24S 0x02 frame with 0 active cells, out-of-range cell voltage, SOC=255, T1=0x7FFF, T2=-0.1C (0xFFFF), MOS=-90.0C, packV=250V, current=1500A
        var bytes = [UInt8](repeating: 0, count: 300)
        bytes[0] = 0x55; bytes[1] = 0xAA; bytes[2] = 0xEB; bytes[3] = 0x90
        bytes[4] = 0x02; bytes[5] = 0x09
        // Cell 1 = 200 mV (below 500mV), Cell 2 = 6000 mV (above 5500mV)
        bytes[6] = 0xC8; bytes[7] = 0x00
        bytes[8] = 0x70; bytes[9] = 0x17
        // Pack voltage = 250,000 mV (250 V > 200 V -> nil)
        bytes[118] = 0x90; bytes[119] = 0xD0; bytes[120] = 0x03; bytes[121] = 0x00
        // Current = 1,500,000 mA (1500 A > 1000 A -> nil)
        bytes[126] = 0x60; bytes[127] = 0xE3; bytes[128] = 0x16; bytes[129] = 0x00
        // T1 = 0x7FFF -> nil
        bytes[130] = 0xFF; bytes[131] = 0x7F
        // T2 = 0xFFFF (-1 -> -0.1C valid!)
        bytes[132] = 0xFF; bytes[133] = 0xFF
        // MOS = -900 (-90.0C < -50C -> nil)
        let neg900 = UInt16(bitPattern: Int16(-900))
        bytes[134] = UInt8(neg900 & 0xFF); bytes[135] = UInt8(neg900 >> 8)
        // SOC = 255 -> nil
        bytes[141] = 255
        bytes[299] = JKBMSProtocol.computeSum8(Array(bytes[0..<299]))

        let driver = JKBMSDriver()
        let obs = driver.ingestNotification(data: Data(bytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertNil(obs[0].batteryVoltageVolts)
        XCTAssertNil(obs[0].lineCurrentAmps)
        XCTAssertNil(obs[0].powerWatts)
        XCTAssertNil(obs[0].batteryPercent)
        XCTAssertNil(obs[0].controllerTempC)
        XCTAssertNil(obs[0].diagnostics["jk.temp1C"])
        XCTAssertEqual(obs[0].diagnostics["jk.temp2C"], "-0.1")
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 0)
        XCTAssertNil(driver.lastCellInfo?.averageCellVoltageVolts)
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = JKBMSCommandGuardPolicy()
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let req97 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req97Hex))

        // Allowed ONLY under .readOnlyTelemetry
        XCTAssertEqual(policy.validateOutbound(req96, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(req97, permission: .readOnlyTelemetry), .allowed)
        XCTAssertFalse(policy.validateOutbound(req96, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req96, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req97, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req97, permission: .explicitUserPairing).isAllowed)

        // Rejected under ALL 3 permissions: MOSFET writes (0x1D, 0x1E), balancer (0x1F), OVP write (0x04), bad CRC, non-zero payload, wrong header, wrong length
        let writeChargeSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1D04010000000000000000000000009C"))
        let writeDischargeSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1E04000000000000000000000000009C"))
        let writeBalancerSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1F04010000000000000000000000009E"))
        let writeCellOVP = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB040468100000000000000000000000FA"))
        let nonZeroLen96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB96040100000000000000000000000015"))
        let badCrc96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB96000000000000000000000000000011"))
        let wrongHeader = try XCTUnwrap(JKBMSProtocol.data(fromHex: "55AAEB9096000000000000000000000000000010"))
        let truncated = Data([0xAA, 0x55, 0x90, 0xEB, 0x96, 0x00])

        let forbidden = [writeChargeSwitch, writeDischargeSwitch, writeBalancerSwitch, writeCellOVP, nonZeroLen96, badCrc96, wrongHeader, truncated]
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndWhitelist() {
        let driver = JKBMSDriver(config: JKBMSConfig(whitelistedNameKeywords: ["CUSTOMJK"]))
        let boundID = UUID()

        // Unbound generic / unnamed FFE0 -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HC-08", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        // Cross-vendor excluded names -> 0 even if bound!
        let excludedNames = [
            "FARD-72680", "FD-84530", "YQ-FOC", "YUANQU-01", "YUNQU-02", "ControlDM",
            "ANT-BMS-20S", "ANT-BLE", "DALY-BMS", "DL-BMS-01", "JBD-SP24S",
            "LINGBO-FOC", "LBMC-072", "NINEBOT-GT2", "SEGWAY-P100", "MISCOOTER1234", "M365-PRO"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Restricted UART 6E400001* -> 0 even if bound and named JK-*
        let nus = BLEDiscoveredPeripheral(id: boundID, name: "JK-B2A24S20P", rssi: -40, advertisedServiceUUIDs: ["6e400001-b5a3-f393-e0a9-e50e24dcca9e"])
        XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)

        // Valid whitelisted names
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S20P", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JIKONG-BMS", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK_PB2A16S", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK-BD6A20S10P", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomJK-Pack", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)

        // Valid bound custom-renamed peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyBatteryPack", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"protocolVariant":"unknown_variant","pollIntervalMs":999999,"pollCellInfoOnTimer":false,"whitelistedNameKeywords":["  jk_custom ","","JK_CUSTOM"],"boundPeripheralName":"  MyJK  "}"#
        let decoded = try JSONDecoder().decode(JKBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolVariant, .auto)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertFalse(decoded.pollCellInfoOnTimer)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["JK_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyJK")

        let lowPoll = try JSONDecoder().decode(JKBMSConfig.self, from: Data(#"{"pollIntervalMs":10}"#.utf8))
        XCTAssertEqual(lowPoll.pollIntervalMs, 250)

        var profile = VehicleProfile(name: "JK Test", batteryPluginID: JKBMSDriver.pluginID)
        profile.pluginConfigs[JKBMSDriver.pluginID] = decoded.encodedData()
        let driver = JKBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertNil(driver.pollCommand(nowUptime: 1.0))

        // Corrupt config falls back safely
        XCTAssertNil(JKBMSConfig.decode(from: Data()))
        profile.pluginConfigs[JKBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 1000)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testJKBMSConfigAutoConnectDefaultsTrueAndPersistsFalse() throws {
        let legacyJSON = #"{"protocolVariant":"auto","pollIntervalMs":1000}"#
        let decodedLegacy = try JSONDecoder().decode(JKBMSConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        let driver = JKBMSDriver()
        XCTAssertTrue(driver.currentConfig.autoConnect)

        var profile = VehicleProfile(name: "JK AutoConnect False", batteryPluginID: JKBMSDriver.pluginID)
        profile.pluginConfigs[JKBMSDriver.pluginID] = JKBMSConfig(autoConnect: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertFalse(JKBMSConfig.decode(from: profile).autoConnect)
    }

    func testJKBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4A4B_424D_5330_3032)
        var acc = JKBMSFrameAccumulator()
        let driver = JKBMSDriver()
        let guardPolicy = JKBMSCommandGuardPolicy()
        let real24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let real32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(340) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                var bytes = [UInt8]([0x55, 0xAA, 0xEB, 0x90, UInt8(prng.nextInt(6))])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(310)))
                rawData = Data(bytes)
            } else if mode == 2 {
                let base = (i % 2 == 0) ? real24 : real32
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                var combined = [UInt8](real24) + [UInt8](real32)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                var body = prng.nextBytes(count: 299)
                body[0] = 0x55; body[1] = 0xAA; body[2] = 0xEB; body[3] = 0x90
                body[4] = UInt8((i % 3) + 1)
                body.append(JKBMSProtocol.computeSum8(body))
                rawData = Data([0x99] + body).dropFirst(1)
            }

            _ = JKBMSProtocol.verifyRequestChecksum(rawData)
            _ = JKBMSProtocol.verifyResponseChecksum(rawData)
            _ = JKBMSProtocol.parseFrame(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFE1", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = JKBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
