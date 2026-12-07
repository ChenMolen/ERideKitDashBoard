// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from xmz28/CarWithin & xmz28/ninebot_pro (GPL-3.0-or-later).
import Foundation

public final class NinebotH264Packetizer: @unchecked Sendable {
    public static let videoPort: UInt16 = 5012
    public static let controlPort: UInt16 = 5013
    public static let headerSize = 20
    public static let chunkSize = 1_380

    private final class SequenceCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt16 = 0

        func take() -> UInt16 {
            lock.withLock {
                let current = value
                value &+= 1
                return current
            }
        }
    }

    private static let sequenceCounter = SequenceCounter()

    public init() {}

    private static func takeSequence() -> UInt16 {
        sequenceCounter.take()
    }

    public func packets(
        for annexB: Data,
        timestampMilliseconds: UInt32,
        isKeyframe: Bool,
        repeatKeyframe: Bool = false
    ) -> [Data] {
        let bytes = Array(annexB)
        guard !bytes.isEmpty else { return [] }
        var result: [Data] = []
        let copies = isKeyframe && repeatKeyframe ? 2 : 1
        for _ in 0..<copies {
            var offset = 0
            while offset < bytes.count {
                let count = min(Self.chunkSize, bytes.count - offset)
                let first = offset == 0
                let last = offset + count == bytes.count
                var header = [UInt8](repeating: 0, count: Self.headerSize)
                header[0] = 0x90
                header[1] = 0x20 | (last ? 0x80 : 0)
                let sequence = Self.takeSequence()
                header.writeBE(sequence, at: 2)
                header.writeBE(timestampMilliseconds, at: 4)
                header[15] = 1
                header[17] = (isKeyframe ? 1 : 2) | (first ? 0x10 : 0) | (last ? 0x08 : 0)
                let timestampExtension = UInt16(timestampMilliseconds & 0x03ff) | 0x0400
                header.writeLE(timestampExtension, at: 18)

                var packet = Data(header)
                packet.append(contentsOf: bytes[offset..<(offset + count)])
                result.append(packet)
                offset += count
            }
        }
        return result
    }

    public static func heartbeat(counter: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 0x85
        bytes[1] = 0xcc
        bytes[3] = 4
        bytes.writeLE(counter, at: 12)
        bytes[16] = 2
        return Data(bytes)
    }

    public static let bye = Data([0x80, 0xcb, 0x00, 0x00])

    public static func sevenInchHeartbeatReply(_ data: Data) -> (counter: UInt32, conversation: UInt32)? {
        let bytes = Array(data)
        guard bytes.count == 24,
              bytes.starts(with: [0x85, 0xcc, 0, 5]),
              bytes[4..<12].elementsEqual([0, 0, 0, 1, 0, 0, 0, 0]),
              bytes.readLE32(at: 16) == 2 else { return nil }
        return (bytes.readLE32(at: 12), bytes.readLE32(at: 20))
    }

    public static func heartbeatReplyCounter(_ data: Data) -> UInt32? {
        let bytes = Array(data)
        guard bytes.count == 20,
              bytes[0] == 0x85, bytes[1] == 0xcc, bytes[2] == 0, bytes[3] == 4,
              bytes[4] == 0, bytes[5] == 0, bytes[6] == 0, bytes[7] == 1,
              bytes[8] == 0, bytes[9] == 0, bytes[10] == 0, bytes[11] == 0,
              bytes[16] == 2, bytes[17] == 0, bytes[18] == 0, bytes[19] == 0 else {
            return nil
        }
        return bytes.readLE32(at: 12)
    }
}

public final class NinebotJPEGPacketizer: @unchecked Sendable {
    public static let headerSize = 20
    public static let chunkSize = 1_400

    private let lock = NSLock()
    private let ssrc: UInt32
    private var _sequence: UInt16 = 0
    private var packetCount: UInt32 = 0
    private var octetCount: UInt32 = 0

    public var sequence: UInt16 {
        lock.withLock { _sequence }
    }

    public init(ssrc: UInt32 = UInt32.random(in: UInt32.min...UInt32.max)) {
        self.ssrc = ssrc
    }

    public func packets(for jpeg: Data, timestamp: UInt32) throws -> [Data] {
        let bytes = Array(jpeg)
        guard bytes.count >= 4,
              bytes[0] == 0xff, bytes[1] == 0xd8,
              bytes[bytes.count - 2] == 0xff, bytes[bytes.count - 1] == 0xd9 else {
            throw NinebotProtocolError.invalidJPEG
        }

        return lock.withLock {
            var result: [Data] = []
            var offset = 0
            while offset < bytes.count {
                let count = min(Self.chunkSize, bytes.count - offset)
                let last = offset + count == bytes.count
                var header = [UInt8](repeating: 0, count: Self.headerSize)
                header[0] = 0x90
                header[1] = 0x20 | (last ? 0x80 : 0)
                header.writeBE(_sequence, at: 2)
                _sequence &+= 1
                header.writeBE(timestamp, at: 4)
                header.writeBE(ssrc, at: 8)
                header[15] = 1
                header[17] = 1

                var packet = Data(header)
                packet.append(contentsOf: bytes[offset..<(offset + count)])
                result.append(packet)
                packetCount &+= 1
                octetCount &+= UInt32(count)
                offset += count
            }
            return result
        }
    }

