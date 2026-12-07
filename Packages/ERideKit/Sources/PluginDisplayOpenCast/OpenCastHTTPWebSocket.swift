// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room HTTP/1.1 parser, MJPEG/HTML5 endpoints, RFC 6455 WebSocket codec, and CommandGuardPolicy.

import CryptoKit
import ERideDomain
import Foundation

public struct OpenCastHTTPRequest: Equatable, Sendable {
    public let method: String
    public let rawTarget: String
    public let path: String
    public let httpVersion: String
    public let headers: [String: String]

    public func header(named name: String) -> String? { headers[name.lowercased()] }
}

public enum OpenCastHTTPParseResult: Equatable, Sendable {
    case incomplete
    case parsed(OpenCastHTTPRequest, remainingBytes: [UInt8])
    case error(status: Int, reason: String)
}

public enum OpenCastHTTPParser {
    public static let maxHeaderBytes = 16_384

    public static func parse(_ data: Data) -> OpenCastHTTPParseResult { parse(bytes: [UInt8](data)) }

    public static func parse(bytes: [UInt8]) -> OpenCastHTTPParseResult {
        let limit = min(bytes.count, maxHeaderBytes)
        var headerLength: Int?
        var terminatorLength = 0
        if limit >= 4 {
            for idx in 0...(limit - 4) where bytes[idx] == 0x0D && bytes[idx + 1] == 0x0A && bytes[idx + 2] == 0x0D && bytes[idx + 3] == 0x0A {
                headerLength = idx; terminatorLength = 4; break
            }
        }
        if headerLength == nil && limit >= 2 {
            for idx in 0...(limit - 2) where bytes[idx] == 0x0A && bytes[idx + 1] == 0x0A {
                headerLength = idx; terminatorLength = 2; break
            }
        }
        guard let headerEnd = headerLength else {
            return bytes.count > maxHeaderBytes ? .error(status: 431, reason: "Request Header Fields Too Large") : .incomplete
        }
        guard headerEnd + terminatorLength <= maxHeaderBytes else {
            return .error(status: 431, reason: "Request Header Fields Too Large")
        }
        guard let headerString = String(bytes: Array(bytes.prefix(headerEnd)), encoding: .utf8) else {
            return .error(status: 400, reason: "Bad Request")
        }

        let rawLines = headerString.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard let requestLine = rawLines.first, !requestLine.isEmpty else { return .error(status: 400, reason: "Bad Request") }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else { return .error(status: 400, reason: "Bad Request") }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let version = String(parts[2]).uppercased()
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isLetter }), rawTarget.hasPrefix("/"), version.hasPrefix("HTTP/1.") else {
            return .error(status: 400, reason: "Bad Request")
        }

        var headers: [String: String] = [:]
        for lineSub in rawLines.dropFirst() where !lineSub.isEmpty {
            guard let colonIdx = lineSub.firstIndex(of: ":") else { return .error(status: 400, reason: "Bad Request") }
            let key = String(lineSub[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(where: { $0.isWhitespace }) else { return .error(status: 400, reason: "Bad Request") }
            let lowerKey = key.lowercased()
            let val = String(lineSub[lineSub.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            headers[lowerKey] = headers[lowerKey].map { $0.isEmpty ? val : "\($0), \(val)" } ?? val
        }

        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget
        return .parsed(
            OpenCastHTTPRequest(method: method, rawTarget: rawTarget, path: path, httpVersion: version, headers: headers),
            remainingBytes: Array(bytes.dropFirst(headerEnd + terminatorLength))
        )
    }
}

public enum OpenCastWebSocketOpcode: UInt8, Equatable, Sendable {
    case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
    public var isControl: Bool { rawValue >= 0x8 }
}

public struct OpenCastWebSocketFrame: Equatable, Sendable {
    public let fin: Bool
    public let rsv: UInt8
    public let opcode: OpenCastWebSocketOpcode
    public let isMasked: Bool
    public let payload: [UInt8]

    public init(fin: Bool, rsv: UInt8 = 0, opcode: OpenCastWebSocketOpcode, isMasked: Bool, payload: [UInt8]) {
        self.fin = fin; self.rsv = rsv; self.opcode = opcode; self.isMasked = isMasked; self.payload = payload
    }
}

public enum OpenCastWebSocketUpgradeResult: Equatable, Sendable {
    case accepted(acceptKey: String)
    case rejected(status: Int, reason: String, extraHeaders: [(String, String)])

    public static func == (lhs: OpenCastWebSocketUpgradeResult, rhs: OpenCastWebSocketUpgradeResult) -> Bool {
        switch (lhs, rhs) {
        case (.accepted(let a), .accepted(let b)): return a == b
        case (.rejected(let s1, let r1, let h1), .rejected(let s2, let r2, let h2)):
            return s1 == s2 && r1 == r2 && h1.count == h2.count && zip(h1, h2).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }
}

public enum OpenCastWebSocketDecodeError: Error, Equatable, Sendable {
    case protocolError(closeCode: UInt16, detail: String)
}

public enum OpenCastHTTPWebSocket {
    public static let webSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    public static let mjpegBoundary = "frame"
    public static let maxInboundPayloadBytes = 65_536
    public static let maxOutboundPayloadBytes = 4 * 1024 * 1024

    public static func webSocketAcceptKey(for rawKey: String) -> String? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let keyBytes = Data(base64Encoded: trimmed), keyBytes.count == 16 else { return nil }
        return Data(Insecure.SHA1.hash(data: Data((trimmed + webSocketGUID).utf8))).base64EncodedString()
    }

    public static func validateWebSocketUpgrade(_ request: OpenCastHTTPRequest) -> OpenCastWebSocketUpgradeResult {
        guard request.method == "GET" else { return .rejected(status: 405, reason: "Method Not Allowed", extraHeaders: [("Allow", "GET")]) }
        guard let host = request.header(named: "host"), !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .rejected(status: 400, reason: "Bad Request", extraHeaders: [])
        }
        guard headerTokens(request.header(named: "upgrade")).contains("websocket"),
              headerTokens(request.header(named: "connection")).contains("upgrade") else {
            return .rejected(status: 400, reason: "Bad Request", extraHeaders: [])
        }
        let version = request.header(named: "sec-websocket-version")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard version == "13" else {
            return .rejected(status: 426, reason: "Upgrade Required", extraHeaders: [("Sec-WebSocket-Version", "13")])
        }
        guard let rawKey = request.header(named: "sec-websocket-key"), let acceptKey = webSocketAcceptKey(for: rawKey) else {
            return .rejected(status: 400, reason: "Bad Request", extraHeaders: [])
        }
        return .accepted(acceptKey: acceptKey)
    }

    public static func httpUpgradeResponse(acceptKey: String) -> [UInt8] {
        Array("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(acceptKey)\r\n\r\n".utf8)
    }

    public static func httpResponse(
        status: Int, reason: String, contentType: String, body: [UInt8],
        extraHeaders: [(String, String)] = [], headOnly: Bool = false
    ) -> [UInt8] {
        var header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store, no-cache\r\nConnection: close\r\n"
        for (name, value) in extraHeaders { header += "\(name): \(value)\r\n" }
        header += "\r\n"
        var out = Array(header.utf8)
        if !headOnly && !body.isEmpty { out.append(contentsOf: body) }
        return out
    }

    public static func mjpegStreamHeaders() -> [UInt8] {
        Array("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=\(mjpegBoundary)\r\nCache-Control: no-store, no-cache\r\nPragma: no-cache\r\nConnection: close\r\n\r\n".utf8)
    }

    public static func mjpegFramePart(jpegBytes: [UInt8]) -> [UInt8] {
        let header = "--\(mjpegBoundary)\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpegBytes.count)\r\n\r\n"
        var out: [UInt8] = []
        out.reserveCapacity(header.utf8.count + jpegBytes.count + 2)
        out.append(contentsOf: header.utf8)
        out.append(contentsOf: jpegBytes)
        out.append(contentsOf: [0x0D, 0x0A])
        return out
    }

    public static func encodeServerFrame(opcode: OpenCastWebSocketOpcode, payload: [UInt8], fin: Bool = true) -> [UInt8] {
        let isControl = opcode.isControl
        let bounded = (isControl && payload.count > 125) ? Array(payload.prefix(125)) : payload
        let length = bounded.count
        var out: [UInt8] = [((isControl || fin) ? 0x80 : 0x00) | (opcode.rawValue & 0x0F)]
        out.reserveCapacity(10 + length)
        if length <= 125 {
            out.append(UInt8(length))
        } else if length <= 65_535 {
            out.append(contentsOf: [126, UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        } else {
            out.append(127)
            let len64 = UInt64(length)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((len64 >> shift) & 0xFF)) }
        }
        out.append(contentsOf: bounded)
        return out
    }

    public static func encodeServerBinaryFrame(_ data: Data) -> Data {
        Data(encodeServerFrame(opcode: .binary, payload: [UInt8](data)))
    }

    public static func encodeServerPongFrame(_ payload: [UInt8]) -> [UInt8] {
        encodeServerFrame(opcode: .pong, payload: payload)
    }

    public static func encodeServerCloseFrame(code: UInt16, reason: String = "") -> [UInt8] {
        var payload: [UInt8] = [UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        if !reason.isEmpty { payload.append(contentsOf: Array(reason.utf8).prefix(123)) }
        return encodeServerFrame(opcode: .close, payload: payload)
    }

    public static func viewerHTMLBytes(width: Int, height: Int) -> [UInt8] {
        let html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>ERideDash OpenCast</title>
        <style>html,body{margin:0;background:#000;color:#d6e2ef;font-family:-apple-system,sans-serif;height:100%;overflow:hidden;display:flex;align-items:center;justify-content:center}img{max-width:100vw;max-height:100vh;object-fit:contain}#hud{position:fixed;top:8px;left:10px;font-size:12px;opacity:.75;pointer-events:none}</style></head>
        <body><div id="hud">ERideDash OpenCast (\(width)x\(height))</div><img id="v" alt="OpenCast Stream" src="/stream"><script>
        (function(){var img=document.getElementById('v'),hud=document.getElementById('hud'),u=null;if(!window.WebSocket)return;try{var ws=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws');ws.binaryType='arraybuffer';ws.onopen=function(){hud.textContent='ERideDash OpenCast WS';};ws.onmessage=function(e){if(!(e.data instanceof ArrayBuffer))return;var nu=URL.createObjectURL(new Blob([e.data],{type:'image/jpeg'}));img.src=nu;if(u)URL.revokeObjectURL(u);u=nu;};ws.onclose=function(){hud.textContent='ERideDash OpenCast MJPEG';img.src='/stream';};ws.onerror=function(){img.src='/stream';};}catch(e){img.src='/stream';}})();
        </script></body></html>
        """
        return Array(html.utf8)
    }

    private static func headerTokens(_ value: String?) -> Set<String> {
        guard let value else { return [] }
        return Set(value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }
}

/// Incremental pure-`[UInt8]` RFC 6455 frame decoder and fragmented stream assembler.
public final class OpenCastWebSocketStreamDecoder {
    private var buffer: [UInt8] = []
    private var fragmentedOpcode: OpenCastWebSocketOpcode?
    private var fragmentedPayload: [UInt8] = []
    private let requireMask: Bool
    private let maxPayloadBytes: Int

    public init(requireMask: Bool = true, maxPayloadBytes: Int = OpenCastHTTPWebSocket.maxInboundPayloadBytes) {
        self.requireMask = requireMask
        self.maxPayloadBytes = max(125, maxPayloadBytes)
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
        fragmentedOpcode = nil
        fragmentedPayload.removeAll(keepingCapacity: false)
    }

    public func feed(_ data: Data) throws -> [OpenCastWebSocketFrame] { try feed(bytes: [UInt8](data)) }

    public func feed(bytes: [UInt8]) throws -> [OpenCastWebSocketFrame] {
        if !bytes.isEmpty {
            if buffer.count + bytes.count > maxPayloadBytes * 2 {
                reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1009, detail: "Buffer limit exceeded")
            }
            buffer.append(contentsOf: bytes)
        }

        var frames: [OpenCastWebSocketFrame] = []
        while buffer.count >= 2 {
            let b0 = buffer[0], b1 = buffer[1]
            let fin = (b0 & 0x80) != 0
            if (b0 & 0x70) != 0 { reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Non-zero RSV") }
            guard let opcode = OpenCastWebSocketOpcode(rawValue: b0 & 0x0F) else {
                reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Reserved opcode")
            }
            let isMasked = (b1 & 0x80) != 0
            if requireMask && !isMasked {
                reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Client frame unmasked")
            }
            let len7 = Int(b1 & 0x7F)
            if opcode.isControl && (!fin || len7 > 125) {
                reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Invalid control frame")
            }

            let headerLength: Int
            let payloadLength: Int
            if len7 <= 125 {
                headerLength = 2; payloadLength = len7
            } else if len7 == 126 {
                guard buffer.count >= 4 else { break }
                headerLength = 4; payloadLength = (Int(buffer[2]) << 8) | Int(buffer[3])
            } else {
                guard buffer.count >= 10 else { break }
                if (buffer[2] & 0x80) != 0 { reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "64-bit MSB set") }
                var len64: UInt64 = 0
                for idx in 2..<10 { len64 = (len64 << 8) | UInt64(buffer[idx]) }
                guard len64 <= UInt64(maxPayloadBytes) else { reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1009, detail: "Payload exceeds limit") }
                headerLength = 10; payloadLength = Int(len64)
            }

            guard payloadLength <= maxPayloadBytes else { reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1009, detail: "Payload exceeds limit") }
            let maskSize = isMasked ? 4 : 0
            let totalSize = headerLength + maskSize + payloadLength
            guard buffer.count >= totalSize else { break }

            var payload = Array(buffer[(headerLength + maskSize)..<totalSize])
            if isMasked {
                let mask = [buffer[headerLength], buffer[headerLength + 1], buffer[headerLength + 2], buffer[headerLength + 3]]
                for idx in payload.indices { payload[idx] ^= mask[idx & 3] }
            }
            buffer.removeFirst(totalSize)

            if opcode.isControl {
                frames.append(OpenCastWebSocketFrame(fin: true, rsv: 0, opcode: opcode, isMasked: isMasked, payload: payload))
                continue
            }
            if opcode == .continuation {
                guard let activeOpcode = fragmentedOpcode else {
                    reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Unexpected continuation")
                }
                guard fragmentedPayload.count + payload.count <= maxPayloadBytes else {
                    reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1009, detail: "Fragmented payload exceeds limit")
                }
                fragmentedPayload.append(contentsOf: payload)
                if fin {
                    let assembled = fragmentedPayload
                    fragmentedOpcode = nil; fragmentedPayload.removeAll(keepingCapacity: false)
                    frames.append(OpenCastWebSocketFrame(fin: true, rsv: 0, opcode: activeOpcode, isMasked: isMasked, payload: assembled))
                }
            } else {
                guard fragmentedOpcode == nil else {
                    reset(); throw OpenCastWebSocketDecodeError.protocolError(closeCode: 1002, detail: "Interleaved data frame")
                }
                if fin {
                    frames.append(OpenCastWebSocketFrame(fin: true, rsv: 0, opcode: opcode, isMasked: isMasked, payload: payload))
                } else {
                    fragmentedOpcode = opcode; fragmentedPayload = payload
                }
            }
        }
        return frames
    }
}

/// Fail-closed policy validating outbound server WebSocket frames.
public struct OpenCastCommandPolicy: CommandGuardPolicy {
    public let policyID: String = "guard.open_cast"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        let bytes = [UInt8](frame)
        guard bytes.count >= 2 else { return .rejected(reason: "Frame too short") }
        let b0 = bytes[0], b1 = bytes[1]
        let fin = (b0 & 0x80) != 0
        guard (b0 & 0x70) == 0 else { return .rejected(reason: "Non-zero RSV bits are forbidden") }
        guard let opcode = OpenCastWebSocketOpcode(rawValue: b0 & 0x0F) else { return .rejected(reason: "Reserved WebSocket opcode") }
        guard (b1 & 0x80) == 0 else { return .rejected(reason: "Outbound server frames must be unmasked") }

        let len7 = Int(b1 & 0x7F)
        if opcode.isControl && (!fin || len7 > 125) { return .rejected(reason: "Invalid control frame") }

        let headerLength: Int
        let payloadLength: Int
        if len7 <= 125 {
            headerLength = 2; payloadLength = len7
        } else if len7 == 126 {
            guard bytes.count >= 4 else { return .rejected(reason: "Truncated 16-bit length") }
            headerLength = 4; payloadLength = (Int(bytes[2]) << 8) | Int(bytes[3])
        } else {
            guard bytes.count >= 10 else { return .rejected(reason: "Truncated 64-bit length") }
            guard (bytes[2] & 0x80) == 0 else { return .rejected(reason: "Invalid 64-bit length MSB") }
            var len64: UInt64 = 0
            for idx in 2..<10 { len64 = (len64 << 8) | UInt64(bytes[idx]) }
            guard len64 <= UInt64(OpenCastHTTPWebSocket.maxOutboundPayloadBytes) else { return .rejected(reason: "Outbound payload exceeds cap") }
            headerLength = 10; payloadLength = Int(len64)
        }

        guard payloadLength <= OpenCastHTTPWebSocket.maxOutboundPayloadBytes, bytes.count == headerLength + payloadLength else {
            return .rejected(reason: "Frame length mismatch")
        }
        switch permission {
        case .readOnlyTelemetry:
            return (opcode == .close || opcode == .pong) ? .allowed : .rejected(reason: "Read-only permission allows only Pong/Close control frames")
        case .whitelistedDisplayControl, .explicitUserPairing:
            return .allowed
        }
    }
}
