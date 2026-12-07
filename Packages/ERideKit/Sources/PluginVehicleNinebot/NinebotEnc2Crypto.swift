import CryptoKit
import ERideDomain
import Foundation

// MARK: - Error & Hex Utilities

public enum NinebotEnc2Error: Error, LocalizedError, Equatable, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

public enum NinebotHex {
    public static func encode(_ data: Data) -> String {
        Array(data).map { String(format: "%02x", $0) }.joined()
    }

    public static func encodeSpaced(_ data: Data) -> String {
        Array(data).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func byte(_ value: UInt8) -> String {
        String(format: "0x%02X", value)
    }

    public static func decode(_ string: String) -> Data? {
        var clean = string
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "-", with: "")
        if clean.count % 2 == 1 { clean = "0" + clean }
        guard !clean.isEmpty, clean.count % 2 == 0 else { return nil }

        var out = [UInt8]()
        out.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return Data(out)
    }
}

// MARK: - Pure Swift AES-128 Block Cipher (Zero CommonCrypto Dependency)

public enum NinebotAES128 {
    public static let sbox: [UInt8] = [
        0x63, 0x7C, 0x77, 0x7B, 0xF2, 0x6B, 0x6F, 0xC5, 0x30, 0x01, 0x67, 0x2B, 0xFE, 0xD7, 0xAB, 0x76,
        0xCA, 0x82, 0xC9, 0x7D, 0xFA, 0x59, 0x47, 0xF0, 0xAD, 0xD4, 0xA2, 0xAF, 0x9C, 0xA4, 0x72, 0xC0,
        0xB7, 0xFD, 0x93, 0x26, 0x36, 0x3F, 0xF7, 0xCC, 0x34, 0xA5, 0xE5, 0xF1, 0x71, 0xD8, 0x31, 0x15,
        0x04, 0xC7, 0x23, 0xC3, 0x18, 0x96, 0x05, 0x9A, 0x07, 0x12, 0x80, 0xE2, 0xEB, 0x27, 0xB2, 0x75,
        0x09, 0x83, 0x2C, 0x1A, 0x1B, 0x6E, 0x5A, 0xA0, 0x52, 0x3B, 0xD6, 0xB3, 0x29, 0xE3, 0x2F, 0x84,
        0x53, 0xD1, 0x00, 0xED, 0x20, 0xFC, 0xB1, 0x5B, 0x6A, 0xCB, 0xBE, 0x39, 0x4A, 0x4C, 0x58, 0xCF,
        0xD0, 0xEF, 0xAA, 0xFB, 0x43, 0x4D, 0x33, 0x85, 0x45, 0xF9, 0x02, 0x7F, 0x50, 0x3C, 0x9F, 0xA8,
        0x51, 0xA3, 0x40, 0x8F, 0x92, 0x9D, 0x38, 0xF5, 0xBC, 0xB6, 0xDA, 0x21, 0x10, 0xFF, 0xF3, 0xD2,
        0xCD, 0x0C, 0x13, 0xEC, 0x5F, 0x97, 0x44, 0x17, 0xC4, 0xA7, 0x7E, 0x3D, 0x64, 0x5D, 0x19, 0x73,
        0x60, 0x81, 0x4F, 0xDC, 0x22, 0x2A, 0x90, 0x88, 0x46, 0xEE, 0xB8, 0x14, 0xDE, 0x5E, 0x0B, 0xDB,
        0xE0, 0x32, 0x3A, 0x0A, 0x49, 0x06, 0x24, 0x5C, 0xC2, 0xD3, 0xAC, 0x62, 0x91, 0x95, 0xE4, 0x79,
        0xE7, 0xC8, 0x37, 0x6D, 0x8D, 0xD5, 0x4E, 0xA9, 0x6C, 0x56, 0xF4, 0xEA, 0x65, 0x7A, 0xAE, 0x08,
        0xBA, 0x78, 0x25, 0x2E, 0x1C, 0xA6, 0xB4, 0xC6, 0xE8, 0xDD, 0x74, 0x1F, 0x4B, 0xBD, 0x8B, 0x8A,
        0x70, 0x3E, 0xB5, 0x66, 0x48, 0x03, 0xF6, 0x0E, 0x61, 0x35, 0x57, 0xB9, 0x86, 0xC1, 0x1D, 0x9E,
        0xE1, 0xF8, 0x98, 0x11, 0x69, 0xD9, 0x8E, 0x94, 0x9B, 0x1E, 0x87, 0xE9, 0xCE, 0x55, 0x28, 0xDF,
        0x8C, 0xA1, 0x89, 0x0D, 0xBF, 0xE6, 0x42, 0x68, 0x41, 0x99, 0x2D, 0x0F, 0xB0, 0x54, 0xBB, 0x16,
    ]

    private static func xtime(_ a: UInt8) -> UInt8 {
        let shifted = UInt8((UInt16(a) << 1) & 0xFF)
        return (a & 0x80) != 0 ? (shifted ^ 0x1B) : shifted
    }

    private static func expandKey(_ key: [UInt8]) -> [[UInt8]] {
        var w = [[UInt8]]()
        w.reserveCapacity(44)
        for i in 0..<4 {
            w.append(Array(key[(i * 4)..<(i * 4 + 4)]))
        }
        var rcon: UInt8 = 1
        for i in 4..<44 {
            var temp = w[i - 1]
            if i % 4 == 0 {
                temp = [temp[1], temp[2], temp[3], temp[0]]
                temp = temp.map { sbox[Int($0)] }
                temp[0] ^= rcon
                rcon = xtime(rcon)
            }
            let prev = w[i - 4]
            w.append([
                prev[0] ^ temp[0],
                prev[1] ^ temp[1],
                prev[2] ^ temp[2],
                prev[3] ^ temp[3]
            ])
        }
        return w
    }

    public static func encryptBlock(key: [UInt8], block: [UInt8]) -> [UInt8] {
        guard key.count == 16, block.count == 16 else { return [UInt8](repeating: 0, count: 16) }
        let w = expandKey(key)
        var s = block
        for i in 0..<16 { s[i] ^= w[i / 4][i % 4] }
        for round in 1...10 {
            s = s.map { sbox[Int($0)] }
            s = [
                s[0], s[5], s[10], s[15],
                s[4], s[9], s[14], s[3],
                s[8], s[13], s[2], s[7],
                s[12], s[1], s[6], s[11]
            ]
            if round != 10 {
                var ns = [UInt8](repeating: 0, count: 16)
                for c in 0..<4 {
                    let a0 = s[c * 4], a1 = s[c * 4 + 1], a2 = s[c * 4 + 2], a3 = s[c * 4 + 3]
                    ns[c * 4 + 0] = xtime(a0) ^ xtime(a1) ^ a1 ^ a2 ^ a3
                    ns[c * 4 + 1] = a0 ^ xtime(a1) ^ xtime(a2) ^ a2 ^ a3
                    ns[c * 4 + 2] = a0 ^ a1 ^ xtime(a2) ^ xtime(a3) ^ a3
                    ns[c * 4 + 3] = xtime(a0) ^ a0 ^ a1 ^ a2 ^ xtime(a3)
                }
                s = ns
            }
            for i in 0..<16 { s[i] ^= w[round * 4 + i / 4][i % 4] }
        }
        return s
    }
}

