// SPDX-License-Identifier: GPL-3.0-or-later
import CoreVideo
import Darwin
import ERideDomain
import Foundation
import Security
import XCTest
@testable import PluginDisplayZeeho

// MARK: - Offline Mocks (ERideDomain Protocols Only)

private final class MockSecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: CredentialLoadResult<Data>] = [:]

    private static func key(profileID: UUID?, pluginID: String, key: String) -> String {
        let scope = profileID?.uuidString ?? "global"
        return "\(scope)|\(pluginID)|\(key)"
    }

    func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        lock.withLock { storage[Self.key(profileID: profileID, pluginID: pluginID, key: key)] ?? .notConfigured }
    }

    func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        lock.withLock { storage[Self.key(profileID: profileID, pluginID: pluginID, key: key)] = .loaded(data) }
    }

    func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        _ = lock.withLock { storage.removeValue(forKey: Self.key(profileID: profileID, pluginID: pluginID, key: key)) }
    }

    func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        lock.withLock { storage[Self.key(profileID: nil, pluginID: scope, key: key)] ?? .notConfigured }
    }

    func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        lock.withLock { storage[Self.key(profileID: nil, pluginID: scope, key: key)] = .loaded(data) }
    }

    func deleteGlobalSecret(scope: String, key: String) throws {
        _ = lock.withLock { storage.removeValue(forKey: Self.key(profileID: nil, pluginID: scope, key: key)) }
    }

    func injectCorrupted(profileID: UUID?, pluginID: String, key: String, reason: String) {
        lock.withLock { storage[Self.key(profileID: profileID, pluginID: pluginID, key: key)] = .corrupted(reason: reason) }
    }

    func allLoadedData() -> [Data] {
        lock.withLock {
            storage.values.compactMap { result in
                if case .loaded(let data) = result { return data }
                return nil
            }
        }
    }
}

private final class MockRideLogger: RideLoggerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String] = []
    private var entries: [(category: String, message: String)] = []

    func registerSecret(_ secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return }
        lock.withLock {
            if !secrets.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                secrets.append(trimmed)
            }
        }
    }

    func log(_ message: String, category: String) {
        let safe = redact(message)
        lock.withLock { entries.append((category, safe)) }
    }

    func redact(_ text: String) -> String {
        let tokens = lock.withLock { secrets.sorted { $0.count > $1.count } }
        var out = text
        for token in tokens {
            out = out.replacingOccurrences(of: token, with: "[REDACTED_KEY]", options: .caseInsensitive)
        }
        return out
    }

    func exportText() -> String {
        lock.withLock {
            entries.map { "[\($0.category)] \($0.message)" }.joined(separator: "\n")
        }
    }

    func registeredSecretsCount() -> Int {
        lock.withLock { secrets.count }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
    }
}

private struct SeededPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextBytes(count: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            out.append(UInt8(truncatingIfNeeded: nextUInt64() >> 24))
        }
        return out
    }
}

private enum HexHelper {
    static func decode(_ hex: String) -> Data? {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard cleaned.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }
}

private final class LoopbackTCPClient {
    private var fd: Int32

    init(port: UInt16) throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            let code = errno
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        var noSigPipe: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
        self.fd = sock
    }

    deinit { close() }

    func send(_ data: Data) throws {
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let sent = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: offset), bytes.count - offset, 0)
            }
            guard sent > 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            offset += sent
        }
    }

    func receiveFrame(assembler: ZeehoPXCFrameAssembler, timeoutSeconds: TimeInterval = 2.5) -> ZeehoPXCFrame? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        var buf = [UInt8](repeating: 0, count: 65_536)
        while ProcessInfo.processInfo.systemUptime < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, 50)
            if pr > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let count = Darwin.recv(fd, &buf, buf.count, 0)
                if count > 0 {
                    let parsed = assembler.feed(Data(buf.prefix(count)))
                    if let first = parsed.first {
                        return first
                    }
                } else if count == 0 {
                    return nil
                }
            }
        }
        return nil
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }
}

// MARK: - Test Suite

final class PluginDisplayZeehoTests: XCTestCase {

    // MARK: - 1. Deterministic Offline Hex Vectors