    public static func heartbeat(counter: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 0x85
        bytes[1] = 0xcc
        bytes[3] = 3
        bytes[7] = 1
        bytes[8] = 0x6d
        bytes[9] = 0x70
        bytes[10] = 0x76
        bytes.writeLE(counter, at: 12)
        return Data(bytes)
    }

    public func bye(timestamp: UInt32, unixMilliseconds: UInt64) -> Data {
        lock.withLock {
            let reason = Array("jlibrtp says bye bye!".utf8)
            let byeLength = 44
            var bytes = [UInt8](repeating: 0, count: 28 + byeLength)
            bytes[0] = 0x80
            bytes[1] = 200
            bytes[3] = 6
            bytes.writeBE(ssrc, at: 4)
            bytes.writeBE(UInt32(truncatingIfNeeded: unixMilliseconds / 1_000 + 2_208_988_800), at: 8)
            let milliseconds = unixMilliseconds % 1_000
            let fraction = UInt32(Double(milliseconds) * 4_294_967_296.0 / 1_000.0)
            bytes.writeBE(fraction, at: 12)
            bytes.writeBE(timestamp, at: 16)
            bytes.writeBE(packetCount, at: 20)
            bytes.writeBE(octetCount, at: 24)
            bytes[28] = 0x81
            bytes[29] = 203
            bytes.writeBE(UInt16(byeLength / 4 - 1), at: 30)
            bytes.writeBE(ssrc, at: 32)
            bytes[36] = UInt8(reason.count)
            bytes.replaceSubrange(37..<(37 + reason.count), with: reason)
            return Data(bytes)
        }
    }
}

public enum H264AnnexB {
    public static func convertFromAVCC(_ data: Data) throws -> Data {
        let bytes = Array(data)
        guard !bytes.isEmpty else { return Data() }
        var result = Data()
        result.reserveCapacity(bytes.count + 16)
        var index = 0
        while index < bytes.count {
            guard bytes.count - index >= 4 else { throw NinebotProtocolError.incompleteAVCCLength }
            let size = Int(bytes.readBE32(at: index))
            index += 4
            guard size > 0, size <= bytes.count - index else { throw NinebotProtocolError.unknownH264Framing }
            result.append(contentsOf: [0, 0, 0, 1])
            result.append(contentsOf: bytes[index..<(index + size)])
            index += size
        }
        return result
    }

    public static func containsNAL(type: UInt8, in data: Data) -> Bool {
        let bytes = Array(data)
        guard bytes.count >= 4 else { return false }
        for index in 0..<(bytes.count - 3) {
            let length = startCodeLength(in: bytes, at: index)
            if length > 0, index + length < bytes.count,
               bytes[index + length] & 0x1f == type { return true }
        }
        return false
    }

    private static func startCodeLength(in bytes: [UInt8], at index: Int) -> Int {
        guard index + 2 < bytes.count, bytes[index] == 0, bytes[index + 1] == 0 else { return 0 }
        if bytes[index + 2] == 1 { return 3 }
        if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 { return 4 }
        return 0
    }
}

public enum NinebotProtocolError: LocalizedError, Equatable, Sendable {
    case incompleteAVCCLength
    case unknownH264Framing
    case invalidJPEG

    public var errorDescription: String? {
        switch self {
        case .incompleteAVCCLength: return "H.264 长度前缀不完整"
        case .unknownH264Framing: return "未知 H.264 封装"
        case .invalidJPEG: return "JPEG 数据不完整"
        }
    }
}

private extension Array where Element == UInt8 {
    mutating func writeBE(_ value: UInt16, at index: Int) {
        self[index] = UInt8(truncatingIfNeeded: value >> 8)
        self[index + 1] = UInt8(truncatingIfNeeded: value)
    }

    mutating func writeBE(_ value: UInt32, at index: Int) {
        for offset in 0..<4 {
            self[index + offset] = UInt8(truncatingIfNeeded: value >> UInt32(24 - offset * 8))
        }
    }

    mutating func writeLE(_ value: UInt16, at index: Int) {
        self[index] = UInt8(truncatingIfNeeded: value)
        self[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    mutating func writeLE(_ value: UInt32, at index: Int) {
        for offset in 0..<4 {
            self[index + offset] = UInt8(truncatingIfNeeded: value >> UInt32(offset * 8))
        }
    }

    func readBE32(at index: Int) -> UInt32 {
        (UInt32(self[index]) << 24) |
        (UInt32(self[index + 1]) << 16) |
        (UInt32(self[index + 2]) << 8) |
        UInt32(self[index + 3])
    }

    func readLE32(at index: Int) -> UInt32 {
        UInt32(self[index]) |
        (UInt32(self[index + 1]) << 8) |
        (UInt32(self[index + 2]) << 16) |
        (UInt32(self[index + 3]) << 24)
    }
}