// MARK: - 5A A5 Framing & Fragment Reassembler

/// Plaintext Ninebot Enc2 frame format: `5A A5 LEN SRC DST CMD IDX PAYLOAD`.
public struct NinebotEnc2Frame: Equatable, Sendable {
    public static let maxPayload = 242
    public static let appAddress: UInt8 = 0x3E

    public var src: UInt8
    public var dst: UInt8
    public var cmd: UInt8
    public var idx: UInt8
    public var payload: Data

    public init(src: UInt8 = NinebotEnc2Frame.appAddress, dst: UInt8, cmd: UInt8, idx: UInt8 = 0, payload: Data = Data()) {
        self.src = src
        self.dst = dst
        self.cmd = cmd
        self.idx = idx
        self.payload = payload
    }

    public func encode() -> Data {
        var bytes: [UInt8] = [0x5A, 0xA5, UInt8(payload.count & 0xFF), src, dst, cmd, idx]
        bytes.append(contentsOf: Array(payload))
        return Data(bytes)
    }

    public static func decode(_ data: Data) throws -> NinebotEnc2Frame {
        let b = Array(data)
        guard b.count >= 7, b[0] == 0x5A, b[1] == 0xA5,
              Int(b[2]) <= maxPayload, b.count == Int(b[2]) + 7 else {
            throw NinebotEnc2Error.message("九号帧格式错误 len=\(b.count)")
        }
        return NinebotEnc2Frame(src: b[3], dst: b[4], cmd: b[5], idx: b[6], payload: Data(b[7...]))
    }

    public var payloadHex: String { NinebotHex.encode(payload) }

    public var label: String {
        "\(NinebotHex.byte(src))->\(NinebotHex.byte(dst)) cmd=\(NinebotHex.byte(cmd)) idx=\(NinebotHex.byte(idx)) len=\(payload.count)"
    }
}

/// `[UInt8]`-backed encrypted GATT notification reassembler (`total = LEN + 13`).
public final class NinebotEnc2Assembler: @unchecked Sendable {
    private let lock = NSLock()
    private var buf = [UInt8]()
    private let trailer: Int

    public init(trailer: Int = 13) {
        self.trailer = max(7, trailer)
    }

    public func reset() {
        lock.withLock { buf.removeAll() }
    }

    public func feed(_ data: Data) -> [Data] {
        let incoming = Array(data)
        guard !incoming.isEmpty else { return [] }
        return lock.withLock {
            var out = [Data]()
            for byte in incoming {
                if buf.count > 1024 { buf.removeFirst() }
                buf.append(byte)
                while true {
                    if buf.isEmpty { break }
                    if buf[0] != 0x5A { buf.removeFirst(); continue }
                    if buf.count < 2 { break }
                    if buf[1] != 0xA5 { buf.removeFirst(); continue }
                    if buf.count < 3 { break }
                    if Int(buf[2]) > NinebotEnc2Frame.maxPayload { buf.removeFirst(); continue }
                    let (total, overflow) = Int(buf[2]).addingReportingOverflow(trailer)
                    if overflow { buf.removeFirst(); continue }
                    if buf.count < total { break }
                    out.append(Data(buf[0..<total]))
                    buf.removeFirst(total)
                }
            }
            return out
        }
    }
}

// MARK: - Enc2 Session Cipher (AES-128 Custom CTR + 4-byte CBC-MAC)

/// Ninebot Enc2 (`BleEncryption2Protocol`) stateful cipher. Must be serialized per session.
public final class NinebotEnc2Cipher: @unchecked Sendable {
    public static let constant: [UInt8] = [
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D
    ]

    public private(set) var key: [UInt8] = NinebotEnc2Cipher.deriveKey(nil, nil)
    public private(set) var auth: [UInt8] = [UInt8](repeating: 0, count: 16)
    public private(set) var tx: UInt32 = 0
    public private(set) var rx: UInt32 = 0

    public init() {}

    public static func deriveKey(_ first: Data?, _ second: Data?) -> [UInt8] {
        func padded(_ v: Data?) -> [UInt8] {
            guard let v else { return constant }
            let head = Array(Array(v).prefix(16))
            return head + [UInt8](repeating: 0, count: max(0, 16 - head.count))
        }
        let input = Data(padded(first) + padded(second))
        let digest = Insecure.SHA1.hash(data: input)
        return Array(Array(digest).prefix(16))
    }

    public func reset() {
        tx = 0
        rx = 0
        auth = [UInt8](repeating: 0, count: 16)
        key = Self.deriveKey(nil, nil)
    }

    public func startSerial() {
        tx = 1
        rx = 1
    }

    public func setAuth(_ data: Data) throws {
        let bytes = Array(data)
        guard bytes.count == 16 else {
            throw NinebotEnc2Error.message("authParam 必须为 16 字节")
        }
        auth = bytes
    }

    public func setKey(_ first: Data?, _ second: Data?) {
        key = Self.deriveKey(first, second)
    }

    public func encrypt(_ plain: Data) throws -> (wire: Data, serial: UInt32) {
        _ = try NinebotEnc2Frame.decode(plain)
        let bytes = Array(plain)
        let header = Array(bytes.prefix(3))
        let body = Array(bytes.dropFirst(3))
        let previous = max(tx, rx)
        if previous == 0 {
            let mask = try aes(Self.constant)
            let enc = body.enumerated().map { $0.element ^ mask[$0.offset % 16] }
            let cs = Self.checksum(body)
            let wire = Data(header + enc + [
                0, 0,
                UInt8(truncatingIfNeeded: cs),
                UInt8(cs >> 8),
                0, 0
            ])
            return (wire, 0)
        }
        guard previous < UInt32.max else {
            throw NinebotEnc2Error.message("Enc2 会话序号耗尽")
        }
        let serial = previous + 1
        let nonce = makeNonce(serial)
        let enc = try crypt(body, nonce: nonce)
        let tag = try makeTag(header: header, body: body, nonce: nonce)
        let wire = Data(header + enc + tag + [
            UInt8(truncatingIfNeeded: serial >> 8),
            UInt8(truncatingIfNeeded: serial)
        ])
        tx = serial
        return (wire, serial)
    }

