// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryDalyBMS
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

final class PluginBatteryDalyBMSTests: XCTestCase {
    // Verified request vectors
    private let req90Host40Hex = "A540900800000000000000007D"
    private let req90Host80Hex = "A58090080000000000000000BD"
    private let req98Host40Hex = "A5409808000000000000000085"
    private let reqModbusBulkHex = "D2030000003ED7B9"
    private let reqModbusPackHex = "D203002800039660"

    // Verified 0xA5 response vectors
    private let rsp90ChargeHex = "A50190080222022175AD035701"
    private let rsp90DischargeHex = "A5019008020001FF73D4026CF5"
    private let rsp90CurrentSentinelHex = "A501900802080208FFFF03E83B"
    private let rsp91CellExtremeHex = "A50191080D9D040D860B00008B"
    private let rsp92TempNormalHex = "A50192084801420200000000CD"
    private let rsp92TempSentinelHex = "A5019208FF0100020000000042"
    private let rsp93MOSHex = "A50193080201014A000060E0CF"
    private let rsp94CountsHex = "A50194081004000100008E00E5"
    private let rsp95Frame1Hex = "A5019508010D160D180D1B00B4"
    private let rsp95Frame2Hex = "A5019508020D20FFFFFFFF006E"
    private let rsp95EndSentinelHex = "A5019508FF0000000000000042"
    private let rsp96TempMultiHex = "A5019608014445004600000014"
    private let rsp97BalancingHex = "A5019708080400000000000051"
    private let rsp98FaultsHex = "A501980801000401000000004C"
    private let rsp98CleanHex = "A5019808000000000000000046"

    // Verified 0xD2 0x03 129-byte Modbus-RTU response vectors
    private let rspModbusDischargeHex = "D2037C0D160D170D180D190D1A0D1B0D1C0D1D0D1E0D1F0D200D210D220D230D240D250000000000000000000000000000000000000000000000000000000000000000004400450046004700000000000000000219743603110D250D160000000000000000000000000000000000000000000000000000000100000000000091AE"
    private let rspModbusChargeHex = "D2037C0D160D170D180D190D1A0D1B0D1C0D1D0D1E0D1F0D200D210D220D230D240D25000000000000000000000000000000000000000000000000000000000000000000440045004600470000000000000000022275AD03570D250D16000000000000000000000000000000000000000000000000000000000000000000000ED2"