    func testDeterministicOfflineHexVectors() throws {
        // 1. 0x0010 Capability Negotiation (1024 x 484 @ 30 FPS, topInset = 46, Zeeho AE6)
        let capHex = "50 58 01 02 00 10 00 00 00 09 04 00 01 E4 1E 03 00 2E 01"
        let capData = try XCTUnwrap(HexHelper.decode(capHex))
        let capFrame = try ZeehoPXCProtocol.decodeFrame(capData)
        XCTAssertEqual(capFrame.channel, ZeehoPXCChannel.aux.rawValue)
        XCTAssertEqual(capFrame.commandID, ZeehoPXCCommandID.capabilityNegotiation.rawValue)
        let cap = try XCTUnwrap(ZeehoPXCProtocol.decodeCapability(capFrame.payload))
        XCTAssertEqual(cap.width, 1024)
        XCTAssertEqual(cap.height, 484)
        XCTAssertEqual(cap.maxFPS, 30)
        XCTAssertEqual(cap.codecMask, 0x03)
        XCTAssertEqual(cap.topInset, 46)
        XCTAssertEqual(cap.keepoutFlags, 0x01)
        XCTAssertEqual(ZeehoPXCProtocol.encodeCapability(cap), capData)

        let screenProfile = cap.toDashScreenProfile()
        XCTAssertEqual(screenProfile.width, 1024)
        XCTAssertEqual(screenProfile.height, 484)
        XCTAssertEqual(screenProfile.maxFps, 30)
        XCTAssertEqual(screenProfile.insets.top, 46)
        XCTAssertEqual(screenProfile.id, "display.zeeho.1024x484")

        // 2. 0x0072 Frame Pull Request (seq = 1, requestIDR = true)
        let pullHex = "50 58 01 01 00 72 00 00 00 05 00 00 00 01 01"
        let pullData = try XCTUnwrap(HexHelper.decode(pullHex))
        let pullFrame = try ZeehoPXCProtocol.decodeFrame(pullData)
        XCTAssertEqual(pullFrame.channel, ZeehoPXCChannel.stream.rawValue)
        XCTAssertEqual(pullFrame.commandID, ZeehoPXCCommandID.framePull.rawValue)
        let pullReq = try XCTUnwrap(ZeehoPXCProtocol.decodeFramePullRequest(pullFrame.payload))
        XCTAssertEqual(pullReq.frameSeq, 1)
        XCTAssertTrue(pullReq.requestIDR)
        XCTAssertFalse(pullReq.preferJPEG)
        XCTAssertEqual(ZeehoPXCProtocol.encodeFramePullRequest(pullReq), pullData)

        // 3. 0x0001 UDP 10930 Discovery Probe
        let probeHex = "50 58 01 00 00 01 00 00 00 0D 01 2A AA 29 D7 C0 A8 00 2A 11 22 33 44"
        let probeData = try XCTUnwrap(HexHelper.decode(probeHex))
        let probeFrame = try ZeehoPXCProtocol.decodeFrame(probeData)
        XCTAssertEqual(probeFrame.commandID, ZeehoPXCCommandID.probeDiscovery.rawValue)
        let probeReq = try XCTUnwrap(ZeehoPXCProtocol.decodeProbeRequest(probeFrame.payload))
        XCTAssertEqual(probeReq.flags, 0x01)
        XCTAssertEqual(probeReq.listenStreamPort, 10922)
        XCTAssertEqual(probeReq.listenAuxPort, 10711)
        XCTAssertEqual(probeReq.localIPv4, "192.168.0.42")
        XCTAssertEqual(probeReq.nonce, 0x11223344)
        XCTAssertEqual(ZeehoPXCProtocol.encodeProbeRequest(probeReq), probeData)

        // 4. 0x0001 Reply + 0x0003 Heartbeat + 0x0002 Auth + CRC32 round-trip
        let replyData = ZeehoPXCProtocol.encodeProbeReply(
            ZeehoProbeReply(status: 0, hwCaps: 0x0003, dashIPv4: "192.168.0.1", nonce: 0x11223344),
            includeCRC32: true
        )
        let replyFrame = try ZeehoPXCProtocol.decodeFrame(replyData)
        XCTAssertTrue(replyFrame.hasCRC32)
        let reply = try XCTUnwrap(ZeehoPXCProtocol.decodeProbeReply(replyFrame.payload))
        XCTAssertEqual(reply.dashIPv4, "192.168.0.1")
        XCTAssertEqual(reply.nonce, 0x11223344)

        let hbData = ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: 12_345, sequence: 99), includeCRC32: true)
        let hbFrame = try ZeehoPXCProtocol.decodeFrame(hbData)
        let hb = try XCTUnwrap(ZeehoPXCProtocol.decodeHeartbeat(hbFrame.payload))
        XCTAssertEqual(hb.timestampMs, 12_345)
        XCTAssertEqual(hb.sequence, 99)

        let pullRespData = ZeehoPXCProtocol.encodeFramePullResponse(
            ZeehoFramePullResponse(frameSeq: 7, codec: .h264AnnexB, isKeyframe: true, timestampMs: 888, mediaBytes: [0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
        )
        let pullRespFrame = try ZeehoPXCProtocol.decodeFrame(pullRespData)
        let pullResp = try XCTUnwrap(ZeehoPXCProtocol.decodeFramePullResponse(pullRespFrame.payload))
        XCTAssertEqual(pullResp.frameSeq, 7)
        XCTAssertEqual(pullResp.codec, .h264AnnexB)
        XCTAssertTrue(pullResp.isKeyframe)

        // 5. AVCC -> Annex-B + AUD deterministic vector
        let avcc = try XCTUnwrap(HexHelper.decode("00 00 00 04 65 88 84 21"))
        let expectedAnnexB = try XCTUnwrap(HexHelper.decode("00 00 00 01 09 F0 00 00 00 01 65 88 84 21"))
        let annexB = try ZeehoH264AnnexB.convertFromAVCC(avcc)
        XCTAssertEqual(annexB, expectedAnnexB)
        XCTAssertTrue(ZeehoH264AnnexB.containsNAL(type: 9, in: annexB))
        XCTAssertTrue(ZeehoH264AnnexB.containsNAL(type: 5, in: annexB))
    }

    // MARK: - 2. Non-Zero startIndex Data.dropFirst(...) Slice Safety

    func testNonZeroStartIndexSlicesAcrossAllDecodersAndPixelData() throws {
        let capData = try XCTUnwrap(HexHelper.decode("50 58 01 02 00 10 00 00 00 09 04 00 01 E4 1E 03 00 2E 01"))
        let capSlice = (Data([0xDE, 0xAD]) + capData).dropFirst(2)
        XCTAssertNotEqual(capSlice.startIndex, 0)
        let decodedCap = try ZeehoPXCProtocol.decodeFrame(capSlice)
        XCTAssertEqual(decodedCap.commandID, ZeehoPXCCommandID.capabilityNegotiation.rawValue)

        let assembler = ZeehoPXCFrameAssembler()
        let assembled = assembler.feed(capSlice)
        XCTAssertEqual(assembled.count, 1)
        XCTAssertEqual(assembled.first?.payload.count, 9)

        let policy = ZeehoPXCCommandPolicy()
        let pullData = try XCTUnwrap(HexHelper.decode("50 58 01 01 00 72 00 00 00 05 00 00 00 01 01"))
        let pullSlice = (Data([0xCA, 0xFE, 0xBA]) + pullData).dropFirst(3)
        XCTAssertNotEqual(pullSlice.startIndex, 0)
        XCTAssertTrue(policy.validateOutbound(pullSlice, permission: .whitelistedDisplayControl).isAllowed)

        let avccSlice = (Data([0x11, 0x22]) + Data([0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x21])).dropFirst(2)
        XCTAssertNotEqual(avccSlice.startIndex, 0)
        let annexB = try ZeehoH264AnnexB.convertFromAVCC(avccSlice)
        XCTAssertEqual([UInt8](annexB), [0x00, 0x00, 0x00, 0x01, 0x09, 0xF0, 0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21])

        let cfgData = try XCTUnwrap(ZeehoDisplayConfig(targetFPS: 24, preferJPEG: true).encodedData())
        let cfgSlice = (Data([0xAA, 0xBB]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(cfgSlice.startIndex, 0)
        let profile = VehicleProfile.template(
            name: "ZeehoSlice",
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            pluginConfigs: [ZeehoDisplayPlugin.pluginID: cfgSlice]
        )
        let decodedCfg = ZeehoDisplayConfig.decode(from: profile)
        XCTAssertEqual(decodedCfg.targetFPS, 24)
        XCTAssertTrue(decodedCfg.preferJPEG)
    }

    // MARK: - 3. Fragmentation, Coalescing, Garbage Resync & Oversized Length Rejection

    func testTCPFragmentationCoalescingResyncAndOversizedRejection() throws {
        let frame1 = ZeehoPXCProtocol.encodeCapability(ZeehoCapabilityPayload(width: 1024, height: 484, maxFPS: 30), includeCRC32: true)
        let frame2 = ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 42, flags: 0x01))
        let frame3 = ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: 500, sequence: 3), includeCRC32: true)

        // Corrupt CRC frame should be skipped & resynced into frame3
        var badCRCBytes = [UInt8](frame3)
        badCRCBytes[badCRCBytes.count - 1] ^= 0xFF
        let badCRCFrame = Data(badCRCBytes)

        // Oversized length frame (256 MiB) should be rejected & resynced
        let oversizedHeader = Data([0x50, 0x58, 0x01, 0x01, 0x00, 0x72, 0x10, 0x00, 0x00, 0x00])
        XCTAssertThrowsError(try ZeehoPXCProtocol.decodeFrame(oversizedHeader))

        let stream = Data([0xFF, 0x00, 0x50, 0x13, 0x37])
            + frame1
            + Data([0x50, 0x58, 0x99]) // bad version
            + frame2
            + badCRCFrame
            + oversizedHeader
            + frame3

        let streamBytes = [UInt8](stream)
        for chunkSize in [1, 3, 7, 20] {
            let assembler = ZeehoPXCFrameAssembler()
            var decoded: [ZeehoPXCFrame] = []
            var offset = 0
            while offset < streamBytes.count {
                let end = min(streamBytes.count, offset + chunkSize)
                decoded.append(contentsOf: assembler.feed(Data(streamBytes[offset..<end])))
                offset = end
            }
            XCTAssertEqual(decoded.map(\.commandID), [0x0010, 0x0072, 0x0003], "Mismatch at chunkSize=\(chunkSize)")
        }

        // Capability bounds validation
        XCTAssertNil(ZeehoPXCProtocol.decodeCapability([0x00, 0x00, 0x01, 0xE0, 0x1E, 0x03])) // width = 0
        XCTAssertNil(ZeehoPXCProtocol.decodeCapability([0x00, 0x9F, 0x01, 0xE0, 0x1E, 0x03])) // width = 159 (< 160)
        XCTAssertNil(ZeehoPXCProtocol.decodeCapability([0x10, 0x01, 0x01, 0xE0, 0x1E, 0x03])) // width = 4097 (> 4096)
        let clampedFPS = try XCTUnwrap(ZeehoPXCProtocol.decodeCapability([0x03, 0x50, 0x01, 0xE0, 0x7F, 0x03]))
        XCTAssertEqual(clampedFPS.maxFPS, 60)
    }

    // MARK: - 4. ZeehoPXCCommandPolicy Rejection Matrix

    func testCommandPolicyRejectionMatrix() throws {
        let policy = ZeehoPXCCommandPolicy()
        let probe = ZeehoPXCProtocol.encodeProbeRequest(
            ZeehoProbeRequest(listenStreamPort: 10922, listenAuxPort: 10711, localIPv4: "192.168.0.42", nonce: 1)
        )
        let hb = ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: 1, sequence: 1))
        let auth = ZeehoPXCProtocol.encodeAuthAck(status: 0)
        let cap = ZeehoPXCProtocol.encodeCapability(ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30))
        let pull = ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 1))

        // .readOnlyTelemetry allows probe & heartbeat only
        XCTAssertTrue(policy.validateOutbound(probe, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(policy.validateOutbound(hb, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(auth, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(cap, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(pull, permission: .readOnlyTelemetry).isAllowed)

        // .whitelistedDisplayControl & .explicitUserPairing allow all 5 whitelisted commands
        for perm in [BLELinkPermission.whitelistedDisplayControl, .explicitUserPairing] {
            for validFrame in [probe, hb, auth, cap, pull] {
                XCTAssertTrue(policy.validateOutbound(validFrame, permission: perm).isAllowed)
            }
        }

        // Invalid frames rejected across all permissions
        let unknownOpcode = Data([0x50, 0x58, 0x01, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00, 0x00])
        let truncated = Data([0x50, 0x58, 0x01, 0x00, 0x00])
        let badMagic = Data([0x55, 0xAA, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])
        let badVersion = Data([0x50, 0x58, 0x02, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])
        let badChannel = Data([0x50, 0x58, 0x01, 0x09, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])
        let oversized = Data([0x50, 0x58, 0x01, 0x00, 0x00, 0x01, 0xFF, 0xFF, 0xFF, 0xFF])
        var badCRC = [UInt8](ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: 2, sequence: 2), includeCRC32: true))
        badCRC[badCRC.count - 1] ^= 0x55

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for invalid in [Data(), unknownOpcode, truncated, badMagic, badVersion, badChannel, oversized, Data(badCRC)] {
                XCTAssertFalse(policy.validateOutbound(invalid, permission: perm).isAllowed)
            }
        }
    }

    // MARK: - 5. Network Context Matching & Collision Rejection

    func testMatchesNetworkContextRejectsEmptyInvalidAndNinebotSubnets() {
        let plugin = ZeehoDisplayPlugin()

        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext()))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "invalid.ip")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "10.0.0.25")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "127.0.0.1")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.169.10")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.49.8")))

        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.0.42")))
        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.43.10")))
        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "172.20.10.2")))
    }

    // MARK: - 6. Port Conflict Detection (EADDRINUSE)

    func testPortConflictDetectedOnEADDRINUSE() async throws {
        let occupyingListener = try ZeehoTCPListener(localIP: "127.0.0.1", port: 0, allowReusePort: false)
        defer { occupyingListener.close() }
        let busyPort = occupyingListener.actualPort

        let plugin = ZeehoDisplayPlugin(
            config: ZeehoDisplayConfig(probePort: 0, streamPort: busyPort, auxControlPort: 0, auxStatusPort: 0, allowReusePort: false)
        )
        defer { plugin.stop() }

        let conflictExp = expectation(description: "portConflictDetected reported")
        let demandExp = expectation(description: "onDemandChanged(false) reported")
        let box = LockedBox<(stats: [DisplayStats], demands: [Bool], didConflict: Bool, didDemandFalse: Bool)>(([], [], false, false))

        plugin.onStatsChanged = { stats in
            let hit = box.withLock { state -> Bool in
                state.stats.append(stats)
                guard stats.portConflictDetected, !stats.isRunning, !state.didConflict else { return false }
                state.didConflict = true
                return true
            }
            if hit { conflictExp.fulfill() }
        }
        plugin.onDemandChanged = { active in
            let hit = box.withLock { state -> Bool in
                state.demands.append(active)
                guard !active, !state.didDemandFalse else { return false }
                state.didDemandFalse = true
                return true
            }
            if hit { demandExp.fulfill() }
        }

        let cfgData = try XCTUnwrap(ZeehoDisplayConfig(probePort: 0, streamPort: busyPort, auxControlPort: 0, auxStatusPort: 0, allowReusePort: false).encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            allowReusePort: false,
            pluginConfigData: cfgData
        ))

        await fulfillment(of: [conflictExp, demandExp], timeout: 3.0)
        XCTAssertTrue(plugin.currentStats.portConflictDetected)
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.acceptsVideoFrames)
        let recordedDemands = box.withLock { $0.demands }
        XCTAssertEqual(recordedDemands.last, false)
    }

    // MARK: - 7. SecretStoreProtocol + RideLoggerProtocol Redaction & RSA-2048

    func testIdentityPersistenceCorruptRecoveryPKCS1AndSecretRedaction() throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let profileID = UUID()

        let manager1 = ZeehoPXCIdentityManager(profileID: profileID, secretStore: store, logger: logger)
        let id1 = try manager1.loadOrCreateIdentity()
        XCTAssertGreaterThanOrEqual(id1.huid.count, 16)
        XCTAssertLessThanOrEqual(id1.huid.utf8.count, ZeehoPXCIdentityManager.maxPKCS1PlaintextBytes)

        // Reloading reuses persisted RSA keypair & HUID
        let manager2 = ZeehoPXCIdentityManager(profileID: profileID, secretStore: store, logger: logger)
        let id2 = try manager2.loadOrCreateIdentity()
        XCTAssertEqual(id1.huid, id2.huid)
        XCTAssertEqual(id1.privateKeyDER, id2.privateKeyDER)

        // PKCS#1 encrypt -> decrypt round-trip
        let peer = try ZeehoPXCIdentityManager.generateEphemeralRSA2048Keypair()
        let importedPeerPub = try ZeehoPXCIdentityManager.importPublicKey(derData: peer.publicKeyDER)
        let cipher = try ZeehoPXCIdentityManager.encryptPKCS1(Data(id1.huid.utf8), with: importedPeerPub)
        XCTAssertEqual(cipher.count, ZeehoPXCIdentityManager.rsa2048CiphertextBytes)
        let decrypted = try ZeehoPXCIdentityManager.decryptPKCS1(cipher, with: peer.privateKey)
        XCTAssertEqual(String(data: decrypted, encoding: .utf8), id1.huid)

        // Plaintext > 245 bytes rejected cleanly
        XCTAssertThrowsError(try ZeehoPXCIdentityManager.encryptPKCS1(Data(repeating: 0x41, count: 246), with: importedPeerPub))
        XCTAssertThrowsError(try ZeehoPXCIdentityManager.decryptPKCS1(Data(repeating: 0x41, count: 128), with: peer.privateKey))

        // Corrupted DER key recovers cleanly by regenerating
        try store.saveProfileSecret(Data([0x01, 0x02, 0x03]), profileID: profileID, pluginID: ZeehoDisplayPlugin.pluginID, key: ZeehoPXCIdentityManager.privateKeySecretKey)
        let manager3 = ZeehoPXCIdentityManager(profileID: profileID, secretStore: store, logger: logger)
        let id3 = try manager3.loadOrCreateIdentity()
        XCTAssertNotEqual(id3.privateKeyDER, Data([0x01, 0x02, 0x03]))

        // Secret redaction check
        logger.log("Handshake with HUID=\(id1.huid) key=\(id1.privateKeyDER.base64EncodedString())", category: "AUTH")
        let exported = logger.exportText()
        XCTAssertFalse(exported.contains(id1.huid))
        XCTAssertFalse(exported.contains(id1.privateKeyDER.base64EncodedString()))
        XCTAssertTrue(exported.contains("[REDACTED_KEY]"))
        XCTAssertGreaterThanOrEqual(logger.registeredSecretsCount(), 2)
    }

    // MARK: - 8. CVPixelBuffer & RGBA Swizzle & Overflow Rejection

    func testExtractPixelBufferNativeSwizzleAndOverflowRejection() throws {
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
        let extractedNative = try XCTUnwrap(ZeehoVideoEncoder.extractPixelBuffer(from: nativeFrame))
        XCTAssertEqual(CVPixelBufferGetWidth(extractedNative), 32)
        XCTAssertEqual(CVPixelBufferGetHeight(extractedNative), 16)

        // Sliced RGBA -> BGRA swizzle
        let width = 4
        let height = 2
        var rgba: [UInt8] = []
        for _ in 0..<(width * height) {
            rgba.append(contentsOf: [0x12, 0x34, 0x56, 0xFF]) // R=0x12, G=0x34, B=0x56, A=0xFF
        }
        let slicedRGBA = (Data([0xAA, 0xBB]) + Data(rgba)).dropFirst(2)
        let rgbaFrame = DisplayFrame(
            width: width,
            height: height,
            bytesPerRow: width * 4,
            pixelFormat: .rgba32,
            timestampUptime: 2.0,
            pixelData: slicedRGBA
        )
        let extractedSwizzled = try XCTUnwrap(ZeehoVideoEncoder.extractPixelBuffer(from: rgbaFrame))
        CVPixelBufferLockBaseAddress(extractedSwizzled, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(extractedSwizzled, .readOnly) }
        let ptr = try XCTUnwrap(CVPixelBufferGetBaseAddress(extractedSwizzled)).assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(ptr[0], 0x56) // B
        XCTAssertEqual(ptr[1], 0x34) // G
        XCTAssertEqual(ptr[2], 0x12) // R
        XCTAssertEqual(ptr[3], 0xFF) // A

        // Overflow & invalid dimensions rejected cleanly
        let sample = Data(repeating: 0xAA, count: 64)
        XCTAssertNil(ZeehoVideoEncoder.extractPixelBuffer(from: DisplayFrame(width: Int.max / 2, height: 2, bytesPerRow: Int.max, pixelFormat: .bgra32, timestampUptime: 1, pixelData: sample)))
        XCTAssertNil(ZeehoVideoEncoder.extractPixelBuffer(from: DisplayFrame(width: 4, height: 2, bytesPerRow: Int.max, pixelFormat: .bgra32, timestampUptime: 1, pixelData: sample)))
        XCTAssertNil(ZeehoVideoEncoder.extractPixelBuffer(from: DisplayFrame(width: 0, height: 4, bytesPerRow: 16, pixelFormat: .bgra32, timestampUptime: 1, pixelData: sample)))
        XCTAssertNil(ZeehoVideoEncoder.extractPixelBuffer(from: DisplayFrame(width: 5000, height: 100, bytesPerRow: 20000, pixelFormat: .bgra32, timestampUptime: 1, pixelData: sample)))
    }

    // MARK: - 9. Loopback .pullDriven E2E + UDP 10930 Reachability Probe

    func testLoopbackPullDrivenHandshakeNegotiationAndFramePull() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let profileID = UUID()
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetFPS: 30, allowReusePort: true, preferJPEG: false)
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: profileID, secretStore: store, logger: logger)
        defer { plugin.stop() }

        let readyExp = expectation(description: "plugin listening")
        let screenProfileExp = expectation(description: "0x10 screen profile emitted")
        let demandExp = expectation(description: "onDemandChanged(true) emitted")
        let pullExp = expectation(description: "onPullFrameRequested called")

        let box = LockedBox<(ready: Bool, profile: DashScreenProfile?, demanded: Bool, pullCount: Int)>((false, nil, false, 0))

        plugin.onStatsChanged = { stats in
            let hit = box.withLock { state -> Bool in
                guard stats.isRunning, plugin.listeningPorts != nil, !state.ready else { return false }
                state.ready = true
                return true
            }
            if hit { readyExp.fulfill() }
        }
        plugin.onScreenProfileChanged = { profile in
            let hit = box.withLock { state -> Bool in
                guard profile.width == 1024 && profile.height == 484, state.profile == nil else { return false }
                state.profile = profile
                return true
            }
            if hit { screenProfileExp.fulfill() }
        }
        plugin.onDemandChanged = { active in
            let hit = box.withLock { state -> Bool in
                guard active, !state.demanded else { return false }
                state.demanded = true
                return true
            }
            if hit { demandExp.fulfill() }
        }
        plugin.onPullFrameRequested = {
            let first = box.withLock { state -> Bool in
                state.pullCount += 1
                return state.pullCount == 1
            }
            if first { pullExp.fulfill() }
            let w = 320
            let h = 240
            var pixels = [UInt8](repeating: 0x44, count: w * h * 4)
            for idx in stride(from: 3, to: pixels.count, by: 4) {
                pixels[idx] = 0xFF
            }
            return DisplayFrame(
                width: w,
                height: h,
                bytesPerRow: w * 4,
                pixelFormat: .bgra32,
                timestampUptime: ProcessInfo.processInfo.systemUptime,
                pixelData: Data(pixels)
            )
        }

        let cfgData = try XCTUnwrap(cfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            allowReusePort: true,
            pluginConfigData: cfgData
        ))

        await fulfillment(of: [readyExp], timeout: 3.0)
        let ports = try XCTUnwrap(plugin.listeningPorts)

        // Connect loopback dashboard client to stream port & auxControl port
        let streamClient = try LoopbackTCPClient(port: ports.stream)
        defer { streamClient.close() }
        let auxClient = try LoopbackTCPClient(port: ports.auxControl)
        defer { auxClient.close() }

        let streamAssembler = ZeehoPXCFrameAssembler()
        let auxAssembler = ZeehoPXCFrameAssembler()

        // Step A: 0x0002 RSA-2048 / HUID handshake on auxControl
        let dashKeypair = try ZeehoPXCIdentityManager.generateEphemeralRSA2048Keypair()
        try auxClient.send(ZeehoPXCProtocol.encodeAuthChallenge(publicKeyDER: [UInt8](dashKeypair.publicKeyDER)))
        let authRespFrame = try XCTUnwrap(auxClient.receiveFrame(assembler: auxAssembler))
        XCTAssertEqual(authRespFrame.commandID, ZeehoPXCCommandID.authHandshake.rawValue)
        guard case .response(let encHUID)? = ZeehoPXCProtocol.decodeAuthMessage(authRespFrame.payload) else {
            return XCTFail("Expected encrypted HUID auth response")
        }
        let decryptedHUID = try ZeehoPXCIdentityManager.decryptPKCS1(Data(encHUID), with: dashKeypair.privateKey)
        let huidStr = try XCTUnwrap(String(data: decryptedHUID, encoding: .utf8))
        XCTAssertGreaterThanOrEqual(huidStr.count, 16)
        XCTAssertFalse(logger.exportText().contains(huidStr))

        // Step B: 0x0010 Capability negotiation (1024x484)
        try auxClient.send(ZeehoPXCProtocol.encodeCapability(ZeehoCapabilityPayload(width: 1024, height: 484, maxFPS: 30, topInset: 46)))
        let capAck = try XCTUnwrap(auxClient.receiveFrame(assembler: auxAssembler))
        XCTAssertEqual(capAck.commandID, ZeehoPXCCommandID.capabilityNegotiation.rawValue)
        await fulfillment(of: [screenProfileExp], timeout: 3.0)

        // Step C: 0x0072 Frame Pull (H.264 Annex-B or JPEG fallback)
        try streamClient.send(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 1, flags: 0x01)))
        await fulfillment(of: [demandExp, pullExp], timeout: 3.0)
        let mediaFrame1 = try XCTUnwrap(streamClient.receiveFrame(assembler: streamAssembler))
        XCTAssertEqual(mediaFrame1.commandID, ZeehoPXCCommandID.framePull.rawValue)
        let resp1 = try XCTUnwrap(ZeehoPXCProtocol.decodeFramePullResponse(mediaFrame1.payload))
        XCTAssertEqual(resp1.frameSeq, 1)
        XCTAssertTrue(resp1.isKeyframe)
        XCTAssertFalse(resp1.mediaBytes.isEmpty)
        if resp1.codec == .h264AnnexB {
            XCTAssertTrue(ZeehoH264AnnexB.containsNAL(type: 9, inBytes: resp1.mediaBytes))
            XCTAssertTrue(ZeehoH264AnnexB.containsNAL(type: 7, inBytes: resp1.mediaBytes))
            XCTAssertTrue(ZeehoH264AnnexB.containsNAL(type: 8, inBytes: resp1.mediaBytes))
        } else {
            XCTAssertEqual(resp1.mediaBytes.prefix(2), [0xFF, 0xD8])
        }

        // Step D: 0x0072 Frame Pull forcing JPEG flag (bit 1)
        try streamClient.send(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 2, flags: 0x02)))
        let mediaFrame2 = try XCTUnwrap(streamClient.receiveFrame(assembler: streamAssembler))
        let resp2 = try XCTUnwrap(ZeehoPXCProtocol.decodeFramePullResponse(mediaFrame2.payload))
        XCTAssertEqual(resp2.frameSeq, 2)
        XCTAssertEqual(resp2.codec, .jpeg)
        XCTAssertEqual(Array(resp2.mediaBytes.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(resp2.mediaBytes.suffix(2)), [0xFF, 0xD9])
    }

    func testUDPProbeReachabilityResponder() async throws {
        // 1. Positive round-trip responder on ephemeral loopback UDP port
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }
        let probePort = UInt16(bigEndian: boundAddr.sin_port)

        let responderTask = Task.detached {
            var buf = [UInt8](repeating: 0, count: 1024)
            var peerAddr = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 1_500) > 0 {
                let n = withUnsafeMutablePointer(to: &peerAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &peerLen)
                    }
                }
                if n > 0,
                   let frame = try? ZeehoPXCProtocol.decodeFrame(Data(buf.prefix(n))),
                   let req = ZeehoPXCProtocol.decodeProbeRequest(frame.payload) {
                    let reply = ZeehoPXCProtocol.encodeProbeReply(
                        ZeehoProbeReply(status: 0, hwCaps: 0x0003, dashIPv4: "127.0.0.1", nonce: req.nonce)
                    )
                    let rBytes = [UInt8](reply)
                    _ = rBytes.withUnsafeBytes { raw in
                        withUnsafePointer(to: &peerAddr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                Darwin.sendto(fd, raw.baseAddress, rBytes.count, 0, $0, peerLen)
                            }
                        }
                    }
                }
            }
        }

        let plugin = ZeehoDisplayPlugin(config: ZeehoDisplayConfig(probePort: probePort, streamPort: 0, auxControlPort: 0, auxStatusPort: 0))
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            allowReusePort: true
        )
        let reachable = await plugin.probeReachability(context: LocalNetworkContext(wifiIP: "127.0.0.1"), config: startCfg)
        await responderTask.value
        XCTAssertTrue(reachable)

        // 2. Unreachable / invalid context cleanly returns false
        let unreachable = await plugin.probeReachability(context: LocalNetworkContext(), config: nil)
        XCTAssertFalse(unreachable)
    }

    // MARK: - 10. Rapid Start/Stop/Deinit Epoch Race

    func testRapidStartStopAndDeinitEpochRaceNeverResurrects() async {
        let plugin = ZeehoDisplayPlugin(
            config: ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, allowReusePort: true)
        )
        defer { plugin.stop() }

        let demandsBox = LockedBox<[Bool]>([])
        plugin.onDemandChanged = { active in
            demandsBox.withLock { $0.append(active) }
        }

        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            allowReusePort: true
        )

        for _ in 0..<15 {
            plugin.start(config: startCfg)
            plugin.updateRuntime(targetFPS: 20, idleFrameGateEnabled: false)
            plugin.submitFrame(DisplayFrame(width: 8, height: 8, bytesPerRow: 32, timestampUptime: 1.0))
            plugin.stop()
        }
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.currentStats.dashboardConnected)
        XCTAssertFalse(plugin.acceptsVideoFrames)
        let demands = demandsBox.withLock { $0 }
        if let last = demands.last {
            XCTAssertFalse(last)
        }

        // Drop instance without calling stop()
        func spawnAndDrop() {
            let ephemeral = ZeehoDisplayPlugin(
                config: ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, allowReusePort: true)
            )
            ephemeral.start(config: startCfg)
        }
        spawnAndDrop()
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    // MARK: - 11. Deterministic 10,000-Iteration SeededPRNG Fuzz Test

    func testDeterministic10000IterationFuzz() {
        var prng = SeededPRNG(seed: 0x2026_1206_CAFE_BEEF)
        let assembler = ZeehoPXCFrameAssembler()
        let policy = ZeehoPXCCommandPolicy()
        let decoder = JSONDecoder()

        for iter in 0..<10_000 {
            let count = prng.nextInt(128)
            var raw = prng.nextBytes(count: count)
            if iter % 5 == 0 && count >= 10 {
                // Inject valid magic to exercise header length/CRC/payload branches
                raw[0] = ZeehoPXCProtocol.magic0
                raw[1] = ZeehoPXCProtocol.magic1
                raw[2] = (iter % 2 == 0) ? 0x01 : 0x11
            }

            let data = Data(raw)
            let slice: Data = (raw.count > 2) ? (Data([0xAA, 0xBB]) + data).dropFirst(2) : data

            _ = try? ZeehoPXCProtocol.decodeFrame(slice)
            _ = assembler.feed(slice)
            if iter % 100 == 0 {
                assembler.reset()
            }
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            _ = policy.validateOutbound(slice, permission: .whitelistedDisplayControl)
            _ = ZeehoPXCProtocol.decodeCapability(raw)
            _ = ZeehoPXCProtocol.decodeFramePullRequest(raw)
            _ = ZeehoPXCProtocol.decodeFramePullResponse(raw)
            _ = ZeehoPXCProtocol.decodeProbeRequest(raw)
            _ = ZeehoPXCProtocol.decodeProbeReply(raw)
            _ = ZeehoPXCProtocol.decodeHeartbeat(raw)
            _ = ZeehoPXCProtocol.decodeAuthMessage(raw)
            _ = try? ZeehoH264AnnexB.convertFromAVCC(slice)
            _ = try? decoder.decode(ZeehoDisplayConfig.self, from: slice)

            let fuzzWidth = (iter % 7 == 0) ? Int.max / 2 : prng.nextInt(32)
            let fuzzHeight = prng.nextInt(32)
            let fuzzRow = prng.nextInt(256)
            let frame = DisplayFrame(
                width: fuzzWidth,
                height: fuzzHeight,
                bytesPerRow: fuzzRow,
                pixelFormat: (iter % 2 == 0) ? .bgra32 : .rgba32,
                timestampUptime: 1.0,
                pixelData: slice
            )
            _ = ZeehoVideoEncoder.extractPixelBuffer(from: frame)
        }
    }

    // MARK: - 12. Iteration 2 Regression Tests

    func testTargetIPResolutionIgnoresEmptyAndLocalIPShadowingAndProbeFallback() async throws {
        let lanCtx = LocalNetworkContext(wifiIP: "192.168.8.42")
        XCTAssertEqual(ZeehoDisplayPlugin.suggestedTargetIP(for: lanCtx), "192.168.8.1")

        // Empty, whitespace, and localIP (!= 127.0.0.1) must fall back to override or x.x.x.1
        XCTAssertEqual(
            ZeehoDisplayPlugin.resolvedTargetIP(configTargetIP: nil, localIP: "192.168.8.42", cfg: ZeehoDisplayConfig(), context: lanCtx),
            "192.168.8.1"
        )
        XCTAssertEqual(
            ZeehoDisplayPlugin.resolvedTargetIP(configTargetIP: "", localIP: "192.168.8.42", cfg: ZeehoDisplayConfig(), context: lanCtx),
            "192.168.8.1"
        )
        XCTAssertEqual(
            ZeehoDisplayPlugin.resolvedTargetIP(configTargetIP: "   ", localIP: "192.168.8.42", cfg: ZeehoDisplayConfig(targetIPOverride: "192.168.8.99"), context: lanCtx),
            "192.168.8.99"
        )
        XCTAssertEqual(
            ZeehoDisplayPlugin.resolvedTargetIP(configTargetIP: "192.168.8.42", localIP: "192.168.8.42", cfg: ZeehoDisplayConfig(), context: lanCtx),
            "192.168.8.1"
        )
        XCTAssertEqual(
            ZeehoDisplayPlugin.resolvedTargetIP(configTargetIP: "127.0.0.1", localIP: "127.0.0.1", cfg: ZeehoDisplayConfig(), context: LocalNetworkContext(wifiIP: "127.0.0.1")),
            "127.0.0.1"
        )

        // Live UDP probe with empty/whitespace DisplayStartConfig.targetIP falls back to cfg.targetIPOverride
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        XCTAssertEqual(withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }, 0)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &boundLen) }
        }
        let probePort = UInt16(bigEndian: boundAddr.sin_port)

        let responderTask = Task.detached {
            var buf = [UInt8](repeating: 0, count: 1024)
            var peerAddr = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&pfd, 1, 1_500) > 0 {
                let n = withUnsafeMutablePointer(to: &peerAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &peerLen) }
                }
                if n > 0, let frame = try? ZeehoPXCProtocol.decodeFrame(Data(buf.prefix(n))),
                   let req = ZeehoPXCProtocol.decodeProbeRequest(frame.payload) {
                    let reply = [UInt8](ZeehoPXCProtocol.encodeProbeReply(ZeehoProbeReply(status: 0, hwCaps: 0x0003, dashIPv4: "127.0.0.1", nonce: req.nonce)))
                    _ = reply.withUnsafeBytes { raw in
                        withUnsafePointer(to: &peerAddr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.sendto(fd, raw.baseAddress, reply.count, 0, $0, peerLen) }
                        }
                    }
                }
            }
        }

        let plugin = ZeehoDisplayPlugin(
            config: ZeehoDisplayConfig(probePort: probePort, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1")
        )
        let reached = await plugin.probeReachability(
            context: LocalNetworkContext(wifiIP: "127.0.0.1"),
            config: DisplayStartConfig(localIP: "127.0.0.1", targetIP: "   ", screenProfile: ZeehoScreenProfiles.ae6_1024x484, allowReusePort: true)
        )
        await responderTask.value
        XCTAssertTrue(reached)

        // start(config:) on fresh plugin must not store localIP as targetIPOverride
        let lanPlugin = ZeehoDisplayPlugin()
        lanPlugin.start(config: DisplayStartConfig(localIP: "192.168.8.42", targetIP: "192.168.8.42", screenProfile: ZeehoScreenProfiles.ae6_1024x484))
        XCTAssertNil(lanPlugin.currentConfig.targetIPOverride)
        lanPlugin.stop()
    }

    func testStartConfigHonorsDecodedZeehoScreenProfileOverStaleDisplayStartProfile() throws {
        let plugin = ZeehoDisplayPlugin(config: ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, allowReusePort: true))
        defer { plugin.stop() }

        let compactCfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, screenProfileID: "display.zeeho.480x272", allowReusePort: true)
        let cfgData = try XCTUnwrap(compactCfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            pluginConfigData: cfgData
        ))
        XCTAssertEqual(plugin.currentScreenProfile.id, "display.zeeho.480x272")
        XCTAssertEqual(plugin.currentScreenProfile.width, 480)
        XCTAssertEqual(plugin.currentScreenProfile.height, 272)

        // When pluginConfigData is nil, explicit DisplayStartConfig.screenProfile is still honored
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.variant800x400,
            pluginConfigData: nil
        ))
        XCTAssertEqual(plugin.currentScreenProfile.width, 800)
        XCTAssertEqual(plugin.currentScreenProfile.height, 400)
    }

    func testCrossInstanceStopThenStartFixedPortsWhilePullFrameStallsNoEADDRINUSE() async throws {
        // Reserve 3 distinct free localhost ports
        let probeL1 = try ZeehoTCPListener(localIP: "127.0.0.1", port: 0, allowReusePort: false)
        let probeL2 = try ZeehoTCPListener(localIP: "127.0.0.1", port: 0, allowReusePort: false)
        let probeL3 = try ZeehoTCPListener(localIP: "127.0.0.1", port: 0, allowReusePort: false)
        let fixedPorts = (stream: probeL1.actualPort, auxCtrl: probeL2.actualPort, auxStatus: probeL3.actualPort)
        probeL1.close()
        probeL2.close()
        probeL3.close()

        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: fixedPorts.stream,
            auxControlPort: fixedPorts.auxCtrl,
            auxStatusPort: fixedPorts.auxStatus,
            allowReusePort: false
        )
        let cfgData = try XCTUnwrap(cfg.encodedData())
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            allowReusePort: false,
            pluginConfigData: cfgData
        )

        let p1 = ZeehoDisplayPlugin(config: cfg)
        let p1Ready = expectation(description: "p1 listening")
        let p1InPull = expectation(description: "p1 stalled in onPullFrameRequested")
        let box1 = LockedBox<(ready: Bool, pulled: Bool)>((false, false))
        p1.onStatsChanged = { stats in
            if box1.withLock({ guard stats.isRunning, !$0.ready else { return false }; $0.ready = true; return true }) {
                p1Ready.fulfill()
            }
        }
        p1.onPullFrameRequested = {
            if box1.withLock({ guard !$0.pulled else { return false }; $0.pulled = true; return true }) {
                p1InPull.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.08)
            return nil
        }
        p1.start(config: startCfg)
        await fulfillment(of: [p1Ready], timeout: 3.0)

        let client = try LoopbackTCPClient(port: fixedPorts.stream)
        defer { client.close() }
        try client.send(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 1, flags: 0x01)))
        await fulfillment(of: [p1InPull], timeout: 3.0)

        // Immediately stop p1 while p1.queue is stalled, then start p2 on the exact same fixed ports
        let p2 = ZeehoDisplayPlugin(config: cfg)
        defer { p2.stop() }
        let p2Done = expectation(description: "p2 started or conflicted")
        let box2 = LockedBox<Bool>(false)
        p2.onStatsChanged = { stats in
            if (stats.isRunning || stats.portConflictDetected),
               box2.withLock({ guard !$0 else { return false }; $0 = true; return true }) {
                p2Done.fulfill()
            }
        }
        p1.stop()
        p2.start(config: startCfg)
        await fulfillment(of: [p2Done], timeout: 3.0)

        XCTAssertFalse(p2.currentStats.portConflictDetected)
        XCTAssertTrue(p2.currentStats.isRunning)
    }

    func testStreamChannelDisconnectClearsDemandActiveWhileAuxRemainsOpen() async throws {
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, allowReusePort: true)
        let plugin = ZeehoDisplayPlugin(config: cfg)
        defer { plugin.stop() }

        let readyExp = expectation(description: "ready")
        let demandTrueExp = expectation(description: "demand true")
        let demandFalseExp = expectation(description: "demand false on stream disconnect")
        let box = LockedBox<(ready: Bool, sawTrue: Bool, sawFalseAfterTrue: Bool)>((false, false, false))

        plugin.onStatsChanged = { stats in
            if box.withLock({ guard stats.isRunning, plugin.listeningPorts != nil, !$0.ready else { return false }; $0.ready = true; return true }) {
                readyExp.fulfill()
            }
        }
        plugin.onDemandChanged = { active in
            let event = box.withLock { state -> Int in
                if active && !state.sawTrue {
                    state.sawTrue = true
                    return 1
                }
                if !active && state.sawTrue && !state.sawFalseAfterTrue {
                    state.sawFalseAfterTrue = true
                    return 2
                }
                return 0
            }
            if event == 1 { demandTrueExp.fulfill() }
            if event == 2 { demandFalseExp.fulfill() }
        }
        plugin.onPullFrameRequested = { nil }

        let cfgData = try XCTUnwrap(cfg.encodedData())
        plugin.start(config: DisplayStartConfig(localIP: "127.0.0.1", targetIP: "127.0.0.1", screenProfile: ZeehoScreenProfiles.ae6_1024x484, allowReusePort: true, pluginConfigData: cfgData))
        await fulfillment(of: [readyExp], timeout: 3.0)

        let ports = try XCTUnwrap(plugin.listeningPorts)
        let auxClient = try LoopbackTCPClient(port: ports.auxControl)
        defer { auxClient.close() }
        var streamClient: LoopbackTCPClient? = try LoopbackTCPClient(port: ports.stream)
        defer { streamClient?.close() }

        try auxClient.send(ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: 1, sequence: 1)))
        try streamClient?.send(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 1)))
        await fulfillment(of: [demandTrueExp], timeout: 3.0)
        XCTAssertTrue(plugin.acceptsVideoFrames)

        // Close stream socket while auxClient stays open
        streamClient?.close()
        streamClient = nil
        await fulfillment(of: [demandFalseExp], timeout: 3.0)
        XCTAssertFalse(plugin.acceptsVideoFrames)
        XCTAssertTrue(plugin.currentStats.isRunning)
        XCTAssertTrue(plugin.currentStats.dashboardConnected)
    }

    func testStartWithoutPriorStopEmitsOnDemandChangedFalseWhenPreviouslyActive() async throws {
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, allowReusePort: true)
        let plugin = ZeehoDisplayPlugin(config: cfg)
        defer {
            plugin.onStatsChanged = nil
            plugin.onDemandChanged = nil
            plugin.onScreenProfileChanged = nil
            plugin.onPullFrameRequested = nil
            plugin.onLog = nil
            plugin.stop()
        }

        let readyExp = expectation(description: "ready")
        let demandTrueExp = expectation(description: "demand true")
        let demandResetExp = expectation(description: "demand false on restart")
        let box = LockedBox<(ready: Bool, armedResetCheck: Bool, gotTrue: Bool, gotResetFalse: Bool)>((false, false, false, false))

        plugin.onStatsChanged = { [weak plugin] stats in
            guard let plugin else { return }
            if box.withLock({ guard stats.isRunning, plugin.listeningPorts != nil, !$0.ready else { return false }; $0.ready = true; return true }) {
                readyExp.fulfill()
            }
        }
        plugin.onDemandChanged = { active in
            let event = box.withLock { state -> Int in
                if active && !state.gotTrue {
                    state.gotTrue = true
                    return 1
                }
                if !active && state.armedResetCheck && !state.gotResetFalse {
                    state.gotResetFalse = true
                    return 2
                }
                return 0
            }
            if event == 1 { demandTrueExp.fulfill() }
            if event == 2 { demandResetExp.fulfill() }
        }

        let cfgData = try XCTUnwrap(cfg.encodedData())
        let startCfg = DisplayStartConfig(localIP: "127.0.0.1", targetIP: "127.0.0.1", screenProfile: ZeehoScreenProfiles.ae6_1024x484, allowReusePort: true, pluginConfigData: cfgData)
        plugin.start(config: startCfg)
        await fulfillment(of: [readyExp], timeout: 3.0)

        let ports = try XCTUnwrap(plugin.listeningPorts)
        let streamClient = try LoopbackTCPClient(port: ports.stream)
        defer { streamClient.close() }
        try streamClient.send(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 1)))
        await fulfillment(of: [demandTrueExp], timeout: 3.0)

        box.withLock { $0.armedResetCheck = true }
        plugin.start(config: startCfg)
        await fulfillment(of: [demandResetExp], timeout: 3.0)
        XCTAssertFalse(plugin.acceptsVideoFrames)
    }

    func testAssemblerResyncsAfterFalseMagicControlFrameWithLargeLength() throws {
        // False-magic header for probeDiscovery (0x0001) claiming 4_000_000 bytes (no CRC)
        let falseMagicControl4MB = Data([0x50, 0x58, 0x01, 0x00, 0x00, 0x01, 0x00, 0x3D, 0x09, 0x00])
        let invalidChannel = Data([0x50, 0x58, 0x01, 0x09, 0x00, 0x01, 0x00, 0x00, 0x00, 0x05])
        let unknownOpcode = Data([0x50, 0x58, 0x01, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00, 0x05])
        let validFrame = ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: 99, flags: 0x02))

        let combined = falseMagicControl4MB + invalidChannel + unknownOpcode + validFrame
        let assembler = ZeehoPXCFrameAssembler()
        let decodedAll = assembler.feed(combined)
        XCTAssertEqual(decodedAll.count, 1)
        XCTAssertEqual(decodedAll.first?.commandID, ZeehoPXCCommandID.framePull.rawValue)

        // Also test 1-byte feeding
        let byteAssembler = ZeehoPXCFrameAssembler()
        var decodedBytewise: [ZeehoPXCFrame] = []
        for byte in [UInt8](combined) {
            decodedBytewise.append(contentsOf: byteAssembler.feed(Data([byte])))
        }
        XCTAssertEqual(decodedBytewise.count, 1)
        XCTAssertEqual(ZeehoPXCProtocol.decodeFramePullRequest(decodedBytewise[0].payload)?.frameSeq, 99)

        // Verify encodeFrame clamps oversized control payload consistently with maxPayloadBytes(for:)
        let oversizedControl = ZeehoPXCProtocol.encodeFrame(
            channel: .control,
            commandID: .probeDiscovery,
            payload: [UInt8](repeating: 0xAA, count: 5_000)
        )
        let parsedOversizedControl = try ZeehoPXCProtocol.decodeFrame(oversizedControl)
        XCTAssertEqual(parsedOversizedControl.payload.count, ZeehoPXCProtocol.maxPayloadBytes(for: .probeDiscovery))
    }

    func testZeehoVideoEncoderConcurrentEncodeAndInvalidateThreadSafety() async {
        let encoder = ZeehoVideoEncoder()
        let w = 160
        let h = 160
        let pixels = Data(repeating: 0x80, count: w * h * 4)
        let frame = DisplayFrame(width: w, height: h, bytesPerRow: w * 4, pixelFormat: .bgra32, timestampUptime: 1.0, pixelData: pixels)

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<12 {
                group.addTask {
                    for step in 0..<5 {
                        _ = encoder.encode(
                            frame: frame,
                            targetWidth: w,
                            targetHeight: h,
                            fps: 30,
                            bitrateBps: 800_000,
                            preferJPEG: (step % 2 == 0),
                            forceKeyframe: (step == 0),
                            nowUptime: Double(idx * 10 + step) * 0.033
                        )
                        if step == 3 {
                            encoder.invalidate()
                        }
                    }
                }
            }
        }
    }

    // MARK: - 13. Tier 5 Hardening Tests (Assembler Concurrency & 0x0010 Profile Preservation)

    func testZeehoPXCFrameAssemblerConcurrentFeedAndResetThreadSafety() async {
        let assembler = ZeehoPXCFrameAssembler()
        let validCap = ZeehoPXCProtocol.encodeCapability(
            ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30),
            includeCRC32: true
        )
        let validPull = ZeehoPXCProtocol.encodeFramePullRequest(
            ZeehoFramePullRequest(frameSeq: 7, flags: 0x01)
        )
        let combined = Data([0xFF, 0x00]) + validCap + Data([0x50, 0x11]) + validPull
        let slicedCombined = (Data([0xAA, 0xBB]) + combined).dropFirst(2)

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for iter in 0..<250 {
                        if (worker + iter) % 11 == 0 {
                            assembler.reset()
                        } else if iter % 3 == 0 {
                            let bytes = [UInt8](combined)
                            let mid = bytes.count / 2
                            _ = assembler.feed(Data(bytes[..<mid]))
                            _ = assembler.feed(Data(bytes[mid...]))
                        } else {
                            _ = assembler.feed(slicedCombined)
                        }
                    }
                }
            }
        }

        assembler.reset()
        let finalFrames = assembler.feed(validCap)
        XCTAssertEqual(finalFrames.count, 1)
        XCTAssertEqual(finalFrames.first?.commandID, ZeehoPXCCommandID.capabilityNegotiation.rawValue)
    }

    func testNegotiatedScreenProfilePreservedAcrossStartUnlessConfiguredProfileChanges() async throws {
        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            screenProfileID: ZeehoScreenProfiles.ae6_1024x484.id,
            targetFPS: 30,
            allowReusePort: true,
            preferJPEG: false
        )
        let plugin = ZeehoDisplayPlugin(config: cfg)
        defer { plugin.stop() }

        let readyExp = expectation(description: "plugin ready")
        let negotiatedExp = expectation(description: "0x0010 negotiated 848x480")
        let box = LockedBox<(ready: Bool, negotiated: Bool)>((false, false))

        plugin.onStatsChanged = { stats in
            if stats.isRunning, plugin.listeningPorts != nil,
               box.withLock({ guard !$0.ready else { return false }; $0.ready = true; return true }) {
                readyExp.fulfill()
            }
        }
        plugin.onScreenProfileChanged = { profile in
            if profile.width == 848 && profile.height == 480,
               box.withLock({ guard !$0.negotiated else { return false }; $0.negotiated = true; return true }) {
                negotiatedExp.fulfill()
            }
        }

        let cfgData = try XCTUnwrap(cfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            allowReusePort: true,
            pluginConfigData: cfgData
        ))
        await fulfillment(of: [readyExp], timeout: 3.0)

        let ports = try XCTUnwrap(plugin.listeningPorts)
        let auxClient = try LoopbackTCPClient(port: ports.auxControl)
        defer { auxClient.close() }
        try auxClient.send(ZeehoPXCProtocol.encodeCapability(
            ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30, topInset: 0)
        ))
        await fulfillment(of: [negotiatedExp], timeout: 3.0)

        XCTAssertTrue(plugin.hasNegotiatedScreenProfile)
        XCTAssertEqual(plugin.configuredScreenProfile.id, ZeehoScreenProfiles.ae6_1024x484.id)
        XCTAssertEqual(plugin.currentScreenProfile.width, 848)
        XCTAssertEqual(plugin.currentScreenProfile.height, 480)

        // Restarting without changing screenProfileID (e.g., preferJPEG / targetFPS edit) preserves 0x0010 profile
        var updatedSameProfileCfg = cfg
        updatedSameProfileCfg.targetFPS = 24
        updatedSameProfileCfg.preferJPEG = true
        let updatedSameData = try XCTUnwrap(updatedSameProfileCfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: plugin.currentScreenProfile,
            targetFPS: 24,
            allowReusePort: true,
            pluginConfigData: updatedSameData
        ))
        XCTAssertTrue(plugin.hasNegotiatedScreenProfile)
        XCTAssertEqual(plugin.currentScreenProfile.width, 848)
        XCTAssertEqual(plugin.currentScreenProfile.height, 480)
        XCTAssertEqual(plugin.currentConfig.targetFPS, 24)
        XCTAssertTrue(plugin.currentConfig.preferJPEG)

        // Changing configured screenProfileID resets negotiated flag and applies the new configured profile
        var changedProfileCfg = updatedSameProfileCfg
        changedProfileCfg.screenProfileID = ZeehoScreenProfiles.compact480x272.id
        let changedProfileData = try XCTUnwrap(changedProfileCfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.compact480x272,
            targetFPS: 24,
            allowReusePort: true,
            pluginConfigData: changedProfileData
        ))
        XCTAssertFalse(plugin.hasNegotiatedScreenProfile)
        XCTAssertEqual(plugin.configuredScreenProfile.id, ZeehoScreenProfiles.compact480x272.id)
        XCTAssertEqual(plugin.currentScreenProfile.width, 480)
        XCTAssertEqual(plugin.currentScreenProfile.height, 272)
    }
}