    public func decrypt(_ wire: Data) throws -> (plain: Data, serial: UInt32) {
        let bytes = Array(wire)
        guard bytes.count >= 13, bytes[0] == 0x5A, bytes[1] == 0xA5,
              Int(bytes[2]) <= NinebotEnc2Frame.maxPayload,
              bytes.count == Int(bytes[2]) + 13 else {
            throw NinebotEnc2Error.message("密文帧长度异常 \(bytes.count)")
        }
        let bodyEnd = bytes.count - 6
        let header = Array(bytes.prefix(3))
        let enc = Array(bytes[3..<bodyEnd])
        let low = UInt32(bytes[bytes.count - 2]) << 8 | UInt32(bytes[bytes.count - 1])
        var high = rx & 0xFFFF_0000
        if (low & 0x8000) == 0, (rx & 0x8000) != 0 {
            guard high < 0xFFFF_0000 else {
                throw NinebotEnc2Error.message("Enc2 接收序号耗尽")
            }
            high += 0x1_0000
        }
        let serial = high | low
        if serial == 0 {
            guard rx == 0, tx == 0 else {
                throw NinebotEnc2Error.message("Enc2 序号回退")
            }
            let mask = try aes(Self.constant)
            let body = enc.enumerated().map { $0.element ^ mask[$0.offset % 16] }
            let cs = UInt16(bytes[bodyEnd + 2]) | UInt16(bytes[bodyEnd + 3]) << 8
            guard Self.checksum(body) == cs else {
                throw NinebotEnc2Error.message("PRE_COMM 校验失败（设备名 key1 不对，或车不走 Enc2）")
            }
            return (Data(header + body), 0)
        }
        guard serial > rx else {
            throw NinebotEnc2Error.message("序号过期 \(serial) <= \(rx)")
        }
        let nonce = makeNonce(serial)
        let body = try crypt(enc, nonce: nonce)
        let expected = try makeTag(header: header, body: body, nonce: nonce)
        var diff: UInt8 = 0
        for i in 0..<4 { diff |= expected[i] ^ bytes[bodyEnd + i] }
        guard diff == 0 else {
            throw NinebotEnc2Error.message("CBC-MAC TAG 校验失败（密钥不匹配）")
        }
        rx = serial
        return (Data(header + body), serial)
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt16 {
        ~bytes.reduce(UInt16(0)) { $0 &+ UInt16($1) }
    }

    private func makeNonce(_ serial: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: serial >> 24),
            UInt8(truncatingIfNeeded: serial >> 16),
            UInt8(truncatingIfNeeded: serial >> 8),
            UInt8(truncatingIfNeeded: serial)
        ] + auth.prefix(8)
    }

    private func crypt(_ input: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        var out = input
        for start in stride(from: 0, to: input.count, by: 16) {
            let block = UInt8(truncatingIfNeeded: start / 16 + 1)
            let mask = try aes([1] + nonce + [0, 0, block])
            let n = min(16, input.count - start)
            for off in 0..<n { out[start + off] ^= mask[off] }
        }
        return out
    }

    private func makeTag(header: [UInt8], body: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        var tag = try aes([0x59] + nonce + [0, 0, UInt8(truncatingIfNeeded: body.count)])
        let extra = header + [UInt8](repeating: 0, count: 13)
        tag = try aes(zip(tag, extra).map { $0 ^ $1 })
        for start in stride(from: 0, to: body.count, by: 16) {
            var block = [UInt8](repeating: 0, count: 16)
            let n = min(16, body.count - start)
            for off in 0..<n { block[off] = body[start + off] }
            tag = try aes(zip(tag, block).map { $0 ^ $1 })
        }
        let mask = try aes([1] + nonce + [0, 0, 0])
        return (0..<4).map { tag[$0] ^ mask[$0] }
    }

    private func aes(_ input: [UInt8]) throws -> [UInt8] {
        guard input.count == 16 else {
            throw NinebotEnc2Error.message("AES 输入必须 16 字节")
        }
        return NinebotAES128.encryptBlock(key: key, block: input)
    }
}

// MARK: - Advertisement, Credential & Protocol Command Models

/// Ninebot BLE manufacturer advertisement parser (`0x4E42` / `0x4E43` / `0x1F0F`).
public struct NinebotAdvInfo: Equatable, Sendable {
    public let manufacturer: UInt16
    public let version: UInt8
    public let model: UInt16?
    public let serial: Data?
    public let rssi: Int
    public let raw: Data

    public init(manufacturer: UInt16, version: UInt8, model: UInt16?, serial: Data?, rssi: Int, raw: Data) {
        self.manufacturer = manufacturer
        self.version = version
        self.model = model
        self.serial = serial
        self.rssi = rssi
        self.raw = raw
    }

    public var versionLabel: String { "v\(version)" }
    public var isV3: Bool { version == 3 }

    public static func parse(_ data: Data, rssi: Int) -> NinebotAdvInfo? {
        let raw = Array(data)
        guard raw.count >= 4 else { return nil }
        let mfr = UInt16(raw[0]) << 8 | UInt16(raw[1])
        guard [0x4E42, 0x4E43, 0x1F0F].contains(mfr) else { return nil }
        let payloadBytes = Array(raw[2..<(raw.count - 1)])
        var version: UInt8 = 0
        var model: UInt16?
        var serial: Data?
        switch mfr {
        case 0x4E42:
            guard payloadBytes.count >= 2 else { return nil }
            version = payloadBytes[1]
            let kind = payloadBytes[0]
            if (1...15).contains(kind) {
                if payloadBytes.count >= 4 {
                    model = UInt16(kind) << 8 | UInt16(payloadBytes[3])
                }
            } else {
                model = UInt16(kind)
            }
        case 0x4E43:
            guard payloadBytes.count >= 3 else { return nil }
            model = UInt16(payloadBytes[0]) << 8 | UInt16(payloadBytes[1])
            version = payloadBytes[2]
        default:
            guard !payloadBytes.isEmpty else { return nil }
            version = payloadBytes[0] & 0x0F
            var pos = 1
            while pos < payloadBytes.count {
                let marker = payloadBytes[pos]
                pos += 1
                let type = marker >> 5
                let len = Int(marker & 31)
                guard pos + len <= payloadBytes.count else { break }
                let value = Array(payloadBytes[pos..<(pos + len)])
                pos += len
                if type == 0, len == 2 {
                    model = UInt16(value[0]) << 8 | UInt16(value[1])
                } else if (1...3).contains(type), len > 0 {
                    serial = Data(value)
                }
            }
        }
        return NinebotAdvInfo(
            manufacturer: mfr,
            version: version,
            model: model,
            serial: serial,
            rssi: rssi,
            raw: Data(raw)
        )
    }

    public var summary: String {
        var parts = [versionLabel]
        if let m = model { parts.append("model=\(m)") }
        if let s = serial { parts.append("advSN=\(s.count)B") }
        parts.append("\(rssi)dBm")
        return parts.joined(separator: " · ")
    }
}

/// Dual NUS channel identifier for Ninebot vehicles.
public enum NinebotNUSChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case nordic = "nordic"    // 6E400001-B5A3-F393-E0A9-E50E24DCCA9E (write 0002 / notify 0003)
    case ninebot = "ninebot"  // 6E400001-0000-0000-006E-696E65626F74 (write 0002 / notify 0004)

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nordic: return "Nordic NUS (0002/0003)"
        case .ninebot: return "九号 NUS (0002/0004)"
        }
    }

    public var shortTag: String {
        switch self {
        case .nordic: return "Nordic-0003"
        case .ninebot: return "Ninebot-0004"
        }
    }

    public var writeCharacteristicUUID: String {
        switch self {
        case .nordic: return "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
        case .ninebot: return "6E400002-0000-0000-006E-696E65626F74"
        }
    }

    public var notifyCharacteristicUUID: String {
        switch self {
        case .nordic: return "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"
        case .ninebot: return "6E400004-0000-0000-006E-696E65626F74"
        }
    }
}

