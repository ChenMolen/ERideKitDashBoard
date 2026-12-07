#if DEBUG
import ERideDomain
import Foundation

/// Debug-only raw hex probe helper for M365 UART-over-BLE (compiled out completely in Release builds).
public final class M365DebugProbe: @unchecked Sendable {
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
            M365Hex.encode(Data(rawBuffer))
        }
    }

    public func appendRawRX(_ data: Data) {
        let incoming = [UInt8](data)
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
        targetCharacteristicUUID: String = M365VehicleHeadPlugin.nordicWriteUUID,
        session: any BLELinkSessionProtocol,
        logger: (any RideLoggerProtocol)? = nil
    ) throws {
        guard let data = M365Hex.decode(hexString), !data.isEmpty else {
            throw M365Error.message("十六进制格式不合法")
        }
        try session.write(data, auditFrame: data, to: targetCharacteristicUUID)
        logger?.log("DEBUG M365 RAW TX (\(data.count)B)", category: "M365-DEBUG")
    }
}
#endif
