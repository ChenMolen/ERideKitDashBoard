// SPDX-License-Identifier: GPL-3.0-or-later
import CoreVideo
import Darwin
import ERideDomain
import Foundation
import XCTest
@testable import PluginDisplayOpenCast

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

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

    init(port: UInt16, receiveBufferBytes: Int32? = nil) throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if let receiveBufferBytes {
            var rcv = receiveBufferBytes
            _ = setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout.size(ofValue: rcv)))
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
            let err = errno
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        self.fd = sock
    }

    deinit {
        close()
    }

    func send(_ bytes: [UInt8]) throws {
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

    func receive(timeoutMs: Int32 = 1_500, maxBytes: Int = 65_536) -> [UInt8] {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pfd, 1, timeoutMs) > 0 else { return [] }
        var buf = [UInt8](repeating: 0, count: maxBytes)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return [] }
        return Array(buf.prefix(n))
    }

    func receiveUntil(timeoutSeconds: TimeInterval = 2.0, predicate: ([UInt8]) -> Bool) -> [UInt8] {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var acc: [UInt8] = []
        while Date() < deadline {
            if predicate(acc) { return acc }
            let remainingMs = max(10, Int32(deadline.timeIntervalSinceNow * 1000))
            let chunk = receive(timeoutMs: min(200, remainingMs))
            if chunk.isEmpty {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let rc = Darwin.poll(&pfd, 1, 10)
                if rc > 0 && (pfd.revents & Int16(POLLHUP | POLLERR)) != 0 {
                    break
                }
                continue
            }
            acc.append(contentsOf: chunk)
            if predicate(acc) { return acc }
        }
        return acc
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }
}

final class PluginDisplayOpenCastTests: XCTestCase {
    // MARK: - 1. Descriptor & Configuration Presets + Lossy Codable