/// Ninebot Enc2 credential with version-tolerant `Codable` and legacy NinebotKey JSON compatibility.
public struct NinebotCredential: Codable, Equatable, Sendable {
    public var snHex: String
    public var pwdHex: String
    public var btName: String
    public var authParamHex: String
    public var ident: String
    public var advVersion: Int?
    public var model: Int?
    public var peripheralUUID: String
    public var nusChannel: NinebotNUSChannel?
    public var bleBoardAddr: UInt8?
    public var createdAt: Date

    public enum CodingKeys: String, CodingKey {
        case snHex
        case pwdHex
        case btName
        case authParamHex
        case ident
        case advVersion
        case model
        case peripheralUUID
        case nusChannel
        case bleBoardAddr
        case createdAt
    }

    public init(
        snHex: String = "",
        pwdHex: String,
        btName: String = "",
        authParamHex: String = "",
        ident: String = "",
        advVersion: Int? = nil,
        model: Int? = nil,
        peripheralUUID: String = "",
        nusChannel: NinebotNUSChannel? = nil,
        bleBoardAddr: UInt8? = nil,
        createdAt: Date = Date()
    ) {
        self.snHex = snHex
        self.pwdHex = pwdHex
        self.btName = btName
        self.authParamHex = authParamHex
        self.ident = ident
        self.advVersion = advVersion
        self.model = model
        self.peripheralUUID = peripheralUUID
        self.nusChannel = nusChannel
        self.bleBoardAddr = bleBoardAddr
        self.createdAt = createdAt
    }

