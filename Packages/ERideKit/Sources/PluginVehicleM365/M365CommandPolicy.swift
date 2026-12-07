import ERideDomain
import Foundation

/// Fail-closed read-only outbound command policy for unencrypted Xiaomi M365 telemetry.
///
/// Permits ONLY `.readOnlyTelemetry` register reads (`cmd == 0x01`, 1-byte read length `1...64`)
/// targeting ESC (`0x20`) or BMS (`0x22`) whitelisted telemetry registers. Rejects all write/control
/// opcodes (`0x02`, `0x03`, `0x64`, `0x65`), Mi-Auth/pairing opcodes (`0x5B`, `0x5C`, `0x5D`),
/// malformed frames, bad checksums, and non-`.readOnlyTelemetry` permissions.
public struct M365CommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public static let escReadRegisters: Set<UInt8> = [0xB0, 0x25, 0x26, 0x3A, 0x7B]
    public static let bmsReadRegisters: Set<UInt8> = [0x31, 0x32, 0x33, 0x34, 0x35]

    public static let readOnly = M365CommandGuardPolicy()

    public let policyID: String

    public init(policyID: String = "guard.vehicle.m365") {
        self.policyID = policyID
    }

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "M365 policy \(policyID) permits .readOnlyTelemetry only")
        }

        let decoded: M365Frame
        do {
            decoded = try M365Frame.decode(frame)
        } catch {
            return .rejected(reason: "Malformed M365 frame: \(error.localizedDescription)")
        }

        guard decoded.cmd == 0x01 else {
            return .rejected(reason: "Blocked non-read M365 opcode \(M365Hex.byte(decoded.cmd))")
        }

        let payloadBytes = [UInt8](decoded.payload)
        guard payloadBytes.count == 1 else {
            return .rejected(reason: "Blocked M365 read with unexpected payload length \(payloadBytes.count)")
        }
        let readLen = payloadBytes[0]
        guard readLen >= 1 && readLen <= 64 else {
            return .rejected(reason: "Blocked M365 read with out-of-range length \(readLen)")
        }

        switch decoded.dst {
        case M365Frame.escRequestAddress:
            guard Self.escReadRegisters.contains(decoded.arg) else {
                return .rejected(reason: "Blocked non-whitelisted ESC register \(M365Hex.byte(decoded.arg))")
            }
            return .allowed

        case M365Frame.bmsRequestAddress:
            guard Self.bmsReadRegisters.contains(decoded.arg) else {
                return .rejected(reason: "Blocked non-whitelisted BMS register \(M365Hex.byte(decoded.arg))")
            }
            return .allowed

        default:
            return .rejected(reason: "Blocked M365 destination \(M365Hex.byte(decoded.dst))")
        }
    }
}
