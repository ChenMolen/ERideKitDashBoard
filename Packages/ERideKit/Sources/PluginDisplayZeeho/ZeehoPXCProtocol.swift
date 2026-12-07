// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room PXC binary framing codec derived from publicly documented protocol semantics
// (ports 10930/10922/10711/10710, 0x0010 screen profile negotiation, 0x0072 pull-driven frame loop,
// 0x0002 RSA-2048/HUID handshake, 0x0003 heartbeat).
// Note: Proprietary vendor header magic/endianness/CRC offsets are unverified without a user-owned
// hardware packet capture and are isolated as versioned clean-room framing constants in this file.

import ERideDomain
import Foundation

public enum ZeehoPXCChannel: UInt8, CaseIterable, Sendable {
    case control = 0x00
    case stream = 0x01
    case aux = 0x02
}

public enum ZeehoPXCCommandID: UInt16, CaseIterable, Sendable {
    case probeDiscovery = 0x0001
    case authHandshake = 0x0002
    case heartbeat = 0x0003
    case capabilityNegotiation = 0x0010
    case framePull = 0x0072
}

public enum ZeehoPXCMediaCodec: UInt8, Sendable {
    case h264AnnexB = 0x01
    case jpeg = 0x02
}

public struct ZeehoPXCFrame: Equatable, Sendable {
    public var versionFlags: UInt8
    public var channel: UInt8
    public var commandID: UInt16
    public var payload: [UInt8]
    public var hasCRC32: Bool

    public init(
        versionFlags: UInt8 = ZeehoPXCProtocol.defaultVersionFlags,
        channel: UInt8 = ZeehoPXCChannel.control.rawValue,
        commandID: UInt16,
        payload: [UInt8],
        hasCRC32: Bool = false
    ) {
        let baseVersion = (versionFlags & ZeehoPXCProtocol.versionMask) == ZeehoPXCProtocol.protocolVersion
            ? versionFlags
            : ZeehoPXCProtocol.defaultVersionFlags
        self.versionFlags = hasCRC32 ? (baseVersion | ZeehoPXCProtocol.crc32Flag) : (baseVersion & ~ZeehoPXCProtocol.crc32Flag)
        self.channel = channel
        self.commandID = commandID
        self.payload = payload
        self.hasCRC32 = hasCRC32 || ((self.versionFlags & ZeehoPXCProtocol.crc32Flag) != 0)
    }
}

public struct ZeehoProbeRequest: Equatable, Sendable {
    public var flags: UInt8
    public var listenStreamPort: UInt16
    public var listenAuxPort: UInt16
    public var localIPv4: String
    public var nonce: UInt32

    public init(
        flags: UInt8 = 0x01,
        listenStreamPort: UInt16,
        listenAuxPort: UInt16,
        localIPv4: String,
        nonce: UInt32
    ) {
        self.flags = flags
        self.listenStreamPort = listenStreamPort
        self.listenAuxPort = listenAuxPort
        self.localIPv4 = localIPv4
        self.nonce = nonce
    }
}

public struct ZeehoProbeReply: Equatable, Sendable {
    public var status: UInt8
    public var hwCaps: UInt16
    public var dashIPv4: String
    public var nonce: UInt32

    public init(status: UInt8, hwCaps: UInt16, dashIPv4: String, nonce: UInt32) {
        self.status = status
        self.hwCaps = hwCaps
        self.dashIPv4 = dashIPv4
        self.nonce = nonce
    }
}

public struct ZeehoCapabilityPayload: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var maxFPS: Int
    public var codecMask: UInt8
    public var topInset: Int
    public var keepoutFlags: UInt8

    public init(
        width: Int,
        height: Int,
        maxFPS: Int,
        codecMask: UInt8 = 0x03,
        topInset: Int = 0,
        keepoutFlags: UInt8 = 0
    ) {
        self.width = width
        self.height = height
        self.maxFPS = maxFPS
        self.codecMask = codecMask
        self.topInset = topInset
        self.keepoutFlags = keepoutFlags
    }

    public func toDashScreenProfile() -> DashScreenProfile {
        let clampedFPS = max(1, min(60, maxFPS))
        let clampedTopInset = max(0, min(height / 3, topInset))
        let pixels = max(1, width * height)
        let scaledBitrate = max(
            ZeehoDisplayConfig.minBitrateBps,
            min(ZeehoDisplayConfig.maxBitrateBps, Int(Double(pixels) * 5.0))
        )
        let extraKeepouts: [KeepoutZone] = clampedTopInset > 0
            ? [
                KeepoutZone(
                    id: "zeeho_top_status_bar",
                    anchor: .topBar,
                    x: 0,
                    y: 0,
                    width: Double(width),
                    height: Double(clampedTopInset),
                    label: "顶部状态栏"
                )
            ]
            : []
        return DashScreenProfile(
            id: "display.zeeho.\(width)x\(height)",
            displayName: "极核 PXC (\(width)×\(height))",
            width: width,
            height: height,
            insets: DashInsets(top: Double(clampedTopInset), left: 0, bottom: 0, right: 0),
            floatingKeepout: nil,
            extraKeepouts: extraKeepouts,
            maxFps: clampedFPS,
            preferredBitrateBps: scaledBitrate
        )
    }
}