    /// Tolerant decoder: unknown `nusChannel` values decode as `nil` without failing or losing `pwdHex`/`snHex`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.snHex = (try? container.decodeIfPresent(String.self, forKey: .snHex)) ?? ""
        self.pwdHex = (try? container.decodeIfPresent(String.self, forKey: .pwdHex)) ?? ""
        self.btName = (try? container.decodeIfPresent(String.self, forKey: .btName)) ?? ""
        self.authParamHex = (try? container.decodeIfPresent(String.self, forKey: .authParamHex)) ?? ""
        self.ident = (try? container.decodeIfPresent(String.self, forKey: .ident)) ?? ""
        self.advVersion = try? container.decodeIfPresent(Int.self, forKey: .advVersion)
        self.model = try? container.decodeIfPresent(Int.self, forKey: .model)
        self.peripheralUUID = (try? container.decodeIfPresent(String.self, forKey: .peripheralUUID)) ?? ""
        if let rawChannel = try? container.decodeIfPresent(String.self, forKey: .nusChannel) {
            self.nusChannel = NinebotNUSChannel(rawValue: rawChannel)
        } else {
            self.nusChannel = nil
        }
        self.bleBoardAddr = try? container.decodeIfPresent(UInt8.self, forKey: .bleBoardAddr)
        self.createdAt = Self.decodeLossyDate(from: container, forKey: .createdAt) ?? Date()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(snHex, forKey: .snHex)
        try container.encode(pwdHex, forKey: .pwdHex)
        try container.encode(btName, forKey: .btName)
        try container.encode(authParamHex, forKey: .authParamHex)
        try container.encode(ident, forKey: .ident)
        try container.encodeIfPresent(advVersion, forKey: .advVersion)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encode(peripheralUUID, forKey: .peripheralUUID)
        try container.encodeIfPresent(nusChannel?.rawValue, forKey: .nusChannel)
        try container.encodeIfPresent(bleBoardAddr, forKey: .bleBoardAddr)
        try container.encode(createdAt, forKey: .createdAt)
    }

    public var isValid: Bool {
        guard let pwd = NinebotHex.decode(pwdHex), pwd.count == 16 else { return false }
        return true
    }

    public var pwdMasked: String {
        guard pwdHex.count >= 8 else { return "••••" }
        return "\(pwdHex.prefix(4))••••••••\(pwdHex.suffix(4))"
    }

    /// Exports JSON compatible with NinebotKey / legacy NinebotDash backups.
    public var exportJSON: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let dict: [String: Any] = [
            "sn": snHex,
            "pwd": pwdHex,
            "bt_name": btName,
            "auth_param": authParamHex,
            "adv_version": advVersion ?? -1,
            "model": model ?? -1,
            "ident": ident,
            "nus_channel": nusChannel?.rawValue ?? "",
            "ble_board": Int(bleBoardAddr ?? 0x04),
            "peripheral_uuid": peripheralUUID,
            "created_at": f.string(from: createdAt),
            "tool": "ERideDash-Enc2"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// Parses NinebotKey / NinebotDash JSON credential exports cleanly.
    public static func parseJSON(_ rawText: String) -> NinebotCredential? {
        guard let data = rawText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let pwd = (obj["pwd"] as? String ?? obj["password"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pwdData = NinebotHex.decode(pwd), pwdData.count == 16 else { return nil }
        let sn = (obj["sn"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let btName = (obj["bt_name"] as? String ?? obj["btName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let authParam = (obj["auth_param"] as? String ?? obj["authParam"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ident = (obj["ident"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let peripheralUUID = (obj["peripheral_uuid"] as? String ?? obj["peripheralUUID"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let channel = (obj["nus_channel"] as? String ?? obj["nusChannel"] as? String).flatMap { NinebotNUSChannel(rawValue: $0) }
        let bleAddr = (obj["ble_board"] as? Int).map { UInt8(truncatingIfNeeded: $0) }
        let advVer = (obj["adv_version"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        let modelVal = (obj["model"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        return NinebotCredential(
            snHex: sn,
            pwdHex: NinebotHex.encode(pwdData),
            btName: btName,
            authParamHex: authParam,
            ident: ident,
            advVersion: advVer,
            model: modelVal,
            peripheralUUID: peripheralUUID,
            nusChannel: channel,
            bleBoardAddr: bleAddr,
            createdAt: Date()
        )
    }

    private static func decodeLossyDate(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Date? {
        if let date = try? container.decodeIfPresent(Date.self, forKey: key),
           date.timeIntervalSinceReferenceDate.isFinite {
            return date
        }
        if let isoString = try? container.decodeIfPresent(String.self, forKey: key) {
            let iso = ISO8601DateFormatter()
            if let parsed = iso.date(from: isoString) {
                return parsed
            }
        }
        if let interval = try? container.decodeIfPresent(Double.self, forKey: key),
           interval.isFinite {
            return Date(timeIntervalSinceReferenceDate: interval)
        }
        return nil
    }
}

/// Scoped persistence adapter for `NinebotCredential` backed by `SecretStoreProtocol`.
public enum NinebotCredentialStorage {
    public static let secretKey = "ninebot_enc2_credential_v1"

    public static func load(
        profileID: UUID,
        pluginID: String = "vehicle.ninebot",
        secretStore: any SecretStoreProtocol
    ) -> CredentialLoadResult<NinebotCredential> {
        switch secretStore.loadProfileSecret(profileID: profileID, pluginID: pluginID, key: secretKey) {
        case .notConfigured:
            return .notConfigured
        case .corrupted(let reason):
            return .corrupted(reason: reason)
        case .loaded(let data):
            guard let credential = try? JSONDecoder().decode(NinebotCredential.self, from: data),
                  credential.isValid else {
                return .corrupted(reason: "九号 Enc2 凭证解码失败或密码长度无效")
            }
            return .loaded(credential)
        }
    }

    public static func save(
        _ credential: NinebotCredential,
        profileID: UUID,
        pluginID: String = "vehicle.ninebot",
        secretStore: any SecretStoreProtocol
    ) throws {
        guard credential.isValid else {
            throw NinebotEnc2Error.message("无效的九号 Enc2 凭证（密码必须为 16 字节）")
        }
        let data = try JSONEncoder().encode(credential)
        try secretStore.saveProfileSecret(data, profileID: profileID, pluginID: pluginID, key: secretKey)
    }

    public static func delete(
        profileID: UUID,
        pluginID: String = "vehicle.ninebot",
        secretStore: any SecretStoreProtocol
    ) throws {
        try secretStore.deleteProfileSecret(profileID: profileID, pluginID: pluginID, key: secretKey)
    }
}

/// TFT 5"/7" projection wake mode (`0x23:0x71 idx=0x00`).
public enum NinebotTFTProjectionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "standard"
    case compatNav = "compat_nav"

    public var id: String { rawValue }

    public var payloadByte: UInt8 {
        switch self {
        case .standard: return 0x01
        case .compatNav: return 0x02
        }
    }

    public var displayName: String {
        switch self {
        case .standard: return "标准投屏模式（推荐默认）"
        case .compatNav: return "兼容导航模式（备用）"
        }
    }

    public var shortName: String {
        switch self {
        case .standard: return "标准投屏"
        case .compatNav: return "兼容导航"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NinebotTFTProjectionMode(rawValue: raw) ?? .standard
    }
}

/// Whitelisted TFT `0x23:0x71` display wake/keepalive/exit commands.
public enum NinebotTFTProjectionCommand: Equatable, Sendable {
    case start(NinebotTFTProjectionMode)
    case stop
    case keepalive
    case ackExit

    public var indexByte: UInt8 {
        switch self {
        case .start, .stop: return 0x00
        case .keepalive: return 0x30
        case .ackExit: return 0xFF
        }
    }

    public var payloadData: Data {
        switch self {
        case .start(let mode): return Data([mode.payloadByte])
        case .stop: return Data([0x00])
        case .keepalive: return Data([0x01])
        case .ackExit: return Data()
        }
    }

    public var label: String {
        switch self {
        case .start(let mode): return "开屏(\(mode.shortName) 0x00:[0x\(String(format: "%02X", mode.payloadByte))])"
        case .stop: return "退出投屏(0x00:[0x00])"
        case .keepalive: return "投屏心跳(0x30:[0x01])"
        case .ackExit: return "应答退出(0xFF:[])"
        }
    }

    public func makeFrame(tftBoard: UInt8 = NinebotRegisterTable.twoWheeler.tftBoard) -> NinebotEnc2Frame {
        NinebotEnc2Frame(
            src: NinebotEnc2Frame.appAddress,
            dst: tftBoard,
            cmd: 0x71,
            idx: indexByte,
            payload: payloadData
        )
    }
}

/// Whitelisted native overlay light/dark appearance sync (`0x23:0x06 idx=0xF7`).
public enum NinebotNativeOverlayCommand {
    public static let commandCode: UInt8 = 0x06
    public static let indexByte: UInt8 = 0xF7

    public static func makeFrame(
        isLight: Bool,
        tftBoard: UInt8 = NinebotRegisterTable.twoWheeler.tftBoard
    ) -> NinebotEnc2Frame {
        NinebotEnc2Frame(
            src: NinebotEnc2Frame.appAddress,
            dst: tftBoard,
            cmd: commandCode,
            idx: indexByte,
            payload: Data([isLight ? 0x01 : 0x00])
        )
    }
}

// MARK: - Unified Register Table & Vehicle Config

/// Single canonical field enumeration driving both polling and reply decoding.
public enum NinebotRegisterField: String, CaseIterable, Codable, Hashable, Sendable {
    case battery
    case mainPower
    case disStatus
    case estimatedRange
    case remainingRange
    case voltage
    case tirePressure
    case referenceSpeed
    case power
}

/// Read-only Ninebot register specification (`cmd=0x01`).
public struct NinebotRegisterSpec: Codable, Equatable, Hashable, Sendable {
    public var board: UInt8
    public var register: UInt8
    public var length: UInt8
    public var enabled: Bool

    public init(board: UInt8, register: UInt8, length: UInt8, enabled: Bool = true) {
        self.board = board
        self.register = register
        self.length = length
        self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.board = (try? container.decodeIfPresent(UInt8.self, forKey: .board)) ?? 0x01
        self.register = (try? container.decodeIfPresent(UInt8.self, forKey: .register)) ?? 0xB5
        self.length = (try? container.decodeIfPresent(UInt8.self, forKey: .length)) ?? 2
        self.enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }

    public func makeReadFrame() -> NinebotEnc2Frame {
        NinebotEnc2Frame(
            src: NinebotEnc2Frame.appAddress,
            dst: board,
            cmd: 0x01,
            idx: register,
            payload: Data([length])
        )
    }

    public var hexTag: String {
        String(format: "0x%02X:0x%02X", board, register)
    }
}

/// Unified Ninebot bus board addresses & register table (single source of truth for polling and decoding).
public struct NinebotRegisterTable: Codable, Equatable, Sendable {
    public var bleBoard: UInt8
    public var disBoard: UInt8
    public var vcuBoard: UInt8
    public var tftBoard: UInt8

    public var batteryReg: NinebotRegisterSpec
    public var voltageReg: NinebotRegisterSpec
    public var estimatedRangeReg: NinebotRegisterSpec
    public var remainingRangeReg: NinebotRegisterSpec
    public var disStatusReg: NinebotRegisterSpec
    public var mainPowerReg: NinebotRegisterSpec
    public var tirePressureReg: NinebotRegisterSpec
    public var referenceSpeedReg: NinebotRegisterSpec
    public var powerReg: NinebotRegisterSpec

    public init(
        bleBoard: UInt8 = 0x04,
        disBoard: UInt8 = 0x01,
        vcuBoard: UInt8 = 0x09,
        tftBoard: UInt8 = 0x23,
        batteryReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0xB5, length: 2),
        voltageReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0x33, length: 2),
        estimatedRangeReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0xAF, length: 2),
        remainingRangeReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0x25, length: 2),
        disStatusReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0xB2, length: 2),
        mainPowerReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x09, register: 0x03, length: 2),
        tirePressureReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x04, register: 0x8A, length: UInt8(TirePressureReading.ninebotPayloadLength)),
        referenceSpeedReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0x26, length: 2),
        powerReg: NinebotRegisterSpec = NinebotRegisterSpec(board: 0x01, register: 0xBD, length: 2)
    ) {
        self.bleBoard = bleBoard
        self.disBoard = disBoard
        self.vcuBoard = vcuBoard
        self.tftBoard = tftBoard
        self.batteryReg = batteryReg
        self.voltageReg = voltageReg
        self.estimatedRangeReg = estimatedRangeReg
        self.remainingRangeReg = remainingRangeReg
        self.disStatusReg = disStatusReg
        self.mainPowerReg = mainPowerReg
        self.tirePressureReg = tirePressureReg
        self.referenceSpeedReg = referenceSpeedReg
        self.powerReg = powerReg
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.twoWheeler
        self.bleBoard = (try? container.decodeIfPresent(UInt8.self, forKey: .bleBoard)) ?? defaults.bleBoard
        self.disBoard = (try? container.decodeIfPresent(UInt8.self, forKey: .disBoard)) ?? defaults.disBoard
        self.vcuBoard = (try? container.decodeIfPresent(UInt8.self, forKey: .vcuBoard)) ?? defaults.vcuBoard
        self.tftBoard = (try? container.decodeIfPresent(UInt8.self, forKey: .tftBoard)) ?? defaults.tftBoard
        self.batteryReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .batteryReg)) ?? defaults.batteryReg
        self.voltageReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .voltageReg)) ?? defaults.voltageReg
        self.estimatedRangeReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .estimatedRangeReg)) ?? defaults.estimatedRangeReg
        self.remainingRangeReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .remainingRangeReg)) ?? defaults.remainingRangeReg
        self.disStatusReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .disStatusReg)) ?? defaults.disStatusReg
        self.mainPowerReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .mainPowerReg)) ?? defaults.mainPowerReg
        self.tirePressureReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .tirePressureReg)) ?? defaults.tirePressureReg
        self.referenceSpeedReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .referenceSpeedReg)) ?? defaults.referenceSpeedReg
        self.powerReg = (try? container.decodeIfPresent(NinebotRegisterSpec.self, forKey: .powerReg)) ?? defaults.powerReg
    }

    /// Standard two-wheeler (Fz / Mz / Mmax2 / N3) preset (`vcuBoard = 0x09`, `bleBoard = 0x04`).
    public static let twoWheeler = NinebotRegisterTable()

    /// Scooter GT3 / G3 / ZT3 preset (`vcuBoard = 0x16`).
    public static let scooterGT3 = NinebotRegisterTable(
        bleBoard: 0x04,
        disBoard: 0x01,
        vcuBoard: 0x16,
        tftBoard: 0x23,
        mainPowerReg: NinebotRegisterSpec(board: 0x16, register: 0x03, length: 2)
    )

    /// Legacy scooter architecture preset (`bleBoard = 0x21`).
    public static let legacyScooter = NinebotRegisterTable(
        bleBoard: 0x21,
        disBoard: 0x01,
        vcuBoard: 0x09,
        tftBoard: 0x23,
        tirePressureReg: NinebotRegisterSpec(board: 0x21, register: 0x8A, length: UInt8(TirePressureReading.ninebotPayloadLength), enabled: false)
    )

    public func spec(for field: NinebotRegisterField) -> NinebotRegisterSpec {
        switch field {
        case .battery: return batteryReg
        case .mainPower: return mainPowerReg
        case .disStatus: return disStatusReg
        case .estimatedRange: return estimatedRangeReg
        case .remainingRange: return remainingRangeReg
        case .voltage: return voltageReg
        case .tirePressure: return tirePressureReg
        case .referenceSpeed: return referenceSpeedReg
        case .power: return powerReg
        }
    }

    public func matchField(board: UInt8, register: UInt8) -> NinebotRegisterField? {
        for field in NinebotRegisterField.allCases {
            let candidate = spec(for: field)
            if candidate.board == board && candidate.register == register {
                return field
            }
        }
        return nil
    }

    public mutating func updatingBLEBoard(_ address: UInt8) {
        let previous = bleBoard
        bleBoard = address
        if tirePressureReg.board == previous {
            tirePressureReg.board = address
        }
    }
}

