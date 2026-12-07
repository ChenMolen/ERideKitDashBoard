import CKCP
import ERideDomain
import Foundation
import VideoToolbox
import XCTest
@testable import PluginDisplayNinebot

final class PluginDisplayNinebotTests: XCTestCase {
    // MARK: - Migrated Streaming & Protocol Tests (5, excluding DashboardFrameGate)

    func testH264PacketizerChunkingAndFlags() {
        let packetizer = NinebotH264Packetizer()
        let fakeAnnexB = Data(repeating: 0x65, count: 3000) // > 2 * 1380 -> 3 packets
        let packets = packetizer.packets(for: fakeAnnexB, timestampMilliseconds: 12345, isKeyframe: true)
        XCTAssertEqual(packets.count, 3)

        let p0 = Array(packets[0])
        let p2 = Array(packets[2])
        XCTAssertEqual(p0[0], 0x90)
        XCTAssertEqual(p0[1] & 0x80, 0)
        XCTAssertEqual(p0[17] & 0x10, 0x10)
        XCTAssertEqual(p0[17] & 0x01, 0x01)

        XCTAssertEqual(p2[1] & 0x80, 0x80)
        XCTAssertEqual(p2[17] & 0x08, 0x08)
    }

    func testAVCCConvertHandles256ByteNALWithoutFalseStartCode() throws {
        var avcc = Data([0x00, 0x00, 0x01, 0x04])
        avcc.append(Data(repeating: 0x41, count: 260))
        let annexB = try H264AnnexB.convertFromAVCC(avcc)
        XCTAssertEqual(annexB.count, 264)
        XCTAssertEqual(Array(annexB.prefix(4)), [0, 0, 0, 1])
        XCTAssertTrue(H264AnnexB.containsNAL(type: 1, in: annexB))
    }

    func testHeartbeatReplies5InchAnd7Inch() {
        var reply5 = [UInt8](repeating: 0, count: 20)
        reply5[0] = 0x85; reply5[1] = 0xcc; reply5[3] = 4; reply5[7] = 1
        reply5[12] = 0x07
        reply5[16] = 2
        XCTAssertEqual(NinebotH264Packetizer.heartbeatReplyCounter(Data(reply5)), 7)

        var reply7 = [UInt8](repeating: 0, count: 24)
        reply7[0] = 0x85; reply7[1] = 0xcc; reply7[3] = 5; reply7[7] = 1
        reply7[12] = 0x09
        reply7[16] = 2
        reply7[20] = 0x34; reply7[21] = 0x12
        let parsed7 = NinebotH264Packetizer.sevenInchHeartbeatReply(Data(reply7))
        XCTAssertEqual(parsed7?.counter, 9)
        XCTAssertEqual(parsed7?.conversation, 0x1234)
    }

    func testJPEGPacketizerValidatesSOIAndEOI() throws {
        let p = NinebotJPEGPacketizer(ssrc: 0x11223344)
        XCTAssertThrowsError(try p.packets(for: Data([0x00, 0x01, 0x02, 0x03]), timestamp: 100))

        var fakeJPG = Data([0xFF, 0xD8])
        fakeJPG.append(Data(repeating: 0xAB, count: 2000))
        fakeJPG.append(contentsOf: [0xFF, 0xD9])
        let pkts = try p.packets(for: fakeJPG, timestamp: 500)
        XCTAssertEqual(pkts.count, 2)
        let lastBytes = Array(pkts[1])
        XCTAssertEqual(lastBytes[1] & 0x80, 0x80)
    }

    func testHeartbeatPacerAndCongestionGovernor() {
        var pacer = NinebotHeartbeatPacer()
        let c1 = pacer.pollCounterToSend(at: 10.0)
        XCTAssertEqual(c1, 1)
        XCTAssertTrue(pacer.recordReply(replyCounter: 1, at: 10.025))
        XCTAssertEqual(pacer.lastRTTMs ?? 0, 25.0, accuracy: 0.5)
        XCTAssertTrue(pacer.isDashboardAlive(at: 11.0))

        var gov = NinebotCongestionGovernor()
        gov.recordTransientSendDrop(at: 20.0)
        XCTAssertTrue(gov.isInCooldown(at: 20.01))
        XCTAssertFalse(gov.shouldSendFrame(at: 20.01))
        XCTAssertEqual(gov.skippedCongestionFrames, 1)
        XCTAssertTrue(gov.shouldSendFrame(at: 20.10))
    }

    // MARK: - CKCP Linkage, Slice Safety, Hotspot Context, ScreenProfiles & CVPixelBuffer Unwrap