public struct ZeehoFramePullRequest: Equatable, Sendable {
    public var frameSeq: UInt32
    public var flags: UInt8

    public var requestIDR: Bool { (flags & 0x01) != 0 }
    public var preferJPEG: Bool { (flags & 0x02) != 0 }

    public init(frameSeq: UInt32, flags: UInt8 = 0) {
        self.frameSeq = frameSeq
        self.flags = flags
    }
}

public struct ZeehoFramePullResponse: Equatable, Sendable {
    public var frameSeq: UInt32
    public var codec: ZeehoPXCMediaCodec
    public var isKeyframe: Bool
    public var timestampMs: UInt32
    public var mediaBytes: [UInt8]

    public init(
        frameSeq: UInt32,
        codec: ZeehoPXCMediaCodec,
        isKeyframe: Bool,
        timestampMs: UInt32,
        mediaBytes: [UInt8]
    ) {
        self.frameSeq = frameSeq
        self.codec = codec
        self.isKeyframe = isKeyframe
        self.timestampMs = timestampMs
        self.mediaBytes = mediaBytes
    }
}

public struct ZeehoHeartbeatPayload: Equatable, Sendable {
    public var timestampMs: UInt32
    public var sequence: UInt32

    public init(timestampMs: UInt32, sequence: UInt32) {
        self.timestampMs = timestampMs
        self.sequence = sequence
    }
}

public enum ZeehoAuthMessage: Equatable, Sendable {
    case challenge(publicKeyDER: [UInt8])
    case response(encryptedHUID: [UInt8])
    case ack(status: UInt8)
}

public enum ZeehoPXCProtocolError: LocalizedError, Equatable, Sendable {
    case truncatedHeader
    case invalidMagic
    case unsupportedVersion(UInt8)
    case payloadTooLarge(UInt32)
    case lengthMismatch(expected: Int, actual: Int)
    case invalidCRC32
    case invalidPayload(String)

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader: return "PXC 帧头不完整"
        case .invalidMagic: return "PXC 帧头魔数无效"
        case .unsupportedVersion(let version): return "不支持的 PXC 协议版本：\(version)"
        case .payloadTooLarge(let length): return "PXC 负载过长：\(length) 字节"
        case .lengthMismatch(let expected, let actual): return "PXC 帧长度不匹配：期望 \(expected) 字节，实际 \(actual) 字节"
        case .invalidCRC32: return "PXC 帧 CRC-32 校验失败"
        case .invalidPayload(let detail): return "PXC 负载无效：\(detail)"
        }
    }
}

/// Clean-room PXC framing codec and command payload parser/serializer (strict `[UInt8]` indexing).
public enum ZeehoPXCProtocol {
    public static let magic0: UInt8 = 0x50 // 'P'
    public static let magic1: UInt8 = 0x58 // 'X'
    public static let protocolVersion: UInt8 = 0x01
    public static let versionMask: UInt8 = 0x0F
    public static let crc32Flag: UInt8 = 0x10
    public static let encryptedFlag: UInt8 = 0x20
    public static let defaultVersionFlags: UInt8 = 0x01
    public static let headerSize: Int = 10
    public static let crcSize: Int = 4
    public static let maxPayloadBytes: Int = 4 * 1024 * 1024 // 4 MiB
    public static let maxControlPayloadBytes: Int = 1_024
    public static let maxAuthPayloadBytes: Int = 16_384
    public static let minDimension: Int = 160
    public static let maxDimension: Int = 4096

    public static func maxPayloadBytes(for command: ZeehoPXCCommandID) -> Int {
        switch command {
        case .framePull: return maxPayloadBytes
        case .authHandshake: return maxAuthPayloadBytes
        case .probeDiscovery, .heartbeat, .capabilityNegotiation: return maxControlPayloadBytes
        }
    }