/// Power register `0x01:0xBD` decoding mode (`i16 * 1W` standard vs `u16 * 0.1W` SPD swap quirk).
public enum NinebotPowerDecodingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standardWatts = "standard_watts"
    case deciWattsSPD = "deci_watts_spd"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standardWatts: return "标准功率 (i16 × 1W)"
        case .deciWattsSPD: return "SPD 兼容 (u16 × 0.1W)"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NinebotPowerDecodingMode(rawValue: raw) ?? .standardWatts
    }
}

/// Hardware bus architecture presets for Ninebot vehicles.
public enum NinebotVehiclePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case twoWheeler = "two_wheeler"
    case scooterGT3 = "scooter_gt3"
    case legacyScooter = "legacy_scooter"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .twoWheeler: return "主流二轮车 (VCU 0x09)"
        case .scooterGT3: return "九号 GT3/G3/ZT3 (VCU 0x16)"
        case .legacyScooter: return "老款滑板车 (BLE 0x21)"
        case .custom: return "自定义寄存器表"
        }
    }

    public var defaultRegisterTable: NinebotRegisterTable {
        switch self {
        case .twoWheeler, .custom: return .twoWheeler
        case .scooterGT3: return .scooterGT3
        case .legacyScooter: return .legacyScooter
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NinebotVehiclePreset(rawValue: raw) ?? .twoWheeler
    }
}

/// Per-vehicle configuration stored under `VehicleProfile.pluginConfigs["vehicle.ninebot"]`.
public struct NinebotVehicleConfig: Codable, Equatable, Sendable {
    public var preset: NinebotVehiclePreset
    public var registerTable: NinebotRegisterTable
    public var powerDecodingMode: NinebotPowerDecodingMode
    public var tftWakeEnabled: Bool
    public var tftProjectionMode: NinebotTFTProjectionMode
    public var autoReprojectOnPowerOn: Bool
    public var nativeOverlaySyncEnabled: Bool
    public var preferredChannel: NinebotNUSChannel?
    public var bleBoardAddr: UInt8
    public var boundPeripheralID: UUID?
    public var autoConnect: Bool
    public var readReferenceSpeed: Bool
    public var readPowerRegister: Bool

    public enum CodingKeys: String, CodingKey {
        case preset
        case registerTable
        case powerDecodingMode
        case tftWakeEnabled
        case tftProjectionMode
        case autoReprojectOnPowerOn
        case nativeOverlaySyncEnabled
        case preferredChannel
        case bleBoardAddr
        case boundPeripheralID
        case autoConnect
        case readReferenceSpeed
        case readPowerRegister
    }

    public init(
        preset: NinebotVehiclePreset = .twoWheeler,
        registerTable: NinebotRegisterTable? = nil,
        powerDecodingMode: NinebotPowerDecodingMode = .standardWatts,
        tftWakeEnabled: Bool = false,
        tftProjectionMode: NinebotTFTProjectionMode = .standard,
        autoReprojectOnPowerOn: Bool = true,
        nativeOverlaySyncEnabled: Bool = true,
        preferredChannel: NinebotNUSChannel? = nil,
        bleBoardAddr: UInt8? = nil,
        boundPeripheralID: UUID? = nil,
        autoConnect: Bool = true,
        readReferenceSpeed: Bool = true,
        readPowerRegister: Bool = true
    ) {
        self.preset = preset
        var table = registerTable ?? preset.defaultRegisterTable
        let resolvedBLE = bleBoardAddr ?? table.bleBoard
        table.updatingBLEBoard(resolvedBLE)
        table.referenceSpeedReg.enabled = readReferenceSpeed
        table.powerReg.enabled = readPowerRegister
        self.registerTable = table
        self.powerDecodingMode = powerDecodingMode
        self.tftWakeEnabled = tftWakeEnabled
        self.tftProjectionMode = tftProjectionMode
        self.autoReprojectOnPowerOn = autoReprojectOnPowerOn
        self.nativeOverlaySyncEnabled = nativeOverlaySyncEnabled
        self.preferredChannel = preferredChannel
        self.bleBoardAddr = resolvedBLE
        self.boundPeripheralID = boundPeripheralID
        self.autoConnect = autoConnect
        self.readReferenceSpeed = readReferenceSpeed
        self.readPowerRegister = readPowerRegister
    }