    func testRequestsAutoDetectionAndLinkProfileContract() throws {
        let req90_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host40Hex))
        let req90_80 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let req98_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req98Host40Hex))
        let reqBulk = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))
        let reqPack = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusPackHex))

        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: 0x40), req90_40)
        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: 0x80), req90_80)
        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .faultFlags, hostAddress: 0x40), req98_40)
        XCTAssertEqual(DalyBMSProtocol.queryModbusBulk, reqBulk)
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0028, registerCount: 3), reqPack)
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(req90_40))
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(req90_80))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(reqBulk))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(reqPack))

        let driver = DalyBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.daly_bms")
        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [DalyBMSProtocol.notifyUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [DalyBMSProtocol.writeUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs.first, DalyBMSProtocol.writeUUIDString)
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(DalyBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(DalyBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertEqual(driver.initialHandshakeCommands(), [req90_80, reqBulk])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), req90_80)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), reqBulk)
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D63C3223A2", rssi: -55), uptime: 1.0))

        // Receiving a 0xA5 frame locks .auto polling to .classicA5
        let rsp90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        _ = driver.ingestNotification(data: rsp90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .classicA5)
        let pollA5 = try XCTUnwrap(driver.pollCommand(nowUptime: 4.0))
        XCTAssertEqual([UInt8](pollA5)[0], 0xA5)

        // Reset unlocks auto detection; receiving 0xD2 locks .auto polling to .modbusD2
        driver.resetSession()
        XCTAssertNil(driver.detectedProtocolVariant)
        XCTAssertNil(driver.lastPackStatus)
        let rspD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        _ = driver.ingestNotification(data: rspD2, characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbusD2)
        XCTAssertEqual(driver.initialHandshakeCommands(), [reqBulk])
        XCTAssertEqual(driver.pollCommand(nowUptime: 6.0), reqBulk)
    }

    func testDecodeClassicA5VectorsAndSentinels() throws {
        let driver = DalyBMSDriver()

        // 0x90 Charge (+12.5A wire -> -12.5A ERideKit)
        let charge90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90ChargeHex))
        let obsCharge = driver.ingestNotification(data: charge90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsCharge.count, 1)
        XCTAssertEqual(obsCharge[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsCharge[0].origin.pluginID, "battery.daly_bms")
        XCTAssertNil(obsCharge[0].powerEvidence)
        XCTAssertEqual(obsCharge[0].batteryVoltageVolts ?? 0, 54.6, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].powerWatts ?? 0, -682.5, accuracy: 0.1)
        XCTAssertEqual(obsCharge[0].batteryPercent ?? 0, 85.5, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].diagnostics["daly.acqVoltageV"], "54.5")
        XCTAssertEqual(obsCharge[0].diagnostics["daly.rawCurrentAmps"], "12.5")

        // 0x90 Discharge (-34.8A wire -> +34.8A ERideKit)
        let dsg90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let obsDsg = driver.ingestNotification(data: dsg90, characteristicUUID: "0000fff1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 51.2, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 34.8, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 1781.76, accuracy: 0.1)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)

        // 0x90 Current 0xFFFF sentinel
        let sentinel90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90CurrentSentinelHex))
        if case .a5PackStatus(let packSentinel) = DalyBMSProtocol.parseFrame(sentinel90) {
            XCTAssertEqual(packSentinel.packVoltageVolts ?? 0, 52.0, accuracy: 0.01)
            XCTAssertNil(packSentinel.rawCurrentAmps)
            XCTAssertNil(packSentinel.dischargeCurrentAmps)
            XCTAssertNil(packSentinel.dischargePowerWatts)
            XCTAssertEqual(packSentinel.socPercent ?? 0, 100.0, accuracy: 0.01)
        } else {
            XCTFail("Expected a5PackStatus")
        }

        // 0x91 Max/Min Cell, 0x92 Normal + Sentinel Temps, 0x93 MOS, 0x94 Counts
        let obs91 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp91CellExtremeHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obs91.count, 1)
        XCTAssertEqual(driver.lastCellExtreme?.maxCellVoltageVolts ?? 0, 3.485, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellExtreme?.maxCellIndex, 4)
        XCTAssertEqual(driver.lastCellExtreme?.minCellVoltageVolts ?? 0, 3.462, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellExtreme?.minCellIndex, 11)
        XCTAssertEqual(driver.lastCellExtreme?.deltaCellMv ?? 0, 23.0, accuracy: 0.1)

        let obs92 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp92TempNormalHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.0)
        XCTAssertEqual(obs92[0].controllerTempC ?? 0, 32.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastTempExtreme?.minTempC ?? 0, 26.0, accuracy: 0.01)
        if case .a5TempExtreme(let sentTemp) = DalyBMSProtocol.parseFrame(try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp92TempSentinelHex))) {
            XCTAssertNil(sentTemp.maxTempC)
            XCTAssertNil(sentTemp.minTempC)
        } else {
            XCTFail("Expected a5TempExtreme")
        }

        let obs93 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp93MOSHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs93[0].diagnostics["daly.bmsState"], "2")
        XCTAssertEqual(obs93[0].diagnostics["daly.chargingMOSFET"], "1")
        XCTAssertEqual(obs93[0].diagnostics["daly.dischargingMOSFET"], "1")
        XCTAssertEqual(obs93[0].diagnostics["daly.remainingAh"], "24.800")

        let obs94 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp94CountsHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 6.0)
        XCTAssertEqual(obs94[0].diagnostics["daly.activeCells"], "16")
        XCTAssertEqual(obs94[0].diagnostics["daly.cycles"], "142")
        XCTAssertEqual(obs94[0].diagnostics["daly.loadConnected"], "1")

        // 0x95 Multi-frame cells + 0xFF sentinel + 0x96 multi-frame temps + 0x97 balancing + 0x98 faults
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95Frame1Hex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.0)
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95Frame2Hex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.1)
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95EndSentinelHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.2)
        XCTAssertEqual(driver.cachedCellVoltagesVolts.count, 4)
        XCTAssertEqual(driver.cachedCellVoltagesVolts[0], 3.350, accuracy: 0.001)
        XCTAssertEqual(driver.cachedCellVoltagesVolts[3], 3.360, accuracy: 0.001)

        let obs96 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp96TempMultiHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 8.0)
        XCTAssertEqual(obs96[0].diagnostics["daly.temp1C"], "28")
        XCTAssertEqual(obs96[0].diagnostics["daly.temp2C"], "29")
        XCTAssertNil(obs96[0].diagnostics["daly.temp3C"])
        XCTAssertEqual(obs96[0].diagnostics["daly.temp4C"], "30")

        let obs97 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp97BalancingHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 9.0)
        XCTAssertEqual(obs97[0].diagnostics["daly.balancingActiveCount"], "2")
        XCTAssertEqual(driver.lastBalancing?.activeCellIndices, [4, 11])

        let obs98 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp98FaultsHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obs98[0].diagnostics["daly.errors"], "0x0100040100000000")
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Cell OVP L1"))
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Discharge OCP L1"))
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Cell Diff High"))

        // Merged SessionState continuity check: secondary 0x98 observation MUST still retain 0x90 pack V/I/SOC and 0x92 temp!
        XCTAssertEqual(obs98[0].batteryVoltageVolts ?? 0, 51.2, accuracy: 0.01)
        XCTAssertEqual(obs98[0].lineCurrentAmps ?? 0, 34.8, accuracy: 0.01)
        XCTAssertEqual(obs98[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)
        XCTAssertEqual(obs98[0].controllerTempC ?? 0, 32.0, accuracy: 0.01)

        // Clean 0x98 clears errorSummary
        let obs98Clean = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp98CleanHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obs98Clean[0].diagnostics["daly.errors"], "0x0000000000000000")
        XCTAssertNil(obs98Clean[0].diagnostics["daly.errorSummary"])

        // Unrelated characteristic UUID ignored
        XCTAssertTrue(driver.ingestNotification(data: dsg90, characteristicUUID: "FFF2", timestamp: Date(), uptime: 12.0).isEmpty)

        // invertCurrentPolarity flips sign cleanly
        var profile = VehicleProfile(name: "Daly Inverted", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = DalyBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        let obsInverted = driver.ingestNotification(data: dsg90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obsInverted[0].lineCurrentAmps ?? 0, -34.8, accuracy: 0.01)
        XCTAssertEqual(obsInverted[0].powerWatts ?? 0, -1781.76, accuracy: 0.1)
    }

    func testDecodeModbusD2VectorsBadChecksumsAndVariantFilter() throws {
        let d2Discharge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        let d2Charge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusChargeHex))
        let a5Discharge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))

        let driver = DalyBMSDriver()
        let obsDsg = driver.ingestNotification(data: d2Discharge, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 53.7, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 25.0, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 1342.5, accuracy: 0.1)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 78.5, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].controllerTempC ?? 0, 31.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastModbusReading?.cells.count, 16)
        XCTAssertEqual(driver.lastModbusReading?.maxCellVoltageVolts ?? 0, 3.365, accuracy: 0.001)
        XCTAssertEqual(driver.lastModbusReading?.minCellVoltageVolts ?? 0, 3.350, accuracy: 0.001)
        XCTAssertEqual(driver.lastModbusReading?.deltaCellMv ?? 0, 15.0, accuracy: 0.1)

        let obsChg = driver.ingestNotification(data: d2Charge, characteristicUUID: "FFF1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsChg.count, 1)
        XCTAssertEqual(obsChg[0].batteryVoltageVolts ?? 0, 54.6, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].powerWatts ?? 0, -682.5, accuracy: 0.1)
        XCTAssertEqual(obsChg[0].batteryPercent ?? 0, 85.5, accuracy: 0.01)

        // Bad sum8 on 0xA5 and bad CRC-16 on 0xD2 rejected
        var badA5 = [UInt8](a5Discharge)
        badA5[12] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(badA5), characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)

        var badD2 = [UInt8](d2Discharge)
        badD2[badD2.count - 1] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(badD2), characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 2)

        // Strict variant filtering
        XCTAssertNil(DalyBMSProtocol.parseFrame(a5Discharge, variant: .modbusD2))
        XCTAssertNil(DalyBMSProtocol.parseFrame(d2Discharge, variant: .classicA5))
    }

    func testMTU20ByteFragmentationConcatenationEchoAndGarbageResync() throws {
        let a5_90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let a5_93 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp93MOSHex))
        let d2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusChargeHex))
        let echoA5_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host40Hex))
        let echoA5_80 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let echoD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))

        var stream: [UInt8] = [0x00, 0xFF, 0x12, 0xA5, 0x01, 0x90, 0x08] // false 0xA5 header + garbage
        stream.append(contentsOf: [UInt8](echoA5_40)) // echoed 0x40 request skipped
        stream.append(contentsOf: [UInt8](a5_90))     // back-to-back 13B frame 1
        stream.append(contentsOf: [UInt8](a5_93))     // back-to-back 13B frame 2
        stream.append(contentsOf: [UInt8](echoA5_80)) // echoed 0x80 request skipped
        stream.append(contentsOf: [UInt8](echoD2))    // echoed 8B D2 request skipped
        stream.append(contentsOf: [0xD2, 0x03, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00, 0x00]) // bad CRC D2 resyncs by 1 byte
        stream.append(contentsOf: [UInt8](d2))        // 129B Modbus frame split across 20B MTUs

        var acc = DalyBMSFrameAccumulator()
        var out: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            out.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(out, [a5_90, a5_93, d2])
        XCTAssertEqual(acc.validFrames, 3)
    }

    func testFragmentedEchoedModbusRequestsAbove0100ProduceZeroChecksumErrors() throws {
        // startRegister = 0x0200, registerCount = 2 -> D2 03 02 00 00 02 D6 10 (byteCount-alias 0x02 -> expectedLen 7)
        let req0200 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: "D20302000002D610"))
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0200, registerCount: 2), req0200)

        // startRegister = 0x0100, registerCount = 1 -> D2 03 01 00 00 01 96 55 (odd byteCount-alias 0x01)
        let req0100 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: "D203010000019655"))
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0100, registerCount: 1), req0100)

        var acc = DalyBMSFrameAccumulator()

        // Split 7B + 1B for 0x0200 echoed request
        let out0200a = acc.feed(req0200.prefix(7))
        let out0200b = acc.feed(req0200.dropFirst(7))
        XCTAssertTrue(out0200a.isEmpty)
        XCTAssertTrue(out0200b.isEmpty)
        XCTAssertEqual(acc.checksumErrors, 0)

        // Split 5B + 3B for 0x0100 echoed request
        let out0100a = acc.feed(req0100.prefix(5))
        let out0100b = acc.feed(req0100.dropFirst(5))
        XCTAssertTrue(out0100a.isEmpty)
        XCTAssertTrue(out0100b.isEmpty)
        XCTAssertEqual(acc.checksumErrors, 0)

        // Genuine 7-byte 1-register Modbus response still emits immediately at 7 bytes
        let rspBody: [UInt8] = [0xD2, 0x03, 0x02, 0x0D, 0x16]
        let rspCRC = DalyBMSProtocol.crc16Modbus(rspBody)
        let rsp7B = Data(rspBody + [UInt8(rspCRC & 0xFF), UInt8(rspCRC >> 8)])
        XCTAssertEqual(acc.feed(rsp7B), [rsp7B])
        XCTAssertEqual(acc.checksumErrors, 0)
        XCTAssertEqual(acc.validFrames, 1)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let reqA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let slicedReqA5 = (Data([0xAA, 0xBB]) + reqA5).dropFirst(2)
        XCTAssertNotEqual(slicedReqA5.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(slicedReqA5))
        XCTAssertTrue(DalyBMSProtocol.verifyA5Checksum(slicedReqA5))

        let reqD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))
        let slicedReqD2 = (Data([0x11, 0x22, 0x33]) + reqD2).dropFirst(3)
        XCTAssertNotEqual(slicedReqD2.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(slicedReqD2))

        let policy = DalyBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedReqA5, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(slicedReqD2, permission: .readOnlyTelemetry), .allowed)

        let rspA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let slicedRspA5 = (Data([0xDE, 0xAD]) + rspA5).dropFirst(2)
        XCTAssertNotEqual(slicedRspA5.startIndex, 0)
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(slicedRspA5))

        let rspD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        let slicedRspD2 = (Data([0xBE, 0xEF, 0x42]) + rspD2).dropFirst(3)
        XCTAssertNotEqual(slicedRspD2.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbusResponse(slicedRspD2))
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(slicedRspD2))

        var acc = DalyBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedRspA5), [rspA5])
        XCTAssertEqual(acc.feed(slicedRspD2), [rspD2])

        let driver = DalyBMSDriver()
        let obs = driver.ingestNotification(data: slicedRspA5, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(DalyBMSConfig(
            autoConnect: false,
            protocolVariant: .modbusD2,
            hostAddress: 0x40,
            pollIntervalMs: 500,
            pollExtendedFrames: false,
            invertCurrentPolarity: true
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(DalyBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolVariant, .modbusD2)
        XCTAssertEqual(decodedCfg.hostAddress, 0x40)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 500)
        XCTAssertFalse(decodedCfg.pollExtendedFrames)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = DalyBMSCommandGuardPolicy()
        var allowedRequests: [Data] = DalyReadOnlyCommand.allCases.flatMap { cmd in
            [
                DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x40),
                DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x80)
            ]
        }
        allowedRequests.append(DalyBMSProtocol.queryModbusBulk)
        allowedRequests.append(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0028, registerCount: 3))

        for req in allowedRequests {
            XCTAssertEqual(policy.validateOutbound(req, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .explicitUserPairing).isAllowed)
        }

        let forbiddenHexes = [
            "A540D9080000000000000000C6", // 0xD9 discharge MOS write
            "A540DA080100000000000000C8", // 0xDA charge MOS write
            "A5402108030000000000000011", // 0x21 SOC/param write
            "A54050080E000000000000004B", // 0x50 OVP/UVP write
            "A540D8080000000000000000C5", // 0xD8 reset
            "A540900801000000000000007E", // 0x90 non-zero payload
            "A501900800000000000000003E", // 0x01 slave addr instead of host 0x40/0x80
            "A5409008000000000000000082", // bad sum8
            "D20600A500014B8A",           // Modbus 0x06 write single
            "D20600A600007A4A",           // Modbus 0x06 write single
            "D21000A50001020001F650",     // Modbus 0x10 write multiple
            "D2030000003ED746",           // Modbus bad CRC
            "D2030000000045A9",           // Modbus qty == 0
            "A54090",                     // truncated A5
            "D2030000"                    // truncated D2
        ]
        var forbidden = try forbiddenHexes.map { try XCTUnwrap(DalyBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndMACSafety() {
        let driver = DalyBMSDriver(config: DalyBMSConfig(whitelistedNameKeywords: ["CUSTOMDALY"]))
        let boundID = UUID()

        // Ensure BLELinkProfile.excludedNameKeywords does NOT contain bare "LB" or "FD" (substring collision safety)
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("LB"))
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("FD"))

        // Unbound generic FFF0 -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        // FFE0 / FF00 without FFF0 -> 0 even for DL-*
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: boundID), 0)

        // Restricted 6E400001* -> 0 even when bound and named DL-*
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -40, advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]), boundPeripheralID: boundID), 0)

        // Lingbo + other cross-vendor names -> 0 even if bound on FFF0!
        let excludedNames = [
            "LB", "LB-72182", "LB72182", "LB_01", "LINGBO", "LBMC-072", "X260", "凌博控制器",
            "JK-B2A8S20P", "JIKONG", "JK_BMS",
            "ANT-BMS", "ANT_20S", "ANTBMS",
            "FARD-72680", "FARDRIVER", "FD-84530", "FD_01", "FD", "YQ-FOC", "YUANQU", "YUNQU", "ControlDM",
            "JBD-SP17S", "XIAOXIANG-BMS",
            "NINEBOT-GT2", "NB-123", "SEGWAY-P100", "MISCOOTER", "M365-PRO",
            "OPENCAN-01", "SLCAN-BRIDGE", "GVRET"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFF0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Valid Daly names including "DLBMS" and "DL-40D6FD3223A2" (hex FD inside MAC!) -> 90 on FFF0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DLBMS", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D6FD3223A2", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DL_16S", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DALYBMS", rssi: -45, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DALY-BMS-01", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomDaly", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)

        // Bound custom peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyPack", rssi: -45, advertisedServiceUUIDs: ["FFF0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"protocolVariant":"unknown","hostAddress":99,"pollIntervalMs":999999,"pollExtendedFrames":false,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  dl_custom ","","DL_CUSTOM"],"boundPeripheralName":"  MyDaly  "}"#
        let decoded = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolVariant, .auto)
        XCTAssertEqual(decoded.hostAddress, 0x80)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertFalse(decoded.pollExtendedFrames)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["DL_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyDaly")

        let lowPollAndHost40 = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(#"{"pollIntervalMs":10,"hostAddress":64}"#.utf8))
        XCTAssertEqual(lowPollAndHost40.pollIntervalMs, 250)
        XCTAssertEqual(lowPollAndHost40.hostAddress, 0x40)

        var profile = VehicleProfile(name: "Daly Test", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = decoded.encodedData()
        let driver = DalyBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        // Corrupt config falls back safely
        XCTAssertNil(DalyBMSConfig.decode(from: Data()))
        profile.pluginConfigs[DalyBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 1000)
        XCTAssertEqual(driver.currentConfig.hostAddress, 0x80)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testDalyBMSConfigAutoConnectDefaultsTrueAndPersistsFalse() throws {
        let legacyJSON = #"{"protocolVariant":"auto","pollIntervalMs":1000}"#
        let decodedLegacy = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        let driver = DalyBMSDriver()
        XCTAssertTrue(driver.currentConfig.autoConnect)

        var profile = VehicleProfile(name: "Daly AutoConnect False", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = DalyBMSConfig(autoConnect: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertFalse(DalyBMSConfig.decode(from: profile).autoConnect)
    }

    func testDalyBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4441_4C59_424D_5301)
        var acc = DalyBMSFrameAccumulator()
        let driver = DalyBMSDriver()
        let guardPolicy = DalyBMSCommandGuardPolicy()
        let realA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let realD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Random byte noise with non-zero Data slice offset
                let bytes = prng.nextBytes(count: prng.nextInt(200) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Random 0xA5 or 0xD2 0x03 header with arbitrary length & payload
                var bytes: [UInt8] = (i % 2 == 0)
                    ? [0xA5, 0x01, UInt8(0x90 + prng.nextInt(9)), 0x08]
                    : [0xD2, 0x03, UInt8(prng.nextInt(256))]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(140)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated valid frames with trailing garbage
                let base = (i % 2 == 0) ? realA5 : realD2
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Mutated concatenated 0xA5 + 0xD2 frames sliced at non-zero startIndex
                var combined = [UInt8](realA5) + [UInt8](realD2)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Valid checksum/CRC 0xA5 or 0xD2 frame with fuzzed payload bytes
                if i % 2 == 0 {
                    var body: [UInt8] = [0xA5, 0x01, UInt8(0x90 + prng.nextInt(9)), 0x08]
                    body.append(contentsOf: prng.nextBytes(count: 8))
                    body.append(DalyBMSProtocol.computeSum8(body))
                    rawData = Data([0x77] + body).dropFirst(1)
                } else {
                    let regCount = 1 + prng.nextInt(62)
                    var body: [UInt8] = [0xD2, 0x03, UInt8(regCount * 2)]
                    body.append(contentsOf: prng.nextBytes(count: regCount * 2))
                    let crc = DalyBMSProtocol.crc16Modbus(body)
                    let frame = body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
                    rawData = Data([0x88] + frame).dropFirst(1)
                }
            }

            _ = DalyBMSProtocol.verifyA5ReadRequest(rawData)
            _ = DalyBMSProtocol.verifyModbusReadRequest(rawData)
            _ = DalyBMSProtocol.verifyModbusResponse(rawData)
            _ = DalyBMSProtocol.parseFrame(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFF1", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = DalyBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