    // MARK: - Frame Encode / Decode

    public static func encodeFrame(
        channel: ZeehoPXCChannel,
        commandID: ZeehoPXCCommandID,
        payload: [UInt8],
        includeCRC32: Bool = false
    ) -> Data {
        encodeFrame(
            ZeehoPXCFrame(
                versionFlags: includeCRC32 ? (defaultVersionFlags | crc32Flag) : defaultVersionFlags,
                channel: channel.rawValue,
                commandID: commandID.rawValue,
                payload: payload,
                hasCRC32: includeCRC32
            )
        )
    }

    public static func encodeFrame(_ frame: ZeehoPXCFrame) -> Data {
        let commandLimit = ZeehoPXCCommandID(rawValue: frame.commandID).map { maxPayloadBytes(for: $0) } ?? maxPayloadBytes
        let limit = min(maxPayloadBytes, commandLimit)
        let clampedCount = min(frame.payload.count, limit)
        let payloadLength = UInt32(clampedCount)
        var bytes = [UInt8]()
        bytes.reserveCapacity(headerSize + clampedCount + (frame.hasCRC32 ? crcSize : 0))
        bytes.append(magic0)
        bytes.append(magic1)
        bytes.append(frame.hasCRC32 ? (frame.versionFlags | crc32Flag) : (frame.versionFlags & ~crc32Flag))
        bytes.append(frame.channel)
        bytes.appendBE(frame.commandID)
        bytes.appendBE(payloadLength)
        if clampedCount > 0 {
            bytes.append(contentsOf: frame.payload.prefix(clampedCount))
        }
        if frame.hasCRC32 {
            bytes.appendBE(ieeeCRC32(bytes))
        }
        return Data(bytes)
    }

    public static func decodeFrame(_ data: Data) throws -> ZeehoPXCFrame {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize else {
            throw ZeehoPXCProtocolError.truncatedHeader
        }
        guard bytes[0] == magic0, bytes[1] == magic1 else {
            throw ZeehoPXCProtocolError.invalidMagic
        }
        let versionFlags = bytes[2]
        let version = versionFlags & versionMask
        guard version == protocolVersion else {
            throw ZeehoPXCProtocolError.unsupportedVersion(version)
        }
        let hasCRC = (versionFlags & crc32Flag) != 0
        let channel = bytes[3]
        let commandID = bytes.readBE16(at: 4)
        let payloadLenU32 = bytes.readBE32(at: 6)
        guard payloadLenU32 <= UInt32(maxPayloadBytes) else {
            throw ZeehoPXCProtocolError.payloadTooLarge(payloadLenU32)
        }
        let payloadLen = Int(payloadLenU32)
        let expectedTotal = headerSize + payloadLen + (hasCRC ? crcSize : 0)
        guard bytes.count == expectedTotal else {
            throw ZeehoPXCProtocolError.lengthMismatch(expected: expectedTotal, actual: bytes.count)
        }
        if hasCRC {
            let computed = ieeeCRC32(bytes[0..<(headerSize + payloadLen)])
            let received = bytes.readBE32(at: headerSize + payloadLen)
            guard computed == received else {
                throw ZeehoPXCProtocolError.invalidCRC32
            }
        }
        let payload = Array(bytes[headerSize..<(headerSize + payloadLen)])
        return ZeehoPXCFrame(
            versionFlags: versionFlags,
            channel: channel,
            commandID: commandID,
            payload: payload,
            hasCRC32: hasCRC
        )
    }

    // MARK: - Command Payloads