    public static func preset(_ preset: NinebotVehiclePreset, powerDecodingMode: NinebotPowerDecodingMode = .standardWatts) -> NinebotVehicleConfig {
        NinebotVehicleConfig(preset: preset, powerDecodingMode: powerDecodingMode)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = (try? container.decodeIfPresent(NinebotVehiclePreset.self, forKey: .preset)) ?? .twoWheeler
        self.preset = decodedPreset
        var table = (try? container.decodeIfPresent(NinebotRegisterTable.self, forKey: .registerTable)) ?? decodedPreset.defaultRegisterTable
        let decodedBoard = (try? container.decodeIfPresent(UInt8.self, forKey: .bleBoardAddr)) ?? table.bleBoard
        table.updatingBLEBoard(decodedBoard)
        let readRef = (try? container.decodeIfPresent(Bool.self, forKey: .readReferenceSpeed)) ?? table.referenceSpeedReg.enabled
        let readPwr = (try? container.decodeIfPresent(Bool.self, forKey: .readPowerRegister)) ?? table.powerReg.enabled
        table.referenceSpeedReg.enabled = readRef
        table.powerReg.enabled = readPwr
        self.registerTable = table
        self.powerDecodingMode = (try? container.decodeIfPresent(NinebotPowerDecodingMode.self, forKey: .powerDecodingMode)) ?? .standardWatts
        self.tftWakeEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .tftWakeEnabled)) ?? false
        self.tftProjectionMode = (try? container.decodeIfPresent(NinebotTFTProjectionMode.self, forKey: .tftProjectionMode)) ?? .standard
        self.autoReprojectOnPowerOn = (try? container.decodeIfPresent(Bool.self, forKey: .autoReprojectOnPowerOn)) ?? true
        self.nativeOverlaySyncEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .nativeOverlaySyncEnabled)) ?? true
        if let rawCh = try? container.decodeIfPresent(String.self, forKey: .preferredChannel) {
            self.preferredChannel = NinebotNUSChannel(rawValue: rawCh)
        } else {
            self.preferredChannel = nil
        }
        self.bleBoardAddr = decodedBoard
        self.boundPeripheralID = try? container.decodeIfPresent(UUID.self, forKey: .boundPeripheralID)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.readReferenceSpeed = readRef
        self.readPowerRegister = readPwr
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preset, forKey: .preset)
        try container.encode(registerTable, forKey: .registerTable)
        try container.encode(powerDecodingMode, forKey: .powerDecodingMode)
        try container.encode(tftWakeEnabled, forKey: .tftWakeEnabled)
        try container.encode(tftProjectionMode, forKey: .tftProjectionMode)
        try container.encode(autoReprojectOnPowerOn, forKey: .autoReprojectOnPowerOn)
        try container.encode(nativeOverlaySyncEnabled, forKey: .nativeOverlaySyncEnabled)
        try container.encodeIfPresent(preferredChannel?.rawValue, forKey: .preferredChannel)
        try container.encode(bleBoardAddr, forKey: .bleBoardAddr)
        try container.encodeIfPresent(boundPeripheralID, forKey: .boundPeripheralID)
        try container.encode(autoConnect, forKey: .autoConnect)
        try container.encode(readReferenceSpeed, forKey: .readReferenceSpeed)
        try container.encode(readPowerRegister, forKey: .readPowerRegister)
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = "vehicle.ninebot") -> NinebotVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(NinebotVehicleConfig.self, from: data) else {
            return NinebotVehicleConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }
}

// MARK: - TirePressureReading 0x04:0x8A Decoder

public extension TirePressureReading {
    static let ninebotPayloadLength: Int = 10

    /// Decodes BLE board `0x04:0x8A` 10-byte `rTirePressureRealTimeInfo` payload (`[UInt8]`-safe on `Data` slices).
    static func decodeNinebot0x8A(_ data: Data) -> TirePressureReading? {
        let bytes = Array(data)
        guard bytes.count >= ninebotPayloadLength else { return nil }
        func sample(_ idx: Int) -> Double? {
            bytes[idx] == 0 ? nil : Double(bytes[idx])
        }
        return TirePressureReading(
            frontPressureBar: sample(3).map { $0 / 50.0 },
            frontTemperatureC: sample(5).map { $0 - 40.0 },
            rearPressureBar: sample(2).map { $0 / 50.0 },
            rearTemperatureC: sample(4).map { $0 - 40.0 }
        )
    }
}

// MARK: - Session & Telemetry State

/// Session epoch guard preventing stale TFT `0x23:0x71` retries and late ACKs across start/stop boundaries.
public struct NinebotTFTSessionGuard: Equatable, Sendable {
    public private(set) var currentEpoch: UInt64 = 0
    public private(set) var pendingStartEpoch: UInt64?
    public private(set) var pendingStartMode: NinebotTFTProjectionMode?
    public private(set) var attempts: Int = 0

    public init() {}

    public mutating func beginStart(mode: NinebotTFTProjectionMode) -> UInt64 {
        currentEpoch &+= 1
        pendingStartEpoch = currentEpoch
        pendingStartMode = mode
        attempts = 0
        return currentEpoch
    }

    @discardableResult
    public mutating func invalidate() -> UInt64 {
        currentEpoch &+= 1
        pendingStartEpoch = nil
        pendingStartMode = nil
        attempts = 0
        return currentEpoch
    }

    public func isValidStartEpoch(_ epoch: UInt64, mode: NinebotTFTProjectionMode) -> Bool {
        pendingStartEpoch == epoch && currentEpoch == epoch && pendingStartMode == mode
    }

    public mutating func recordAttempt(epoch: UInt64, mode: NinebotTFTProjectionMode) -> Int? {
        guard isValidStartEpoch(epoch, mode: mode) else { return nil }
        attempts += 1
        return attempts
    }

    public mutating func consumeStartAck() -> NinebotTFTProjectionMode? {
        guard let pendingEpoch = pendingStartEpoch,
              pendingEpoch == currentEpoch,
              let mode = pendingStartMode else {
            return nil
        }
        pendingStartEpoch = nil
        pendingStartMode = nil
        attempts = 0
        return mode
    }
}

/// Ninebot BLE authentication/session state for diagnostics and pairing UI.
public enum NinebotBLEConnectionState: Equatable, Sendable {
    case idle
    case bluetoothUnavailable(String)
    case scanning
    case connecting(String)
    case connectedRaw(String)
    case authenticating(String)
    case authenticated(String)
    case reconnecting(String)

    public var isGATTConnected: Bool {
        switch self {
        case .connectedRaw, .authenticating, .authenticated: return true
        default: return false
        }
    }

