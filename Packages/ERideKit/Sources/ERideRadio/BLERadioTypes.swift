import CoreBluetooth
import ERideDomain
import Foundation

/// Errors thrown by `ERideRadio` link and broker operations.
public enum BLERadioError: Error, LocalizedError, Equatable, Sendable, BLELinkErrorClassifiable {
    case bluetoothUnavailable(String)
    case peripheralNotFound(UUID)
    case leaseDenied(peripheralID: UUID, heldBy: BLESlotID?)
    case excludedPeripheral(reason: String)
    case commandRejected(reason: String)
    case characteristicNotFound(String)
    case serviceNotFound(String)
    case notConnected
    case connectionFailed(String)
    case connectionTimeout
    case cancelled

    public var bleLinkErrorKind: BLELinkErrorKind {
        switch self {
        case .bluetoothUnavailable: return .bluetoothUnavailable
        case .peripheralNotFound: return .peripheralNotFound
        case .excludedPeripheral: return .excludedPeripheral
        case .leaseDenied: return .leaseDenied
        case .connectionTimeout: return .connectionTimeout
        case .cancelled: return .cancelled
        case .commandRejected, .characteristicNotFound, .serviceNotFound, .notConnected, .connectionFailed:
            return .other
        }
    }

    public var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let detail):
            return detail.isEmpty ? "Bluetooth is unavailable" : "Bluetooth is unavailable: \(detail)"
        case .peripheralNotFound(let id):
            return "Peripheral \(id.uuidString) was not found"
        case .leaseDenied(let id, let holder):
            if let holder {
                return "Peripheral \(id.uuidString) is already leased to slot \(holder.rawValue)"
            }
            return "Lease denied for peripheral \(id.uuidString)"
        case .excludedPeripheral(let reason):
            return "Peripheral is excluded for this slot: \(reason)"
        case .commandRejected(let reason):
            return "Outbound command rejected by guard policy: \(reason)"
        case .characteristicNotFound(let uuid):
            return "Characteristic \(uuid) was not discovered"
        case .serviceNotFound(let uuid):
            return "Service \(uuid) was not discovered"
        case .notConnected:
            return "BLE link session is not connected"
        case .connectionFailed(let reason):
            return reason.isEmpty ? "BLE connection failed" : "BLE connection failed: \(reason)"
        case .connectionTimeout:
            return "BLE connection timed out"
        case .cancelled:
            return "BLE operation was cancelled"
        }
    }
}

/// Vendor-neutral UUID validation, normalization, and UART isolation helpers.
public enum BLERadioUUID {
    /// Standard 128-bit UART service prefix reserved exclusively for `.vehicleHead` links.
    public static let restrictedUARTPrefix = "6E400001"

    /// Known restricted 128-bit UART service UUIDs blocked on `.controller` and `.batteryBMS`.
    public static let restrictedUARTServiceUUIDs: Set<String> = [
        "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
        "6E400001-0000-0000-006E-696E65626F74"
    ]

    /// Validates a UUID string before constructing `CBUUID` so malformed inputs never trap.
    public static func parseCBUUID(_ raw: String) -> CBUUID? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("-") {
            guard UUID(uuidString: trimmed) != nil else { return nil }
            return CBUUID(string: trimmed)
        }

        let isHex = trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 70)
        }
        guard isHex else { return nil }
        guard trimmed.count == 4 || trimmed.count == 8 else { return nil }
        return CBUUID(string: trimmed)
    }

    /// Normalizes a UUID string using CoreBluetooth canonical casing/short-form rules when valid.
    public static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let parsed = parseCBUUID(trimmed) {
            return parsed.uuidString.uppercased()
        }
        return trimmed
    }

    /// Returns `true` when two UUID strings refer to the same GATT UUID (16-bit vs 128-bit aware).
    public static func matches(_ lhs: String, _ rhs: String) -> Bool {
        if let leftCB = parseCBUUID(lhs), let rightCB = parseCBUUID(rhs) {
            return leftCB == rightCB
        }
        return normalize(lhs) == normalize(rhs)
    }

    /// Returns `true` if the UUID identifies a restricted UART service reserved for `.vehicleHead`.
    public static func isRestrictedUARTService(_ uuidString: String) -> Bool {
        let normalized = normalize(uuidString)
        if normalized == restrictedUARTPrefix || normalized.hasPrefix("\(restrictedUARTPrefix)-") {
            return true
        }
        if restrictedUARTServiceUUIDs.contains(normalized) {
            return true
        }
        for restricted in restrictedUARTServiceUUIDs where matches(normalized, restricted) {
            return true
        }
        return false
    }
}
