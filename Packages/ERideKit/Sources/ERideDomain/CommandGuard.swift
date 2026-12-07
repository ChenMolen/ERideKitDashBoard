import Foundation

/// Permission level granted to an outbound BLE link session.
public enum BLELinkPermission: Int, Comparable, Codable, Hashable, Sendable {
    case readOnlyTelemetry = 0
    case whitelistedDisplayControl = 1
    case explicitUserPairing = 2

    public static func < (lhs: BLELinkPermission, rhs: BLELinkPermission) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Result of validating an outbound frame against a `CommandGuardPolicy`.
public enum CommandValidationResult: Equatable, Sendable {
    case allowed
    case rejected(reason: String)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

/// Outbound command security policy evaluated before any GATT write leaves the radio plane.
public protocol CommandGuardPolicy: Sendable {
    var policyID: String { get }
    func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult
}

/// Fail-closed default guard policy that rejects every outbound write.
public struct DenyAllCommandGuardPolicy: CommandGuardPolicy {
    public let policyID: String
    public let reason: String

    public init(
        policyID: String = "guard.deny_all",
        reason: String = "Outbound writes are disabled for this slot"
    ) {
        self.policyID = policyID
        self.reason = reason
    }

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        .rejected(reason: reason)
    }
}