    public var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }

    public var statusText: String {
        switch self {
        case .idle: return "未连接"
        case .bluetoothUnavailable(let msg): return msg
        case .scanning: return "扫描九号车辆…"
        case .connecting(let n): return "正在连接 \(n)…"
        case .connectedRaw(let n): return "已连 \(n)（待认证）"
        case .authenticating(let n): return "正在 Enc2 握手 \(n)…"
        case .authenticated(let n): return "已认证 \(n)"
        case .reconnecting(let r): return "重连中（\(r)）"
        }
    }
}

/// Read-only Ninebot vehicle/BMS telemetry snapshot with unified register decoding.
public struct NinebotVehicleTelemetry: Equatable, Sendable {
    public var originalBatteryPercent: Double?
    public var vehicleVoltageV: Double?
    public var estimatedRangeKm: Double?
    public var remainingRangeKm: Double?
    public var disStatusRaw: UInt16?
    public var mainPowerRaw: UInt16?
    public var mainPowerOn: Bool?
    public var powerWatts: Double?
    public var tirePressure: TirePressureReading
    public var referenceDashSpeedKmh: Double?
    public var rawRegistersHex: [String: String]
    public var lastUpdatedUptime: TimeInterval
    public var successfulReads: Int
    public var failedReads: Int

    public init(
        originalBatteryPercent: Double? = nil,
        vehicleVoltageV: Double? = nil,
        estimatedRangeKm: Double? = nil,
        remainingRangeKm: Double? = nil,
        disStatusRaw: UInt16? = nil,
        mainPowerRaw: UInt16? = nil,
        mainPowerOn: Bool? = nil,
        powerWatts: Double? = nil,
        tirePressure: TirePressureReading = TirePressureReading(),
        referenceDashSpeedKmh: Double? = nil,
        rawRegistersHex: [String: String] = [:],
        lastUpdatedUptime: TimeInterval = 0,
        successfulReads: Int = 0,
        failedReads: Int = 0
    ) {
        self.originalBatteryPercent = originalBatteryPercent
        self.vehicleVoltageV = vehicleVoltageV
        self.estimatedRangeKm = estimatedRangeKm
        self.remainingRangeKm = remainingRangeKm
        self.disStatusRaw = disStatusRaw
        self.mainPowerRaw = mainPowerRaw
        self.mainPowerOn = mainPowerOn
        self.powerWatts = powerWatts
        self.tirePressure = tirePressure
        self.referenceDashSpeedKmh = referenceDashSpeedKmh
        self.rawRegistersHex = rawRegistersHex
        self.lastUpdatedUptime = lastUpdatedUptime
        self.successfulReads = successfulReads
        self.failedReads = failedReads
    }

    public var bestRangeKm: Double? {
        if let est = estimatedRangeKm, est > 0, est < 500 { return est }
        if let rem = remainingRangeKm, rem > 0, rem < 500 { return rem }
        return nil
    }

    public func isFresh(nowUptime: TimeInterval, maxAge: TimeInterval = 12.0) -> Bool {
        lastUpdatedUptime > 0 && (nowUptime - lastUpdatedUptime) <= maxAge
    }

    /// Decodes a Ninebot register reply (`cmd=0x04` or `0x01`) using `NinebotRegisterTable` as single source of truth.
    @discardableResult
    public mutating func applyRegisterReply(
        _ frame: NinebotEnc2Frame,
        table: NinebotRegisterTable = .twoWheeler,
        powerDecodingMode: NinebotPowerDecodingMode = .standardWatts,
        nowUptime: TimeInterval,
        lastKnownMainPowerOn: inout Bool?
    ) -> (matchedField: NinebotRegisterField?, matchedTag: String?, mainPowerTransition: (Bool, Bool)?) {
        guard frame.dst == NinebotEnc2Frame.appAddress,
              frame.cmd == 0x04 || frame.cmd == 0x01 else {
            return (nil, nil, nil)
        }

        successfulReads += 1
        lastUpdatedUptime = nowUptime

        let regTag = String(format: "0x%02X:0x%02X", frame.src, frame.idx)
        rawRegistersHex[regTag] = frame.payloadHex

        guard let field = table.matchField(board: frame.src, register: frame.idx) else {
            return (nil, regTag, nil)
        }

        let payloadBytes = Array(frame.payload)
        let u16Value: UInt16? = payloadBytes.count >= 2
            ? (UInt16(payloadBytes[0]) | (UInt16(payloadBytes[1]) << 8))
            : nil

        var transition: (Bool, Bool)?

        switch field {
        case .battery:
            if let low = payloadBytes.first, payloadBytes.count <= 2, low <= 100 {
                originalBatteryPercent = Double(low)
            }
        case .tirePressure:
            if let parsed = TirePressureReading.decodeNinebot0x8A(frame.payload) {
                tirePressure = parsed
            }
        case .voltage:
            if let raw = u16Value, raw != 0xFFFF {
                let volts = Double(raw) * 0.01
                if volts >= 20.0 && volts <= 120.0 {
                    vehicleVoltageV = volts
                }
            }
        case .estimatedRange:
            if let raw = u16Value, raw != 0xFFFF {
                let km = Double(raw) * 0.1
                if km > 0 && km < 500 {
                    estimatedRangeKm = km
                }
            }
        case .remainingRange:
            if let raw = u16Value, raw != 0xFFFF {
                let km = Double(raw) * 0.1
                if km > 0 && km < 500 {
                    remainingRangeKm = km
                }
            }
        case .disStatus:
            if let raw = u16Value {
                disStatusRaw = raw
            }
        case .mainPower:
            if let raw = u16Value {
                mainPowerRaw = raw
                let isOn = raw != 0
                mainPowerOn = isOn
                if let prev = lastKnownMainPowerOn, prev != isOn {
                    transition = (prev, isOn)
                }
                lastKnownMainPowerOn = isOn
            }
        case .referenceSpeed:
            if let raw = u16Value, raw != 0xFFFF, raw <= 3000 {
                referenceDashSpeedKmh = Double(raw) * 0.1
            }
        case .power:
            if let raw = u16Value {
                switch powerDecodingMode {
                case .standardWatts:
                    if raw != 0x7FFF && raw != 0x8000 {
                        let watts = Double(Int16(bitPattern: raw))
                        if (-15_000.0...25_000.0).contains(watts) {
                            powerWatts = watts
                        }
                    }
                case .deciWattsSPD:
                    if raw != 0xFFFF {
                        let watts = Double(raw) * 0.1
                        if (0.0...6_500.0).contains(watts) {
                            powerWatts = watts
                        }
                    }
                }
            }
        }

        return (field, regTag, transition)
    }
}

/// ATT MTU-aware BLE write chunker backed by `[UInt8]` slicing (zero `subdata(in:)`).
public enum NinebotBLEWriteChunker {
    public static func effectiveChunkSize(maxWriteLength: Int) -> Int {
        max(20, maxWriteLength)
    }

    public static func split(_ data: Data, maxWriteLength: Int) -> [Data] {
        let bytes = Array(data)
        guard !bytes.isEmpty else { return [] }
        let chunkSize = effectiveChunkSize(maxWriteLength: maxWriteLength)
        if bytes.count <= chunkSize {
            return [Data(bytes)]
        }
        var chunks: [Data] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunkSize, bytes.count)
            chunks.append(Data(bytes[offset..<end]))
            offset = end
        }
        return chunks
    }
}