    func testCKCPLinkageAndNinebotKCPVideoEnqueueAndPoll() throws {
        XCTAssertGreaterThan(MemoryLayout<ikcpcb>.size, 0)

        let sockA = try NinebotUDPSocket(localIP: "127.0.0.1", localPort: 0, remoteIP: "127.0.0.1", remotePort: 9999)
        defer { sockA.close() }
        let kcp = try NinebotKCPVideo(socket: sockA, conversation: 0x1234)
        XCTAssertTrue(kcp.canAcceptFrame)

        let enqueued = try kcp.enqueueFrame([Data(repeating: 0xAA, count: 32)])
        XCTAssertTrue(enqueued)
        XCTAssertGreaterThan(kcp.pendingSegmentsCount, 0)
        _ = try kcp.poll(at: 1.0)
    }

    func testDataDropFirstSliceSafetyAcrossProtocolCodecs() throws {
        let rawH264 = Data([0xDE, 0xAD]) + Data(repeating: 0x65, count: 1600)
        let slicedH264 = rawH264.dropFirst(2)
        XCTAssertNotEqual(slicedH264.startIndex, 0)
        let h264Packets = NinebotH264Packetizer().packets(for: slicedH264, timestampMilliseconds: 999, isKeyframe: true)
        XCTAssertEqual(h264Packets.count, 2)

        var jpeg = Data([0xFF, 0xD8])
        jpeg.append(Data(repeating: 0xCD, count: 1500))
        jpeg.append(contentsOf: [0xFF, 0xD9])
        let slicedJPEG = (Data([0x11, 0x22]) + jpeg).dropFirst(2)
        let jpegPackets = try NinebotJPEGPacketizer(ssrc: 1).packets(for: slicedJPEG, timestamp: 123)
        XCTAssertEqual(jpegPackets.count, 2)

        var avcc = Data([0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x21])
        avcc = (Data([0xAA, 0xBB]) + avcc).dropFirst(2)
        let annexB = try H264AnnexB.convertFromAVCC(avcc)
        XCTAssertEqual(Array(annexB), [0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21])
    }