    func testDescriptorAndConfigDefaultsAndLossyDecoding() throws {
        XCTAssertEqual(OpenCastDisplayPlugin.pluginID, "display.open_cast")
        XCTAssertEqual(OpenCastDisplayPlugin.settingsDescriptor.slotKind, .displayOutput)
        XCTAssertFalse(OpenCastDisplayPlugin.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(OpenCastDisplayPlugin.settingsDescriptor.supportsDedicatedSettingsSheet)

        let defaults = OpenCastDisplayConfig()
        XCTAssertEqual(defaults.port, 8848)
        XCTAssertNotEqual(defaults.port, 8080)
        XCTAssertEqual(defaults.screenProfileID, "screen.848x480")
        XCTAssertEqual(defaults.targetFPS, 15)
        XCTAssertEqual(defaults.jpegQuality, 0.78, accuracy: 0.0001)
        XCTAssertTrue(defaults.idleFrameGateEnabled)
        XCTAssertFalse(defaults.allowReusePort)

        // Port clamping: 0 preserved, 1...1023 -> 8848, 1024...65535 preserved
        XCTAssertEqual(OpenCastDisplayConfig(port: 0).port, 0)
        XCTAssertEqual(OpenCastDisplayConfig(port: 80).port, 8848)
        XCTAssertEqual(OpenCastDisplayConfig(port: 1023).port, 8848)
        XCTAssertEqual(OpenCastDisplayConfig(port: 8849).port, 8849)
        XCTAssertEqual(OpenCastDisplayConfig(targetFPS: 0).targetFPS, 1)
        XCTAssertEqual(OpenCastDisplayConfig(targetFPS: 999).targetFPS, 60)
        XCTAssertEqual(OpenCastDisplayConfig(jpegQuality: .nan).jpegQuality, 0.78, accuracy: 0.0001)
        XCTAssertEqual(OpenCastDisplayConfig(jpegQuality: 0.01).jpegQuality, 0.2, accuracy: 0.0001)
        XCTAssertEqual(OpenCastDisplayConfig(jpegQuality: 2.0).jpegQuality, 0.95, accuracy: 0.0001)

        // All 4 DashScreenProfiles presets + shorthand aliases
        for (id, w, h) in [
            ("screen.480x272", 480, 272),
            ("480x272", 480, 272),
            ("screen.848x480", 848, 480),
            ("848x480", 848, 480),
            ("screen.1024x600", 1024, 600),
            ("1024x600", 1024, 600),
            ("screen.1024x480", 1024, 480),
            ("1024x480", 1024, 480),
        ] {
            let resolved = OpenCastDisplayConfig(screenProfileID: id).resolvedScreenProfile
            XCTAssertEqual(resolved.width, w)
            XCTAssertEqual(resolved.height, h)
        }

        // Custom width x height & customScreenProfile
        let customWH = OpenCastDisplayConfig(customWidth: 1280, customHeight: 720).resolvedScreenProfile
        XCTAssertEqual(customWH.width, 1280)
        XCTAssertEqual(customWH.height, 720)

        let customProfile = DashScreenProfile(id: "custom.bar", displayName: "Bar", width: 1200, height: 400, maxFps: 45)
        let customCfg = OpenCastDisplayConfig(customScreenProfile: customProfile)
        XCTAssertEqual(customCfg.resolvedScreenProfile.id, "custom.bar")
        XCTAssertEqual(customCfg.resolvedScreenProfile.width, 1200)
        XCTAssertEqual(customCfg.resolvedScreenProfile.height, 400)

        // Lossy JSON decoding with corrupt fields & non-zero startIndex Data slice
        let corruptJSON = Data("""
        {"port":70000,"targetFPS":999,"jpegQuality":null,"screenProfileID":"1024x600","idleFrameGateEnabled":false}
        """.utf8)
        let sliced = (Data([0xAA, 0xBB]) + corruptJSON).dropFirst(2)
        let decoded = try XCTUnwrap(OpenCastDisplayConfig.decode(from: sliced))
        XCTAssertEqual(decoded.port, 8848)
        XCTAssertEqual(decoded.targetFPS, 60)
        XCTAssertEqual(decoded.jpegQuality, 0.78, accuracy: 0.0001)
        XCTAssertEqual(decoded.resolvedScreenProfile.width, 1024)
        XCTAssertEqual(decoded.resolvedScreenProfile.height, 600)
        XCTAssertFalse(decoded.idleFrameGateEnabled)

        let badPortJSON = Data("{\"port\":80,\"customWidth\":99999,\"customHeight\":2}".utf8)
        let decodedBad = try XCTUnwrap(OpenCastDisplayConfig.decode(from: badPortJSON))
        XCTAssertEqual(decodedBad.port, 8848)
        XCTAssertEqual(decodedBad.customWidth, 4096)
        XCTAssertEqual(decodedBad.customHeight, 16)
    }

    // MARK: - 2. Deterministic RFC 6455 Handshake & HTTP Parsing Vectors

    func testRFC6455HandshakeAndHTTPParsingVectors() throws {
        // RFC 6455 §4.2.2 vectors
        XCTAssertEqual(
            OpenCastHTTPWebSocket.webSocketAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        )
        XCTAssertEqual(
            OpenCastHTTPWebSocket.webSocketAcceptKey(for: "  x3JJHMbDL1EzLkh9GBhXDw==  "),
            "HSmrc0sMlYUkAGmm5OPpG2HaGWk="
        )
        XCTAssertNil(OpenCastHTTPWebSocket.webSocketAcceptKey(for: "not-16-bytes"))
        XCTAssertNil(OpenCastHTTPWebSocket.webSocketAcceptKey(for: "!!!"))

        let validUpgrade = [
            "GET /ws HTTP/1.1",
            "Host: 192.168.1.42:8848",
            "upgrade: WebSocket",
            "connection: keep-alive, Upgrade",
            "Sec-WebSocket-Key:  dGhlIHNhbXBsZSBub25jZQ== ",
            "Sec-WebSocket-Version: 13",
            "",
            "",
        ].joined(separator: "\r\n")
        let slicedReq = (Data([0xDE, 0xAD]) + Data(validUpgrade.utf8)).dropFirst(2)
        guard case .parsed(let req, let rem) = OpenCastHTTPParser.parse(slicedReq) else {
            return XCTFail("Expected parsed HTTP request")
        }
        XCTAssertTrue(rem.isEmpty)
        XCTAssertEqual(req.path, "/ws")
        XCTAssertEqual(
            OpenCastHTTPWebSocket.validateWebSocketUpgrade(req),
            .accepted(acceptKey: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        )

        // Wrong method -> 405
        let postUpgrade = validUpgrade.replacingOccurrences(of: "GET /ws", with: "POST /ws")
        if case .parsed(let r, _) = OpenCastHTTPParser.parse(Data(postUpgrade.utf8)),
           case .rejected(let status, _, _) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(r) {
            XCTAssertEqual(status, 405)
        } else {
            XCTFail("Expected 405 for POST /ws")
        }

        // Wrong version -> 426
        let badVersion = validUpgrade.replacingOccurrences(of: "Sec-WebSocket-Version: 13", with: "Sec-WebSocket-Version: 8")
        if case .parsed(let r, _) = OpenCastHTTPParser.parse(Data(badVersion.utf8)),
           case .rejected(let status, _, let headers) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(r) {
            XCTAssertEqual(status, 426)
            XCTAssertEqual(headers.first?.0, "Sec-WebSocket-Version")
            XCTAssertEqual(headers.first?.1, "13")
        } else {
            XCTFail("Expected 426 for version 8")
        }

        // Missing/invalid key -> 400
        let badKey = validUpgrade.replacingOccurrences(of: "dGhlIHNhbXBsZSBub25jZQ==", with: "AAAA")
        if case .parsed(let r, _) = OpenCastHTTPParser.parse(Data(badKey.utf8)),
           case .rejected(let status, _, _) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(r) {
            XCTAssertEqual(status, 400)
        } else {
            XCTFail("Expected 400 for short key")
        }

        // Header > 16_384 bytes -> 431
        let hugeHeader = "GET /ws HTTP/1.1\r\nHost: localhost\r\nX-Pad: " + String(repeating: "A", count: 16_400) + "\r\n\r\n"
        if case .error(let status, _) = OpenCastHTTPParser.parse(Data(hugeHeader.utf8)) {
            XCTAssertEqual(status, 431)
        } else {
            XCTFail("Expected 431 for oversized header")
        }

        // Malformed request line -> 400
        if case .error(let status, _) = OpenCastHTTPParser.parse(Data("GARBAGE\r\n\r\n".utf8)) {
            XCTAssertEqual(status, 400)
        } else {
            XCTFail("Expected 400 for malformed HTTP")
        }
    }

    // MARK: - 3. RFC 6455 Frame Vectors, Fragmentation, Slice Safety & Rejections

    func testRFC6455WireVectorsAndSliceSafety() throws {
        let decoder = OpenCastWebSocketStreamDecoder()

        // 1. Masked Text "hello"
        let textHex = try XCTUnwrap(HexHelper.decode("81 85 37 FA 21 3D 5F 9F 4D 51 58"))
        let textSlice = (Data([0xAA, 0xBB]) + textHex).dropFirst(2)
        let textFrames = try decoder.feed(textSlice)
        XCTAssertEqual(textFrames.count, 1)
        XCTAssertEqual(textFrames[0].opcode, .text)
        XCTAssertEqual(String(bytes: textFrames[0].payload, encoding: .utf8), "hello")

        // 2. Masked Ping -> Server Pong
        let pingHex = try XCTUnwrap(HexHelper.decode("89 84 12 34 56 78 13 36 55 7C"))
        let pingFrames = try decoder.feed(pingHex)
        XCTAssertEqual(pingFrames.count, 1)
        XCTAssertEqual(pingFrames[0].opcode, .ping)
        XCTAssertEqual(pingFrames[0].payload, [0x01, 0x02, 0x03, 0x04])
        let pongBytes = OpenCastHTTPWebSocket.encodeServerPongFrame(pingFrames[0].payload)
        XCTAssertEqual(Data(pongBytes), HexHelper.decode("8A 04 01 02 03 04"))

        // 3. Masked Close (1000 + "bye") -> Server Close (1000)
        let closeHex = try XCTUnwrap(HexHelper.decode("88 85 AA BB CC DD A9 53 AE A4 CF"))
        let closeFrames = try decoder.feed(closeHex)
        XCTAssertEqual(closeFrames.count, 1)
        XCTAssertEqual(closeFrames[0].opcode, .close)
        XCTAssertEqual(Array(closeFrames[0].payload.prefix(2)), [0x03, 0xE8])
        XCTAssertEqual(Data(OpenCastHTTPWebSocket.encodeServerCloseFrame(code: 1000)), HexHelper.decode("88 02 03 E8"))

        // 4. Masked 16-bit Binary (126 bytes of 0x41)
        let bin16Prefix = try XCTUnwrap(HexHelper.decode("82 FE 00 7E 01 02 03 04"))
        let mask: [UInt8] = [0x01, 0x02, 0x03, 0x04]
        var maskedPayload126 = [UInt8](repeating: 0x41, count: 126)
        for i in maskedPayload126.indices { maskedPayload126[i] ^= mask[i & 3] }
        let bin16Frames = try decoder.feed(bin16Prefix + Data(maskedPayload126))
        XCTAssertEqual(bin16Frames.count, 1)
        XCTAssertEqual(bin16Frames[0].opcode, .binary)
        XCTAssertEqual(bin16Frames[0].payload, [UInt8](repeating: 0x41, count: 126))

        // 5. Server unmasked Binary 7-bit, 16-bit (300B), and 64-bit (65_536B)
        let jpeg6 = try XCTUnwrap(HexHelper.decode("FF D8 FF E0 FF D9"))
        XCTAssertEqual(OpenCastHTTPWebSocket.encodeServerBinaryFrame(jpeg6), HexHelper.decode("82 06 FF D8 FF E0 FF D9"))

        let payload300 = [UInt8](repeating: 0x5A, count: 300)
        let encoded300 = OpenCastHTTPWebSocket.encodeServerFrame(opcode: .binary, payload: payload300)
        XCTAssertEqual(Array(encoded300.prefix(4)), [0x82, 0x7E, 0x01, 0x2C])
        XCTAssertEqual(encoded300.count, 304)

        let payload65k = [UInt8](repeating: 0xAA, count: 65_536)
        let encoded65k = OpenCastHTTPWebSocket.encodeServerFrame(opcode: .binary, payload: payload65k)
        XCTAssertEqual(
            Array(encoded65k.prefix(10)),
            [0x82, 0x7F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00]
        )
        XCTAssertEqual(encoded65k.count, 65_546)

        // 6. 1-byte and 3-byte TCP fragmentation + coalescing + interleaved Ping inside fragmented frame
        let fragDecoder = OpenCastWebSocketStreamDecoder()
        let fragPart1: [UInt8] = [0x01, 0x82, 0x10, 0x20, 0x30, 0x40, UInt8(ascii: "H") ^ 0x10, UInt8(ascii: "i") ^ 0x20]
        let interleavedPing = [UInt8](pingHex)
        let fragPart2: [UInt8] = [0x80, 0x81, 0x11, 0x22, 0x33, 0x44, UInt8(ascii: "!") ^ 0x11]
        let stream = fragPart1 + interleavedPing + fragPart2

        var collected: [OpenCastWebSocketFrame] = []
        var offset = 0
        while offset < stream.count {
            let step = (offset % 2 == 0) ? 1 : 3
            let end = min(stream.count, offset + step)
            collected.append(contentsOf: try fragDecoder.feed(bytes: Array(stream[offset..<end])))
            offset = end
        }
        XCTAssertEqual(collected.count, 2)
        XCTAssertEqual(collected[0].opcode, .ping)
        XCTAssertEqual(collected[1].opcode, .text)
        XCTAssertEqual(String(bytes: collected[1].payload, encoding: .utf8), "Hi!")
    }

    func testRFC6455MalformedClientFrameRejections() throws {
        let invalidCases: [(String, UInt16)] = [
            ("81 05 68 65 6C 6C 6F", 1002),                               // Unmasked client frame
            ("C1 85 37 FA 21 3D 5F 9F 4D 51 58", 1002),                   // RSV1 = 1
            ("09 80 00 00 00 00", 1002),                                  // Fragmented Ping
            ("89 FE 00 7E 01 02 03 04", 1002),                            // 126-byte Ping
            ("83 80 01 02 03 04", 1002),                                  // Reserved opcode 0x3
            ("82 FF 80 00 00 00 00 00 00 01 01 02 03 04 00", 1002),       // 64-bit MSB = 1
            ("82 FF 00 00 00 00 01 00 00 00 01 02 03 04", 1009),          // Payload > 64 KiB
        ]

        for (hex, expectedCode) in invalidCases {
            let decoder = OpenCastWebSocketStreamDecoder()
            let bytes = try XCTUnwrap(HexHelper.decode(hex))
            do {
                _ = try decoder.feed(bytes)
                XCTFail("Expected protocol error for \(hex)")
            } catch OpenCastWebSocketDecodeError.protocolError(let code, _) {
                XCTAssertEqual(code, expectedCode, "Unexpected close code for \(hex)")
            }
        }
    }

    // MARK: - 4. OpenCastCommandPolicy & Pixel Extraction Slice Safety

    func testCommandGuardPolicyMatrixAndPixelExtractionSlices() throws {
        let policy = OpenCastCommandPolicy()
        XCTAssertEqual(policy.policyID, "guard.open_cast")

        let binaryFrame = OpenCastHTTPWebSocket.encodeServerBinaryFrame(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let binarySlice = (Data([0xDE, 0xAD]) + binaryFrame).dropFirst(2)
        let pongFrame = Data(OpenCastHTTPWebSocket.encodeServerPongFrame([0x01, 0x02]))
        let closeFrame = Data(OpenCastHTTPWebSocket.encodeServerCloseFrame(code: 1000))
        let pingFrame = Data(OpenCastHTTPWebSocket.encodeServerFrame(opcode: .ping, payload: [0x01]))
        let maskedFrame = try XCTUnwrap(HexHelper.decode("81 85 37 FA 21 3D 5F 9F 4D 51 58"))
        let rsvFrame = Data([0xC2, 0x01, 0x00])
        let truncated = Data([0x82, 0x7E, 0x00])

        XCTAssertFalse(policy.validateOutbound(binarySlice, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(pingFrame, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(policy.validateOutbound(pongFrame, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(policy.validateOutbound(closeFrame, permission: .readOnlyTelemetry).isAllowed)

        XCTAssertTrue(policy.validateOutbound(binarySlice, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertTrue(policy.validateOutbound(binarySlice, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(maskedFrame, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(rsvFrame, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(truncated, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(Data(), permission: .explicitUserPairing).isAllowed)

        // Pixel extraction slice safety (.rgba32 -> .bgra32 swizzle and .bgra32)
        let rgbaBytes = Data([0x11, 0x22, 0x33, 0xFF] + [0x44, 0x55, 0x66, 0xFF])
        let rgbaSlice = (Data([0xDE, 0xAD]) + rgbaBytes).dropFirst(2)
        let rgbaFrame = DisplayFrame(
            width: 2,
            height: 1,
            bytesPerRow: 8,
            pixelFormat: .rgba32,
            timestampUptime: 1.0,
            pixelData: rgbaSlice
        )
        let pb = try XCTUnwrap(OpenCastJPEGEncoder.extractPixelBuffer(from: rgbaFrame))
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self))
        XCTAssertEqual(base[0], 0x33) // B
        XCTAssertEqual(base[1], 0x22) // G
        XCTAssertEqual(base[2], 0x11) // R
        XCTAssertEqual(base[3], 0xFF) // A
        XCTAssertEqual(base[4], 0x66)
        XCTAssertEqual(base[5], 0x55)
        XCTAssertEqual(base[6], 0x44)
        XCTAssertEqual(base[7], 0xFF)

        // Overflow guard
        let overflowFrame = DisplayFrame(
            width: Int.max / 2,
            height: 2,
            bytesPerRow: Int.max,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: rgbaSlice
        )
        XCTAssertNil(OpenCastJPEGEncoder.extractPixelBuffer(from: overflowFrame))
    }

    // MARK: - 5. Network Context Collision Filtering

    func testMatchesNetworkContextCollisionRejections() {
        let plugin = OpenCastDisplayPlugin()
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext()))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "not-an-ip")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "0.0.0.0")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "127.0.0.1")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "169.254.12.34")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.169.2")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.49.10")))
        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.1.42")))
        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(fallbackIP: "172.20.10.2")))
        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(allIPv4Addresses: ["10.0.0.15"])))
    }

    // MARK: - 6. EADDRINUSE Conflict Detection & Rapid Restart

    func testPortConflictDetectedAndRapidFixedPortRestart() async throws {
        // Reserve a free port, hold it open to trigger EADDRINUSE
        let occupier = try OpenCastTCPListener(localIP: "127.0.0.1", port: 0, allowReusePort: false)
        let occupiedPort = occupier.actualPort

        let plugin = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: occupiedPort, allowReusePort: false))
        defer { plugin.stop() }

        let conflictExp = expectation(description: "port conflict detected")
        let demandFalseExp = expectation(description: "demand false on conflict")
        let box = LockedBox<(conflicted: Bool, demandFalse: Bool)>((false, false))
        plugin.onStatsChanged = { stats in
            if stats.portConflictDetected,
               box.withLock({ guard !$0.conflicted else { return false }; $0.conflicted = true; return true }) {
                conflictExp.fulfill()
            }
        }
        plugin.onDemandChanged = { active in
            if !active,
               box.withLock({ guard !$0.demandFalse else { return false }; $0.demandFalse = true; return true }) {
                demandFalseExp.fulfill()
            }
        }

        let cfgData = try XCTUnwrap(OpenCastDisplayConfig(port: occupiedPort, allowReusePort: false).encodedData())
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            allowReusePort: false,
            pluginConfigData: cfgData
        )
        plugin.start(config: startCfg)
        await fulfillment(of: [conflictExp, demandFalseExp], timeout: 3.0)
        XCTAssertTrue(plugin.currentStats.portConflictDetected)
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.acceptsVideoFrames)

        // Release occupier, test rapid p1.stop() -> p2.start() on same fixed port
        occupier.close()
        plugin.stop()

        let p1 = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: occupiedPort, allowReusePort: false))
        let p1Ready = expectation(description: "p1 running")
        let p1Box = LockedBox<Bool>(false)
        p1.onStatsChanged = { stats in
            if stats.isRunning, p1Box.withLock({ guard !$0 else { return false }; $0 = true; return true }) {
                p1Ready.fulfill()
            }
        }
        p1.start(config: startCfg)
        await fulfillment(of: [p1Ready], timeout: 3.0)
        XCTAssertTrue(p1.acceptsVideoFrames)

        // Immediate stop -> start without sleeping
        let p2 = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: occupiedPort, allowReusePort: false))
        defer { p2.stop() }
        let p2Ready = expectation(description: "p2 running without EADDRINUSE")
        let p2Box = LockedBox<Bool>(false)
        p2.onStatsChanged = { stats in
            if (stats.isRunning || stats.portConflictDetected),
               p2Box.withLock({ guard !$0 else { return false }; $0 = true; return true }) {
                p2Ready.fulfill()
            }
        }
        p1.stop()
        p2.start(config: startCfg)
        await fulfillment(of: [p2Ready], timeout: 3.0)
        XCTAssertTrue(p2.currentStats.isRunning)
        XCTAssertFalse(p2.currentStats.portConflictDetected)
    }

    func testStartHonorsPluginConfigDataAndEmitsDemandFalseOnRestart() async throws {
        let plugin = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: 0, allowReusePort: true))
        defer { plugin.stop() }

        let customCfg = OpenCastDisplayConfig(
            port: 0,
            screenProfileID: "screen.1024x480",
            targetFPS: 24,
            allowReusePort: true
        )
        let cfgData = try XCTUnwrap(customCfg.encodedData())

        let ready1 = expectation(description: "first start ready")
        let demandResetExp = expectation(description: "demand false emitted on restart without prior stop")
        let box = LockedBox<(ready: Bool, armedReset: Bool, gotResetFalse: Bool)>((false, false, false))

        plugin.onStatsChanged = { stats in
            if stats.isRunning,
               box.withLock({ guard !$0.ready else { return false }; $0.ready = true; return true }) {
                ready1.fulfill()
            }
        }
        plugin.onDemandChanged = { active in
            if !active,
               box.withLock({ guard $0.armedReset, !$0.gotResetFalse else { return false }; $0.gotResetFalse = true; return true }) {
                demandResetExp.fulfill()
            }
        }

        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.compact480x272,
            targetFPS: 24,
            allowReusePort: true,
            pluginConfigData: cfgData
        )
        plugin.start(config: startCfg)
        await fulfillment(of: [ready1], timeout: 3.0)

        XCTAssertEqual(plugin.currentScreenProfile.id, "screen.1024x480")
        XCTAssertEqual(plugin.currentScreenProfile.width, 1024)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 24))

        box.withLock { $0.armedReset = true }
        plugin.start(config: startCfg)
        await fulfillment(of: [demandResetExp], timeout: 3.0)
    }

    // MARK: - 7. Loopback Push-Driven E2E (WS + MJPEG + HTTP Endpoints + Backpressure)

    func testLoopbackEndToEndWebSocketMJPEGAndBackpressure() async throws {
        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: "screen.480x272", targetFPS: 15, allowReusePort: true)
        let plugin = OpenCastDisplayPlugin(config: cfg)
        defer { plugin.stop() }

        let readyExp = expectation(description: "OpenCast listening")
        let connectedExp = expectation(description: "Client connected")
        let congestionExp = expectation(description: "Congestion skip observed")
        let box = LockedBox<(ready: Bool, connected: Bool, congested: Bool)>((false, false, false))

        plugin.onStatsChanged = { stats in
            if stats.isRunning, plugin.listeningPort != nil,
               box.withLock({ guard !$0.ready else { return false }; $0.ready = true; return true }) {
                readyExp.fulfill()
            }
            if stats.dashboardConnected,
               box.withLock({ guard !$0.connected else { return false }; $0.connected = true; return true }) {
                connectedExp.fulfill()
            }
            if stats.skippedCongestionFrames > 0,
               box.withLock({ guard !$0.congested else { return false }; $0.congested = true; return true }) {
                congestionExp.fulfill()
            }
        }

        let cfgData = try XCTUnwrap(cfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.compact480x272,
            targetFPS: 15,
            allowReusePort: true,
            pluginConfigData: cfgData
        ))
        await fulfillment(of: [readyExp], timeout: 3.0)
        let port = try XCTUnwrap(plugin.listeningPort)

        // 1. /frame.jpg before any frame -> 503
        do {
            let http = try LoopbackTCPClient(port: port)
            try http.send(Array("GET /frame.jpg HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            let resp = String(bytes: http.receiveUntil { $0.count >= 12 }, encoding: .utf8) ?? ""
            XCTAssertTrue(resp.hasPrefix("HTTP/1.1 503"), "Expected 503, got \(resp)")
        }

        // 2. GET / HTML5 viewer & GET /health JSON & 404 & HEAD /
        do {
            let htmlClient = try LoopbackTCPClient(port: port)
            try htmlClient.send(Array("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            let resp = String(bytes: htmlClient.receiveUntil {
                (String(bytes: $0, encoding: .utf8) ?? "").contains("</html>")
            }, encoding: .utf8) ?? ""
            XCTAssertTrue(resp.contains("HTTP/1.1 200 OK"))
            XCTAssertTrue(resp.contains("/ws"))
            XCTAssertTrue(resp.contains("/stream"))
            XCTAssertFalse(resp.lowercased().contains("ninebot"))
            XCTAssertFalse(resp.lowercased().contains("zeeho"))
        }

        do {
            let healthClient = try LoopbackTCPClient(port: port)
            try healthClient.send(Array("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            let resp = String(bytes: healthClient.receiveUntil {
                (String(bytes: $0, encoding: .utf8) ?? "").contains("}")
            }, encoding: .utf8) ?? ""
            XCTAssertTrue(resp.contains("HTTP/1.1 200 OK"))
            XCTAssertTrue(resp.contains("\"pluginID\":\"display.open_cast\""))
            XCTAssertTrue(resp.contains("\"isRunning\":true"))
        }

        do {
            let notFoundClient = try LoopbackTCPClient(port: port)
            try notFoundClient.send(Array("GET /missing HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            let resp = String(bytes: notFoundClient.receiveUntil { $0.count >= 12 }, encoding: .utf8) ?? ""
            XCTAssertTrue(resp.hasPrefix("HTTP/1.1 404"))
        }

        // 3. Connect RFC 6455 WebSocket client on /ws
        let wsClient = try LoopbackTCPClient(port: port)
        defer { wsClient.close() }
        let upgradeReq = [
            "GET /ws HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Upgrade: websocket",
            "Connection: keep-alive, Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version: 13",
            "",
            "",
        ].joined(separator: "\r\n")
        try wsClient.send(Array(upgradeReq.utf8))
        let handshakeResp = wsClient.receiveUntil { bytes in
            guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
            return text.contains("\r\n\r\n")
        }
        let handshakeText = String(bytes: handshakeResp, encoding: .utf8) ?? ""
        XCTAssertTrue(handshakeText.contains("101 Switching Protocols"))
        XCTAssertTrue(handshakeText.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))

        // 4. Connect HTTP MJPEG client on /stream
        let mjpegClient = try LoopbackTCPClient(port: port)
        defer { mjpegClient.close() }
        try mjpegClient.send(Array("GET /stream HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
        let mjpegHeaderBytes = mjpegClient.receiveUntil { bytes in
            guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
            return text.contains("\r\n\r\n")
        }
        let mjpegHeaderText = String(bytes: mjpegHeaderBytes, encoding: .utf8) ?? ""
        XCTAssertTrue(mjpegHeaderText.contains("multipart/x-mixed-replace; boundary=frame"))

        await fulfillment(of: [connectedExp], timeout: 3.0)

        // 5. Submit DisplayFrame (sliced .rgba32 pixelData) -> verify WS binary JPEG + MJPEG part
        let w = 64
        let h = 48
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for idx in stride(from: 0, to: rgba.count, by: 4) {
            rgba[idx] = UInt8((idx / 4) & 0xFF)
            rgba[idx + 1] = 0x80
            rgba[idx + 2] = 0x40
            rgba[idx + 3] = 0xFF
        }
        let pixelSlice = (Data([0xAA, 0xBB]) + Data(rgba)).dropFirst(2)
        plugin.submitFrame(DisplayFrame(
            width: w,
            height: h,
            bytesPerRow: w * 4,
            pixelFormat: .rgba32,
            timestampUptime: 1.0,
            pixelData: pixelSlice
        ))

        let clientDecoder = OpenCastWebSocketStreamDecoder(requireMask: false, maxPayloadBytes: 2_000_000)
        var wsFrames: [OpenCastWebSocketFrame] = []
        let wsDeadline = Date().addingTimeInterval(2.5)
        while Date() < wsDeadline && wsFrames.isEmpty {
            let chunk = wsClient.receive(timeoutMs: 150)
            if !chunk.isEmpty {
                wsFrames.append(contentsOf: try clientDecoder.feed(bytes: chunk))
            }
        }
        let binFrame = try XCTUnwrap(wsFrames.first { $0.opcode == .binary })
        XCTAssertGreaterThan(binFrame.payload.count, 4)
        XCTAssertEqual(binFrame.payload.first, 0xFF)
        XCTAssertEqual(binFrame.payload.dropFirst().first, 0xD8)
        XCTAssertEqual(binFrame.payload.suffix(2), [0xFF, 0xD9])

        // Verify MJPEG frame received
        let mjpegPayload = mjpegClient.receiveUntil { bytes in
            bytes.count > 20 && bytes.suffix(4) == [0xFF, 0xD9, 0x0D, 0x0A]
        }
        let mjpegStr = String(decoding: mjpegPayload.prefix(80), as: UTF8.self)
        XCTAssertTrue(mjpegStr.contains("--frame\r\nContent-Type: image/jpeg"))

        // 6. Verify /frame.jpg now returns 200 OK with valid JPEG
        do {
            let snapClient = try LoopbackTCPClient(port: port)
            try snapClient.send(Array("GET /frame.jpg HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            let resp = snapClient.receiveUntil { $0.suffix(2) == [0xFF, 0xD9] }
            XCTAssertTrue((String(bytes: Array(resp.prefix(32)), encoding: .ascii) ?? "").hasPrefix("HTTP/1.1 200 OK"))
            XCTAssertEqual(resp.suffix(2), [0xFF, 0xD9])
        }

        // 7. WS Ping -> Pong and updateRuntime
        let pingHex = try XCTUnwrap(HexHelper.decode("89 84 12 34 56 78 13 36 55 7C"))
        try wsClient.send([UInt8](pingHex))
        var pongFrames: [OpenCastWebSocketFrame] = []
        let pongDeadline = Date().addingTimeInterval(2.0)
        while Date() < pongDeadline && pongFrames.isEmpty {
            let chunk = wsClient.receive(timeoutMs: 100)
            if !chunk.isEmpty {
                pongFrames.append(contentsOf: try clientDecoder.feed(bytes: chunk))
            }
        }
        XCTAssertEqual(pongFrames.first?.opcode, .pong)
        XCTAssertEqual(pongFrames.first?.payload, [0x01, 0x02, 0x03, 0x04])

        plugin.updateRuntime(targetFPS: 30, idleFrameGateEnabled: false)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 30))

        // 8. WS Close -> Close
        let closeHex = try XCTUnwrap(HexHelper.decode("88 85 AA BB CC DD A9 53 AE A4 CF"))
        try wsClient.send([UInt8](closeHex))
        var closeFrames: [OpenCastWebSocketFrame] = []
        let closeDeadline = Date().addingTimeInterval(2.0)
        while Date() < closeDeadline && closeFrames.isEmpty {
            let chunk = wsClient.receive(timeoutMs: 100)
            if !chunk.isEmpty {
                closeFrames.append(contentsOf: try clientDecoder.feed(bytes: chunk))
            }
        }
        XCTAssertEqual(closeFrames.first?.opcode, .close)

        // 9. Slow-client backpressure (tiny SO_RCVBUF, never reads -> skippedCongestionFrames > 0)
        wsClient.close()
        mjpegClient.close()

        let slowClient = try LoopbackTCPClient(port: port, receiveBufferBytes: 1024)
        defer { slowClient.close() }
        try slowClient.send(Array("GET /stream HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
        try? await Task.sleep(nanoseconds: 60_000_000)

        var pb: CVPixelBuffer?
        let lw = 640
        let lh = 360
        XCTAssertEqual(
            CVPixelBufferCreate(kCFAllocatorDefault, lw, lh, kCVPixelFormatType_32BGRA, nil, &pb),
            kCVReturnSuccess
        )
        let noisyBuffer = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(noisyBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(noisyBuffer) {
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let total = CVPixelBufferGetBytesPerRow(noisyBuffer) * lh
            var prng = SeededPRNG(seed: 0x510F_BAAD)
            for idx in 0..<total {
                ptr[idx] = UInt8(truncatingIfNeeded: prng.nextUInt64())
            }
        }
        CVPixelBufferUnlockBaseAddress(noisyBuffer, [])

        for seq in 0..<40 {
            plugin.submitFrame(DisplayFrame(
                width: lw,
                height: lh,
                bytesPerRow: CVPixelBufferGetBytesPerRow(noisyBuffer),
                pixelFormat: .bgra32,
                timestampUptime: Double(seq) * 0.02,
                nativeBuffer: noisyBuffer
            ))
            try? await Task.sleep(nanoseconds: 8_000_000)
            if plugin.currentStats.skippedCongestionFrames > 0 {
                break
            }
        }
        await fulfillment(of: [congestionExp], timeout: 3.0)
        XCTAssertGreaterThan(plugin.currentStats.skippedCongestionFrames, 0)
    }

    // MARK: - 8. Concurrent Start / Stop / SubmitFrame / Deinit Stress

    func testConcurrentStartStopSubmitAndDeinitStress() async {
        let plugin = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: 0, allowReusePort: true))
        defer { plugin.stop() }

        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.compact480x272,
            targetFPS: 15,
            allowReusePort: true
        )
        let frame = DisplayFrame(
            width: 32,
            height: 32,
            bytesPerRow: 128,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: Data(repeating: 0x77, count: 32 * 32 * 4)
        )

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<6 {
                group.addTask {
                    for step in 0..<8 {
                        if step % 3 == 0 {
                            plugin.start(config: startCfg)
                        } else if step % 3 == 1 {
                            plugin.submitFrame(frame)
                            plugin.updateRuntime(targetFPS: 10 + idx, idleFrameGateEnabled: step % 2 == 0)
                        } else {
                            plugin.stop()
                        }
                    }
                }
            }
        }

        plugin.stop()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.acceptsVideoFrames)

        func spawnAndDrop() {
            let ephemeral = OpenCastDisplayPlugin(config: OpenCastDisplayConfig(port: 0, allowReusePort: true))
            ephemeral.start(config: startCfg)
            ephemeral.submitFrame(frame)
        }
        spawnAndDrop()
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    // MARK: - 9. Deterministic 10,000-Iteration SeededPRNG Fuzz Test

    func testDeterministic10000IterationFuzz() {
        var prng = SeededPRNG(seed: 0x2026_1206_CAFE_0CA5)
        let policy = OpenCastCommandPolicy()
        let wsDecoder = OpenCastWebSocketStreamDecoder()

        for iter in 0..<10_000 {
            let count = prng.nextInt(128)
            var raw = prng.nextBytes(count: count)
            if iter % 5 == 0 && count >= 6 {
                raw[0] = (iter % 2 == 0) ? 0x82 : 0x89
                raw[1] = 0x80 | UInt8(min(125, count - 6))
            }

            let data = Data(raw)
            let slice: Data = (raw.count > 2) ? (Data([0xAA, 0xBB]) + data).dropFirst(2) : data

            _ = OpenCastHTTPParser.parse(slice)
            do {
                _ = try wsDecoder.feed(slice)
            } catch {
                wsDecoder.reset()
            }
            if iter % 50 == 0 {
                wsDecoder.reset()
            }
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            _ = policy.validateOutbound(slice, permission: .whitelistedDisplayControl)
            _ = OpenCastDisplayConfig.decode(from: slice)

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
            _ = OpenCastJPEGEncoder.extractPixelBuffer(from: frame)
        }
    }

    func testRuntimeUpdatePreservesActiveListenerAndScreenProfileChangeRestartsCleanly() async throws {
        let initialCfg = OpenCastDisplayConfig(
            port: 0,
            screenProfileID: "screen.848x480",
            targetFPS: 15,
            idleFrameGateEnabled: true,
            allowReusePort: true
        )
        let plugin = OpenCastDisplayPlugin(config: initialCfg)
        defer { plugin.stop() }

        let ready1 = expectation(description: "initial OpenCast listening")
        let box = LockedBox<(ready1: Bool, ready2: Bool, trackRestart: Bool)>((false, false, false))
        let ready2 = expectation(description: "restarted OpenCast listening")

        plugin.onStatsChanged = { stats in
            if stats.isRunning, plugin.listeningPort != nil {
                let event = box.withLock { state -> Int in
                    if !state.ready1 {
                        state.ready1 = true
                        return 1
                    }
                    if state.trackRestart && !state.ready2 {
                        state.ready2 = true
                        return 2
                    }
                    return 0
                }
                if event == 1 { ready1.fulfill() }
                if event == 2 { ready2.fulfill() }
            }
        }

        let initialData = try XCTUnwrap(initialCfg.encodedData())
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: true,
            allowReusePort: true,
            pluginConfigData: initialData
        ))
        await fulfillment(of: [ready1], timeout: 3.0)
        let initialPort = try XCTUnwrap(plugin.listeningPort)
        XCTAssertEqual(plugin.currentScreenProfile.width, 848)

        // Runtime-only FPS/idleFrameGate update keeps the active listening socket intact
        plugin.updateRuntime(targetFPS: 24, idleFrameGateEnabled: false)
        XCTAssertEqual(plugin.listeningPort, initialPort)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 24))
        XCTAssertFalse(plugin.currentConfig.idleFrameGateEnabled)

        // Genuine screenProfileID change restarts cleanly with new screenProfile
        var nextCfg = initialCfg
        nextCfg.screenProfileID = "screen.1024x600"
        nextCfg.targetFPS = 24
        let nextData = try XCTUnwrap(nextCfg.encodedData())
        box.withLock { $0.trackRestart = true }
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.wide1024x600,
            targetFPS: 24,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: nextData
        ))
        await fulfillment(of: [ready2], timeout: 3.0)
        XCTAssertEqual(plugin.currentScreenProfile.width, 1024)
        XCTAssertEqual(plugin.currentScreenProfile.height, 600)
    }

    func testRapidStartSubmitFrameAndStopThreadSafety() async throws {
        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: "screen.480x272", targetFPS: 30, allowReusePort: true)
        let cfgData = try XCTUnwrap(cfg.encodedData())
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.compact480x272,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfgData
        )
        let validFrame = DisplayFrame(
            width: 32,
            height: 24,
            bytesPerRow: 32 * 4,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: Data(repeating: 0x5A, count: 32 * 24 * 4)
        )
        let emptyFrame = DisplayFrame(
            width: 0,
            height: 0,
            bytesPerRow: 0,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: Data()
        )

        let plugin = OpenCastDisplayPlugin(config: cfg)
        defer {
            plugin.onStatsChanged = nil
            plugin.onDemandChanged = nil
            plugin.onScreenProfileChanged = nil
            plugin.onLog = nil
            plugin.stop()
        }

        // Phase 1: Rapid start -> submitFrame -> short sleep overlapping 5ms/8ms pollIO timer -> stop/restart
        for iter in 0..<25 {
            plugin.start(config: startCfg)
            plugin.submitFrame(iter.isMultiple(of: 2) ? validFrame : emptyFrame)
            try? await Task.sleep(nanoseconds: UInt64(4 + (iter % 10)) * 1_000_000)
            if !iter.isMultiple(of: 5) {
                plugin.stop()
            }
        }
        plugin.stop()

        // Phase 2: Concurrent start / submitFrame / broadcast / stop while pollIO timer fires
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for step in 0..<20 {
                        switch (worker + step) % 4 {
                        case 0:
                            plugin.start(config: startCfg)
                        case 1:
                            plugin.submitFrame(validFrame)
                        case 2:
                            plugin.updateRuntime(targetFPS: 15 + worker, idleFrameGateEnabled: step.isMultiple(of: 2))
                            plugin.submitFrame(emptyFrame)
                        default:
                            plugin.stop()
                        }
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                }
            }
        }

        plugin.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertNil(plugin.listeningPort)

        // Phase 3: Ephemeral deinit without stop while pollIO / broadcastFrame may be queued
        for iter in 0..<10 {
            do {
                let ephemeral = OpenCastDisplayPlugin(config: cfg)
                ephemeral.start(config: startCfg)
                ephemeral.submitFrame(validFrame)
                try? await Task.sleep(nanoseconds: UInt64(5 + (iter % 6)) * 1_000_000)
            }
        }
        try? await Task.sleep(nanoseconds: 80_000_000)
    }
}
