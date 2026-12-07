import ERideDomain
import Foundation

/// Pre-encryption outbound security policy validating plaintext `5A A5 ...` Ninebot frames.
public struct NinebotCommandPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String
    public let tftBoard: UInt8
    public let allowsPairingCommands: Bool
    public let allowsHandshakeDuringExplicitPairing: Bool

    public init(
        policyID: String = "guard.vehicle.ninebot",
        tftBoard: UInt8 = 0x23,
        allowsPairingCommands: Bool = true,
        allowsHandshakeDuringExplicitPairing: Bool = false
    ) {
        self.policyID = policyID
        self.tftBoard = tftBoard
        self.allowsPairingCommands = allowsPairingCommands
        self.allowsHandshakeDuringExplicitPairing = allowsHandshakeDuringExplicitPairing
    }

    /// Operational telemetry policy: rejects `0x5C` under ALL permission levels.
    public static let telemetryOnly = NinebotCommandPolicy(
        policyID: "guard.vehicle.ninebot.telemetry",
        allowsPairingCommands: false,
        allowsHandshakeDuringExplicitPairing: false
    )

    /// Dedicated pairing session policy: under `.explicitUserPairing`, allows `0x5B`, `0x5C`, and `0x5D`
    /// while blocking telemetry reads (`0x01`) and display/other writes.
    public static let pairingSession = NinebotCommandPolicy(
        policyID: "guard.vehicle.ninebot.pairing",
        allowsPairingCommands: true,
        allowsHandshakeDuringExplicitPairing: true
    )

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        let decoded: NinebotEnc2Frame
        do {
            decoded = try NinebotEnc2Frame.decode(frame)
        } catch {
            return .rejected(reason: "Malformed plaintext Ninebot frame: \(error.localizedDescription)")
        }

        guard decoded.src == NinebotEnc2Frame.appAddress else {
            return .rejected(reason: "Unexpected source address \(NinebotHex.byte(decoded.src))")
        }

        switch permission {
        case .readOnlyTelemetry:
            return validateReadOnly(decoded)

        case .whitelistedDisplayControl:
            if validateReadOnly(decoded).isAllowed {
                return .allowed
            }
            return validateWhitelistedDisplayControl(decoded)

        case .explicitUserPairing:
            guard allowsPairingCommands else {
                return .rejected(reason: "Pairing commands are disabled by policy \(policyID)")
            }
            if isPairingWriteFrame(decoded) {
                return .allowed
            }
            if allowsHandshakeDuringExplicitPairing && isAuthHandshakeFrame(decoded) {
                return .allowed
            }
            return .rejected(reason: "Blocked non-pairing frame \(decoded.label) under explicitUserPairing")
        }
    }

    private func validateReadOnly(_ frame: NinebotEnc2Frame) -> CommandValidationResult {
        if isAuthHandshakeFrame(frame) {
            return .allowed
        }
        if frame.cmd == 0x01 && frame.payload.count == 1 {
            return .allowed
        }
        return .rejected(reason: "Blocked write/control frame \(frame.label) under readOnlyTelemetry")
    }

    private func validateWhitelistedDisplayControl(_ frame: NinebotEnc2Frame) -> CommandValidationResult {
        guard frame.dst == tftBoard else {
            return .rejected(reason: "Blocked display write to non-TFT board \(NinebotHex.byte(frame.dst))")
        }
        if frame.cmd == 0x71 {
            let payloadBytes = Array(frame.payload)
            switch frame.idx {
            case 0x00 where payloadBytes.count == 1 && payloadBytes[0] <= 0x02:
                return .allowed
            case 0x30 where payloadBytes == [0x01]:
                return .allowed
            case 0xFF where payloadBytes.isEmpty:
                return .allowed
            default:
                return .rejected(reason: "Blocked non-whitelisted 0x71 payload idx=\(NinebotHex.byte(frame.idx))")
            }
        }
        if frame.cmd == NinebotNativeOverlayCommand.commandCode
            && frame.idx == NinebotNativeOverlayCommand.indexByte
            && frame.payload.count == 1 {
            return .allowed
        }
        return .rejected(reason: "Blocked non-whitelisted frame \(frame.label) under whitelistedDisplayControl")
    }

    private func isAuthHandshakeFrame(_ frame: NinebotEnc2Frame) -> Bool {
        if frame.cmd == 0x5B && frame.idx == 0x00 && frame.payload.isEmpty {
            return true
        }
        if frame.cmd == 0x5D && frame.idx == 0x00 && !frame.payload.isEmpty {
            return true
        }
        return false
    }

    private func isPairingWriteFrame(_ frame: NinebotEnc2Frame) -> Bool {
        frame.cmd == 0x5C && frame.idx == 0x00 && frame.payload.count == 16
    }
}