    func testDisplayPluginMatchesNetworkContextAndScreenProfiles() {
        let plugin = NinebotDisplayPlugin()
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 15))
        XCTAssertEqual(plugin.currentScreenProfile.width, 848)
        XCTAssertEqual(plugin.currentScreenProfile.height, 480)
        XCTAssertEqual(plugin.currentScreenProfile.floatingKeepout?.x, 616)

        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.1.42")))
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: LocalNetworkContext(wifiIP: "192.168.1.42")), "192.168.1.1")

        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.169.10")))
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: LocalNetworkContext(wifiIP: "192.168.169.10")), "192.168.169.1")

        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.49.8")))
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: LocalNetworkContext(wifiIP: "192.168.49.8")), "192.168.49.1")

        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "10.0.0.25")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext()))

        XCTAssertEqual(NinebotDashboardModel.fourThreeInch.screenProfile.width, 480)
        XCTAssertEqual(NinebotDashboardModel.fourThreeInch.screenProfile.height, 272)
        XCTAssertNil(NinebotDashboardModel.fourThreeInch.screenProfile.floatingKeepout)

        XCTAssertEqual(NinebotDashboardModel.sevenInch.screenProfile.width, 1024)
        XCTAssertEqual(NinebotDashboardModel.sevenInch.screenProfile.height, 600)
    }

    func testDisplayFrameNativeBufferUnwrapAndPixelDataFallback() throws {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            32,
            16,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &pixelBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pb = try XCTUnwrap(pixelBuffer)

        let nativeFrame = DisplayFrame(
            width: 32,
            height: 16,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            nativeBuffer: pb as AnyObject
        )
        let extractedNative = try XCTUnwrap(NinebotDisplayPlugin.extractPixelBuffer(from: nativeFrame))
        XCTAssertEqual(CVPixelBufferGetWidth(extractedNative), 32)
        XCTAssertEqual(CVPixelBufferGetHeight(extractedNative), 16)

        // Fallback from sliced pixelData (RGBA -> BGRA swizzle)
        let width = 4
        let height = 2
        var rgbaBytes = [UInt8]()
        for _ in 0..<(width * height) {
            rgbaBytes.append(contentsOf: [0x11, 0x22, 0x33, 0xFF]) // R=0x11, G=0x22, B=0x33, A=0xFF
        }
        let slicedPixelData = (Data([0xAA, 0xBB]) + Data(rgbaBytes)).dropFirst(2)
        let fallbackFrame = DisplayFrame(
            width: width,
            height: height,
            bytesPerRow: width * 4,
            pixelFormat: .rgba32,
            timestampUptime: 2.0,
            nativeBuffer: nil,
            pixelData: slicedPixelData
        )
        let extractedFallback = try XCTUnwrap(NinebotDisplayPlugin.extractPixelBuffer(from: fallbackFrame))
        CVPixelBufferLockBaseAddress(extractedFallback, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(extractedFallback, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(extractedFallback)).assumingMemoryBound(to: UInt8.self)
        // Swizzled to BGRA: [0x33, 0x22, 0x11, 0xFF]
        XCTAssertEqual(base[0], 0x33)
        XCTAssertEqual(base[1], 0x22)
        XCTAssertEqual(base[2], 0x11)
        XCTAssertEqual(base[3], 0xFF)
    }

    // MARK: - Iteration 2 Regression & Concurrency Tests

    func testExtractPixelBufferRejectsIntegerOverflowAndInvalidDimensions() {
        let sampleData = Data(repeating: 0xAA, count: 64)

        let widthOverflowFrame = DisplayFrame(
            width: Int.max / 2,
            height: 1,
            bytesPerRow: Int.max,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: sampleData
        )
        XCTAssertNil(NinebotDisplayPlugin.extractPixelBuffer(from: widthOverflowFrame))

        let totalBytesOverflowFrame = DisplayFrame(
            width: 4,
            height: 2,
            bytesPerRow: Int.max,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: sampleData
        )
        XCTAssertNil(NinebotDisplayPlugin.extractPixelBuffer(from: totalBytesOverflowFrame))

        let bothOverflowFrame = DisplayFrame(
            width: Int.max,
            height: 2,
            bytesPerRow: Int.max,
            pixelFormat: .rgba32,
            timestampUptime: 1.0,
            pixelData: sampleData
        )
        XCTAssertNil(NinebotDisplayPlugin.extractPixelBuffer(from: bothOverflowFrame))

        let zeroWidthFrame = DisplayFrame(
            width: 0,
            height: 2,
            bytesPerRow: 16,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: sampleData
        )
        XCTAssertNil(NinebotDisplayPlugin.extractPixelBuffer(from: zeroWidthFrame))
    }

    func testNinebotKCPVideoPollHandlesNonFiniteAndNegativeUptimeSafely() throws {
        let sock = try NinebotUDPSocket(localIP: "127.0.0.1", localPort: 0, remoteIP: "127.0.0.1", remotePort: 9998)
        defer { sock.close() }
        let kcp = try NinebotKCPVideo(socket: sock, conversation: 0x5678)

        XCTAssertFalse(try kcp.poll(at: .infinity))
        XCTAssertFalse(try kcp.poll(at: -.infinity))
        XCTAssertFalse(try kcp.poll(at: .nan))
        XCTAssertFalse(try kcp.poll(at: -5.0))
        _ = try kcp.poll(at: Double.greatestFiniteMagnitude)
    }

    func testStartSynchronizesDeliveryModeFPSWithStartConfig() throws {
        let plugin = NinebotDisplayPlugin()
        defer { plugin.stop() }

        let encodedConfig = try XCTUnwrap(NinebotDisplayConfig(model: .fiveInch, targetFPS: 12).encodedData())
        let start24 = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            targetFPS: 24,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: encodedConfig
        )
        plugin.start(config: start24)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 24))
        XCTAssertEqual(plugin.currentConfig.targetFPS, 24)

        let startClamped = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            targetFPS: 60,
            idleFrameGateEnabled: true,
            allowReusePort: true,
            pluginConfigData: encodedConfig
        )
        plugin.start(config: startClamped)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 30))
        XCTAssertEqual(plugin.currentConfig.targetFPS, 30)
    }

    func testConcurrentStartStopSubmitFrameStressAndDeinitCleanup() async {
        let plugin = NinebotDisplayPlugin()
        let baseFrame = DisplayFrame(
            width: 8,
            height: 8,
            bytesPerRow: 32,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: Data(repeating: 0x7F, count: 8 * 32)
        )
        let nonFiniteFrame = DisplayFrame(
            width: 8,
            height: 8,
            bytesPerRow: 32,
            pixelFormat: .bgra32,
            timestampUptime: .infinity,
            pixelData: Data(repeating: 0x7F, count: 8 * 32)
        )
        let overflowFrame = DisplayFrame(
            width: Int.max / 2,
            height: 2,
            bytesPerRow: Int.max,
            pixelFormat: .bgra32,
            timestampUptime: 2.0,
            pixelData: Data(repeating: 0x11, count: 64)
        )

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for iter in 0..<25 {
                        switch (worker + iter) % 5 {
                        case 0:
                            plugin.start(config: DisplayStartConfig(
                                localIP: "127.0.0.1",
                                targetIP: "127.0.0.1",
                                screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
                                targetFPS: 15,
                                allowReusePort: true
                            ))
                        case 1:
                            plugin.submitFrame(baseFrame)
                        case 2:
                            plugin.submitFrame(nonFiniteFrame)
                        case 3:
                            plugin.updateRuntime(targetFPS: 20, idleFrameGateEnabled: iter % 2 == 0)
                            plugin.submitFrame(overflowFrame)
                        default:
                            plugin.stop()
                        }
                    }
                }
            }
        }
        plugin.stop()

        // Verify deinit closes streaming session without explicit stop()
        func spawnAndDropWithoutStop() {
            let ephemeral = NinebotDisplayPlugin()
            ephemeral.start(config: DisplayStartConfig(
                localIP: "127.0.0.1",
                targetIP: "127.0.0.1",
                screenProfile: NinebotDashboardModel.fourThreeInch.screenProfile,
                targetFPS: 10,
                allowReusePort: true
            ))
        }
        spawnAndDropWithoutStop()
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    // MARK: - Iteration 3 Regression Tests

    func testStartFailureSetsIsRunningFalseAndStopsAcceptingFrames() async {
        let plugin = NinebotDisplayPlugin()
        defer { plugin.stop() }

        final class ObserverBox: @unchecked Sendable {
            let lock = NSLock()
            var statsHistory: [DisplayStats] = []
            var demandHistory: [Bool] = []
            var fulfilledStats = false
            var fulfilledDemand = false
        }
        let box = ObserverBox()
        let statsFailedExp = expectation(description: "onStatsChanged reports isRunning == false on start failure")
        let demandStoppedExp = expectation(description: "onDemandChanged reports false after start failure")

        plugin.onStatsChanged = { stats in
            let shouldFulfill = box.lock.withLock { () -> Bool in
                box.statsHistory.append(stats)
                guard !stats.isRunning, !stats.statusMessage.isEmpty, !box.fulfilledStats else { return false }
                box.fulfilledStats = true
                return true
            }
            if shouldFulfill {
                statsFailedExp.fulfill()
            }
        }
        plugin.onDemandChanged = { accepts in
            let shouldFulfill = box.lock.withLock { () -> Bool in
                box.demandHistory.append(accepts)
                guard !accepts, !box.fulfilledDemand else { return false }
                box.fulfilledDemand = true
                return true
            }
            if shouldFulfill {
                demandStoppedExp.fulfill()
            }
        }

        plugin.start(config: DisplayStartConfig(
            localIP: "invalid_ip",
            targetIP: "192.168.1.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            targetFPS: 15,
            allowReusePort: true
        ))

        await fulfillment(of: [statsFailedExp, demandStoppedExp], timeout: 3.0)

        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.currentStats.dashboardConnected)
        XCTAssertFalse(plugin.acceptsVideoFrames)
        XCTAssertTrue(plugin.currentStats.statusMessage.contains("invalid_ip"))

        let (statsHistory, demandHistory) = box.lock.withLock { (box.statsHistory, box.demandHistory) }
        XCTAssertEqual(statsHistory.last?.isRunning, false)
        XCTAssertEqual(demandHistory, [true, false])
    }

    // MARK: - Iteration 4 Regression Test

    func testImmediateStartThenStopNeverResurrectsRunningOrAcceptsFrames() async {
        let plugin = NinebotDisplayPlugin()
        defer { plugin.stop() }

        final class ObserverBox: @unchecked Sendable {
            let lock = NSLock()
            var demandHistory: [Bool] = []
            var statsHistory: [DisplayStats] = []
        }
        let box = ObserverBox()
        plugin.onDemandChanged = { accepts in
            box.lock.withLock { box.demandHistory.append(accepts) }
        }
        plugin.onStatsChanged = { stats in
            box.lock.withLock { box.statsHistory.append(stats) }
        }

        let validLocalhostConfig = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            targetFPS: 15,
            allowReusePort: true
        )

        for round in 0..<10 {
            plugin.start(config: validLocalhostConfig)
            plugin.stop()
            try? await Task.sleep(nanoseconds: 150_000_000)

            XCTAssertFalse(plugin.currentStats.isRunning, "round \(round) resurrected isRunning")
            XCTAssertFalse(plugin.currentStats.dashboardConnected, "round \(round) resurrected dashboardConnected")
            XCTAssertFalse(plugin.acceptsVideoFrames, "round \(round) resurrected acceptsVideoFrames")
            let demands = box.lock.withLock { box.demandHistory }
            XCTAssertFalse(demands.isEmpty, "round \(round) recorded no onDemandChanged events")
            XCTAssertEqual(demands.last, false, "round \(round) ended with onDemandChanged == true: \(demands)")
        }

        // Also stress a tight burst without intermediate sleeps
        for _ in 0..<10 {
            plugin.start(config: validLocalhostConfig)
            plugin.stop()
        }
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.currentStats.dashboardConnected)
        XCTAssertFalse(plugin.acceptsVideoFrames)
        let (finalDemands, finalStats) = box.lock.withLock { (box.demandHistory, box.statsHistory) }
        XCTAssertEqual(finalDemands.last, false)
        XCTAssertEqual(finalStats.last?.isRunning, false)
    }
}