    public static func encodeProbeRequest(_ req: ZeehoProbeRequest, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(13)
        payload.append(req.flags)
        payload.appendBE(req.listenStreamPort)
        payload.appendBE(req.listenAuxPort)
        payload.append(contentsOf: ipv4Bytes(req.localIPv4))
        payload.appendBE(req.nonce)
        return encodeFrame(channel: .control, commandID: .probeDiscovery, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeProbeRequest(_ payload: [UInt8]) -> ZeehoProbeRequest? {
        guard payload.count >= 13 else { return nil }
        let flags = payload[0]
        let streamPort = payload.readBE16(at: 1)
        let auxPort = payload.readBE16(at: 3)
        let ip = formatIPv4(payload, at: 5)
        let nonce = payload.readBE32(at: 9)
        return ZeehoProbeRequest(flags: flags, listenStreamPort: streamPort, listenAuxPort: auxPort, localIPv4: ip, nonce: nonce)
    }

    public static func encodeProbeReply(_ reply: ZeehoProbeReply, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(11)
        payload.append(reply.status)
        payload.appendBE(reply.hwCaps)
        payload.append(contentsOf: ipv4Bytes(reply.dashIPv4))
        payload.appendBE(reply.nonce)
        return encodeFrame(channel: .control, commandID: .probeDiscovery, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeProbeReply(_ payload: [UInt8]) -> ZeehoProbeReply? {
        guard payload.count == 11 else { return nil }
        let status = payload[0]
        let hwCaps = payload.readBE16(at: 1)
        let dashIP = formatIPv4(payload, at: 3)
        let nonce = payload.readBE32(at: 7)
        return ZeehoProbeReply(status: status, hwCaps: hwCaps, dashIPv4: dashIP, nonce: nonce)
    }

    public static func encodeCapability(_ cap: ZeehoCapabilityPayload, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(9)
        payload.appendBE(UInt16(max(0, min(Int(UInt16.max), cap.width))))
        payload.appendBE(UInt16(max(0, min(Int(UInt16.max), cap.height))))
        payload.append(UInt8(max(0, min(255, cap.maxFPS))))
        payload.append(cap.codecMask)
        payload.appendBE(UInt16(max(0, min(Int(UInt16.max), cap.topInset))))
        payload.append(cap.keepoutFlags)
        return encodeFrame(channel: .aux, commandID: .capabilityNegotiation, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeCapability(_ payload: [UInt8]) -> ZeehoCapabilityPayload? {
        guard payload.count >= 6 else { return nil }
        let width = Int(payload.readBE16(at: 0))
        let height = Int(payload.readBE16(at: 2))
        guard (minDimension...maxDimension).contains(width),
              (minDimension...maxDimension).contains(height) else {
            return nil
        }
        let rawFPS = Int(payload[4])
        let clampedFPS = max(1, min(60, rawFPS == 0 ? 30 : rawFPS))
        let codecMask = payload[5]
        let topInset = payload.count >= 8 ? Int(payload.readBE16(at: 6)) : 0
        let keepoutFlags = payload.count >= 9 ? payload[8] : 0
        return ZeehoCapabilityPayload(
            width: width,
            height: height,
            maxFPS: clampedFPS,
            codecMask: codecMask,
            topInset: topInset,
            keepoutFlags: keepoutFlags
        )
    }

    public static func encodeFramePullRequest(_ req: ZeehoFramePullRequest, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(5)
        payload.appendBE(req.frameSeq)
        payload.append(req.flags)
        return encodeFrame(channel: .stream, commandID: .framePull, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeFramePullRequest(_ payload: [UInt8]) -> ZeehoFramePullRequest? {
        guard payload.count == 5 else { return nil }
        return ZeehoFramePullRequest(frameSeq: payload.readBE32(at: 0), flags: payload[4])
    }

    public static func encodeFramePullResponse(_ resp: ZeehoFramePullResponse, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(10 + resp.mediaBytes.count)
        payload.appendBE(resp.frameSeq)
        payload.append(resp.codec.rawValue)
        payload.append(resp.isKeyframe ? 0x01 : 0x00)
        payload.appendBE(resp.timestampMs)
        payload.append(contentsOf: resp.mediaBytes)
        return encodeFrame(channel: .stream, commandID: .framePull, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeFramePullResponse(_ payload: [UInt8]) -> ZeehoFramePullResponse? {
        guard payload.count >= 10,
              let codec = ZeehoPXCMediaCodec(rawValue: payload[4]) else {
            return nil
        }
        let seq = payload.readBE32(at: 0)
        let isKeyframe = payload[5] != 0
        let ts = payload.readBE32(at: 6)
        let media = Array(payload.dropFirst(10))
        return ZeehoFramePullResponse(frameSeq: seq, codec: codec, isKeyframe: isKeyframe, timestampMs: ts, mediaBytes: media)
    }

    public static func encodeHeartbeat(_ hb: ZeehoHeartbeatPayload, includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(8)
        payload.appendBE(hb.timestampMs)
        payload.appendBE(hb.sequence)
        return encodeFrame(channel: .control, commandID: .heartbeat, payload: payload, includeCRC32: includeCRC32)
    }

    public static func decodeHeartbeat(_ payload: [UInt8]) -> ZeehoHeartbeatPayload? {
        guard payload.count >= 8 else { return nil }
        return ZeehoHeartbeatPayload(timestampMs: payload.readBE32(at: 0), sequence: payload.readBE32(at: 4))
    }

    public static func encodeAuthChallenge(publicKeyDER: [UInt8], includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(3 + publicKeyDER.count)
        payload.append(0x01) // step: challenge
        payload.appendBE(UInt16(min(Int(UInt16.max), publicKeyDER.count)))
        payload.append(contentsOf: publicKeyDER.prefix(Int(UInt16.max)))
        return encodeFrame(channel: .control, commandID: .authHandshake, payload: payload, includeCRC32: includeCRC32)
    }

    public static func encodeAuthResponse(encryptedHUID: [UInt8], includeCRC32: Bool = false) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(3 + encryptedHUID.count)
        payload.append(0x02) // step: encrypted HUID response
        payload.appendBE(UInt16(min(Int(UInt16.max), encryptedHUID.count)))
        payload.append(contentsOf: encryptedHUID.prefix(Int(UInt16.max)))
        return encodeFrame(channel: .control, commandID: .authHandshake, payload: payload, includeCRC32: includeCRC32)
    }

    public static func encodeAuthAck(status: UInt8, includeCRC32: Bool = false) -> Data {
        encodeFrame(channel: .control, commandID: .authHandshake, payload: [0x03, status], includeCRC32: includeCRC32)
    }

    public static func decodeAuthMessage(_ payload: [UInt8]) -> ZeehoAuthMessage? {
        guard !payload.isEmpty else { return nil }
        if payload.count >= 3, (payload[0] == 0x01 || payload[0] == 0x02) {
            let len = Int(payload.readBE16(at: 1))
            guard len > 0, payload.count == 3 + len else { return nil }
            let body = Array(payload[3..<(3 + len)])
            return payload[0] == 0x01 ? .challenge(publicKeyDER: body) : .response(encryptedHUID: body)
        }
        if payload.count == 2 && payload[0] == 0x03 {
            return .ack(status: payload[1])
        }
        if payload.count == 1 {
            return .ack(status: payload[0])
        }
        return nil
    }

    // MARK: - IEEE 802.3 CRC-32

    public static func ieeeCRC32<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    // MARK: - Helpers

    private static func ipv4Bytes(_ ip: String) -> [UInt8] {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return [0, 0, 0, 0] }
        let octets = parts.compactMap { UInt8($0) }
        return octets.count == 4 ? octets : [0, 0, 0, 0]
    }

    private static func formatIPv4(_ bytes: [UInt8], at offset: Int) -> String {
        guard offset + 4 <= bytes.count else { return "0.0.0.0" }
        return "\(bytes[offset]).\(bytes[offset + 1]).\(bytes[offset + 2]).\(bytes[offset + 3])"
    }
}

/// Pure `[UInt8]` stream reassembler handling arbitrary TCP splits, coalescing, garbage resync, and bounded buffering.
public final class ZeehoPXCFrameAssembler: @unchecked Sendable {
    public static let maxBufferBytes: Int = ZeehoPXCProtocol.maxPayloadBytes + ZeehoPXCProtocol.headerSize + ZeehoPXCProtocol.crcSize

    private let lock = NSLock()
    private var buffer: [UInt8] = []

    public init() {}

    public func reset() {
        lock.withLock {
            buffer.removeAll(keepingCapacity: false)
        }
    }

    public func feed(_ data: Data) -> [ZeehoPXCFrame] {
        let incoming = [UInt8](data)
        guard !incoming.isEmpty else { return [] }
        return lock.withLock {
            buffer.append(contentsOf: incoming)

            var frames: [ZeehoPXCFrame] = []
            while buffer.count >= 2 {
                guard let magicIndex = findMagicIndex(in: buffer) else {
                    // Keep a single trailing 0x50 byte in case 0x58 arrives in the next TCP chunk.
                    if buffer.last == ZeehoPXCProtocol.magic0 {
                        buffer = [ZeehoPXCProtocol.magic0]
                    } else {
                        buffer.removeAll(keepingCapacity: true)
                    }
                    break
                }

                if magicIndex > 0 {
                    buffer.removeFirst(magicIndex)
                }

                guard buffer.count >= ZeehoPXCProtocol.headerSize else {
                    break
                }

                let versionFlags = buffer[2]
                let version = versionFlags & ZeehoPXCProtocol.versionMask
                let channel = buffer[3]
                let commandID = buffer.readBE16(at: 4)
                let payloadLenU32 = buffer.readBE32(at: 6)

                guard version == ZeehoPXCProtocol.protocolVersion,
                      ZeehoPXCChannel(rawValue: channel) != nil,
                      let knownCommand = ZeehoPXCCommandID(rawValue: commandID),
                      payloadLenU32 <= UInt32(ZeehoPXCProtocol.maxPayloadBytes(for: knownCommand)) else {
                    // Invalid header, channel, opcode, or per-command payload bound — skip magic0 and resync.
                    buffer.removeFirst(1)
                    continue
                }

                let payloadLen = Int(payloadLenU32)
                let hasCRC = (versionFlags & ZeehoPXCProtocol.crc32Flag) != 0
                let totalLen = ZeehoPXCProtocol.headerSize + payloadLen + (hasCRC ? ZeehoPXCProtocol.crcSize : 0)

                guard buffer.count >= totalLen else {
                    if buffer.count > Self.maxBufferBytes {
                        buffer.removeFirst(buffer.count - Self.maxBufferBytes)
                    }
                    break
                }

                if hasCRC {
                    let computed = ZeehoPXCProtocol.ieeeCRC32(buffer[0..<(ZeehoPXCProtocol.headerSize + payloadLen)])
                    let received = buffer.readBE32(at: ZeehoPXCProtocol.headerSize + payloadLen)
                    guard computed == received else {
                        buffer.removeFirst(1)
                        continue
                    }
                }

                let payload = Array(buffer[ZeehoPXCProtocol.headerSize..<(ZeehoPXCProtocol.headerSize + payloadLen)])
                frames.append(
                    ZeehoPXCFrame(
                        versionFlags: versionFlags,
                        channel: channel,
                        commandID: commandID,
                        payload: payload,
                        hasCRC32: hasCRC
                    )
                )
                buffer.removeFirst(totalLen)
            }

            if buffer.count > Self.maxBufferBytes {
                buffer.removeFirst(buffer.count - Self.maxBufferBytes)
            }
            return frames
        }
    }

    private func findMagicIndex(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 2 else { return nil }
        for idx in 0..<(bytes.count - 1) {
            if bytes[idx] == ZeehoPXCProtocol.magic0 && bytes[idx + 1] == ZeehoPXCProtocol.magic1 {
                return idx
            }
        }
        return nil
    }
}

/// Fail-closed command guard policy validating PXC framing, header integrity, CRC-32, and whitelisted opcodes.
public struct ZeehoPXCCommandPolicy: CommandGuardPolicy, Sendable {
    public let policyID: String = "guard.zeeho_pxc"

    public static let readOnlyAllowedCommands: Set<UInt16> = [
        ZeehoPXCCommandID.probeDiscovery.rawValue,
        ZeehoPXCCommandID.heartbeat.rawValue
    ]

    public static let displayControlAllowedCommands: Set<UInt16> = [
        ZeehoPXCCommandID.probeDiscovery.rawValue,
        ZeehoPXCCommandID.authHandshake.rawValue,
        ZeehoPXCCommandID.heartbeat.rawValue,
        ZeehoPXCCommandID.capabilityNegotiation.rawValue,
        ZeehoPXCCommandID.framePull.rawValue
    ]

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        let parsed: ZeehoPXCFrame
        do {
            parsed = try ZeehoPXCProtocol.decodeFrame(frame)
        } catch {
            return .rejected(reason: "PXC frame rejected: \(error.localizedDescription)")
        }

        guard ZeehoPXCChannel(rawValue: parsed.channel) != nil else {
            return .rejected(reason: "Invalid PXC channel 0x\(String(parsed.channel, radix: 16))")
        }

        let allowedSet: Set<UInt16>
        switch permission {
        case .readOnlyTelemetry:
            allowedSet = Self.readOnlyAllowedCommands
        case .whitelistedDisplayControl, .explicitUserPairing:
            allowedSet = Self.displayControlAllowedCommands
        }

        guard allowedSet.contains(parsed.commandID) else {
            return .rejected(
                reason: "PXC opcode 0x\(String(parsed.commandID, radix: 16)) rejected under permission \(permission.rawValue)"
            )
        }

        return .allowed
    }
}

private extension Array where Element == UInt8 {
    mutating func appendBE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    mutating func appendBE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value >> 24))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    func readBE16(at index: Int) -> UInt16 {
        (UInt16(self[index]) << 8) | UInt16(self[index + 1])
    }

    func readBE32(at index: Int) -> UInt32 {
        (UInt32(self[index]) << 24) |
        (UInt32(self[index + 1]) << 16) |
        (UInt32(self[index + 2]) << 8) |
        UInt32(self[index + 3])
    }
}
