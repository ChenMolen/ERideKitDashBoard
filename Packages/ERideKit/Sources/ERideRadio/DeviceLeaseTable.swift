import ERideDomain
import Foundation

/// Thread-safe exclusive peripheral-to-slot lease registry and slot eligibility policy.
public final class DeviceLeaseTable: @unchecked Sendable {
    private let lock = NSLock()
    private var leases: [UUID: BLESlotID] = [:]

    public init() {}

    /// Acquires an exclusive lease on `peripheralID` for `slot`.
    /// Idempotent when `slot` already holds the lease; returns `false` if held by another slot.
    @discardableResult
    public func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let holder = leases[peripheralID] {
            return holder == slot
        }
        leases[peripheralID] = slot
        return true
    }

    /// Releases the lease on `peripheralID` only if currently held by `slot`.
    public func releaseLease(peripheralID: UUID, for slot: BLESlotID) {
        lock.lock()
        defer { lock.unlock() }
        if leases[peripheralID] == slot {
            leases.removeValue(forKey: peripheralID)
        }
    }

    /// Releases all leases currently held by `slot`.
    public func releaseAllLeases(for slot: BLESlotID) {
        lock.lock()
        defer { lock.unlock() }
        leases = leases.filter { $0.value != slot }
    }

    /// Returns the slot currently holding a lease on `peripheralID`, if any.
    public func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        lock.lock()
        defer { lock.unlock() }
        return leases[peripheralID]
    }

    /// Returns all peripheral UUIDs currently leased by `slot`.
    public func leasedPeripheralIDs(for slot: BLESlotID) -> [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return leases.compactMap { $0.value == slot ? $0.key : nil }
    }

    /// Evaluates whether a discovered peripheral is eligible for `slot` under `profile` and UART isolation rules.
    public static func isPeripheral(
        _ peripheral: BLEDiscoveredPeripheral,
        eligibleFor slot: BLESlotID,
        profile: BLELinkProfile
    ) -> (eligible: Bool, exclusionReason: String?) {
        if let serviceRejection = validateDiscoveredServices(
            peripheral.advertisedServiceUUIDs,
            for: slot,
            profile: profile
        ) {
            return (false, serviceRejection)
        }

        let candidateNames = [peripheral.name, peripheral.localName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for rawKeyword in profile.excludedNameKeywords {
            let keyword = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else { continue }
            for candidate in candidateNames {
                if candidate.range(of: keyword, options: .caseInsensitive) != nil {
                    return (false, "Peripheral name '\(candidate)' matches excluded keyword '\(keyword)'")
                }
            }
        }

        return (true, nil)
    }

    /// Validates advertised or post-connect discovered service UUIDs against UART isolation and `profile.excludedServiceUUIDs`.
    public static func validateDiscoveredServices(
        _ serviceUUIDs: [String],
        for slot: BLESlotID,
        profile: BLELinkProfile
    ) -> String? {
        let blockRestrictedUART = (slot == .controller || slot == .batteryBMS)

        for serviceUUID in serviceUUIDs {
            if blockRestrictedUART && BLERadioUUID.isRestrictedUARTService(serviceUUID) {
                return "Restricted UART service \(BLERadioUUID.normalize(serviceUUID)) is blocked for slot \(slot.rawValue)"
            }
            for excluded in profile.excludedServiceUUIDs {
                if BLERadioUUID.matches(serviceUUID, excluded) {
                    return "Excluded service \(BLERadioUUID.normalize(serviceUUID)) is blocked for slot \(slot.rawValue)"
                }
            }
        }

        return nil
    }
}
