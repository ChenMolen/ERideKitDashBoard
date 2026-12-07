#if DEBUG
import ERideDomain
import Foundation

/// Debug-only raw hex probe & RX capture helper (compiled out completely in Release builds).
public final class NinebotDebugProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _rawCaptureEnabled: Bool = false
    private var rawBuffer: [UInt8] = []

    public init() {}

    public var rawCaptureEnabled: Bool {
        get { lock.withLock { _rawCaptureEnabled } }
        set { lock.withLock { _rawCaptureEnabled = newValue } }
    }

    public var rawRXHex: String {
        lock.withLock {
            NinebotHex.encode(Data(rawBuffer))
        }
    }

    public func appendRawRX(_ data: Data) {
        let incoming = Array(data)
        guard !incoming.isEmpty else { return }
        lock.withLock {
            guard _rawCaptureEnabled else { return }
            rawBuffer.append(contentsOf: incoming)
            if rawBuffer.count > 4096 {
                rawBuffer.removeFirst(rawBuffer.count - 4096)
            }
        }
    }

    public func clearRawBuffer() {
        lock.withLock {
            rawBuffer.removeAll()
        }
    }

    public func sendRawHex(
        _ hexString: String,
        targetCharacteristicUUID: String,
        session: any BLELinkSessionProtocol,
        logger: (any RideLoggerProtocol)? = nil
    ) throws {
        guard let data = NinebotHex.decode(hexString), !data.isEmpty else {
            throw NinebotEnc2Error.message("十六进制格式不合法")
        }
        try session.write(data, auditFrame: nil, to: targetCharacteristicUUID)
        logger?.log("DEBUG RAW TX (\(data.count)B)", category: "NB-DEBUG")
    }
}
#endif
