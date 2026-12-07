import ERideDomain
import Foundation

/// Active scan request submitted by a single hardware slot.
public struct BLEScanRequest: Equatable, Sendable {
    public let slot: BLESlotID
    public let profile: BLELinkProfile
    public let allowDuplicates: Bool

    public init(slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool) {
        self.slot = slot
        self.profile = profile
        self.allowDuplicates = allowDuplicates
    }
}

/// Merged CentralManager scan plan derived from all active slot scan requests.
public enum BLEScanPlan: Equatable, Sendable {
    case stopped
    case active(serviceUUIDs: [String]?, allowDuplicates: Bool)
}

/// Pure-Swift scheduler that merges multi-slot scan requests without clobbering sibling slots.
public struct BLEScanScheduler: Sendable {
    private var requests: [BLESlotID: BLEScanRequest] = [:]

    public init() {}

    /// Registers or updates the scan request for `slot` and returns the recomputed unified plan.
    @discardableResult
    public mutating func registerScan(
        for slot: BLESlotID,
        profile: BLELinkProfile,
        allowDuplicates: Bool
    ) -> BLEScanPlan {
        requests[slot] = BLEScanRequest(
            slot: slot,
            profile: profile,
            allowDuplicates: allowDuplicates
        )
        return currentPlan()
    }

    /// Removes the scan request for `slot` and returns the recomputed unified plan for remaining slots.
    @discardableResult
    public mutating func unregisterScan(for slot: BLESlotID) -> BLEScanPlan {
        requests.removeValue(forKey: slot)
        return currentPlan()
    }

    /// Removes all active scan requests.
    @discardableResult
    public mutating func removeAll() -> BLEScanPlan {
        requests.removeAll()
        return .stopped
    }

    /// Returns the active scan request for `slot`, if any.
    public func activeRequest(for slot: BLESlotID) -> BLEScanRequest? {
        requests[slot]
    }

    /// Returns all currently scanning slots sorted deterministically by raw value.
    public var activeSlots: [BLESlotID] {
        requests.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// Computes the merged CentralManager scan plan across all active slots.
    public func currentPlan() -> BLEScanPlan {
        guard !requests.isEmpty else {
            return .stopped
        }

        let anyAllowDuplicates = requests.values.contains { $0.allowDuplicates }
        let requiresUnfiltered = requests.values.contains {
            $0.profile.requiresUnfilteredForegroundScan || $0.profile.serviceUUIDs.isEmpty
        }

        if requiresUnfiltered {
            return .active(serviceUUIDs: nil, allowDuplicates: anyAllowDuplicates)
        }

        var mergedUUIDs = Set<String>()
        for request in requests.values {
            for rawUUID in request.profile.serviceUUIDs {
                if let parsed = BLERadioUUID.parseCBUUID(rawUUID) {
                    mergedUUIDs.insert(parsed.uuidString.uppercased())
                }
            }
        }

        if mergedUUIDs.isEmpty {
            return .active(serviceUUIDs: nil, allowDuplicates: anyAllowDuplicates)
        }

        return .active(
            serviceUUIDs: mergedUUIDs.sorted(),
            allowDuplicates: anyAllowDuplicates
        )
    }

    /// Filters discovered peripherals for `slot`, enforcing slot eligibility, exclusions, and lease ownership.
    public func filteredPeripherals(
        from all: [BLEDiscoveredPeripheral],
        for slot: BLESlotID,
        profile: BLELinkProfile,
        leaseTable: DeviceLeaseTable
    ) -> [BLEDiscoveredPeripheral] {
        all.filter { peripheral in
            if let holder = leaseTable.leaseHolder(for: peripheral.id), holder != slot {
                return false
            }
            return DeviceLeaseTable.isPeripheral(peripheral, eligibleFor: slot, profile: profile).eligible
        }
    }
}

/// Deduplicates CoreBluetooth scan transitions so unchanged plans never restart hardware scanning.
public struct BLEScanPlanTracker: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case noChange
        case stopScan
        case startScan(serviceUUIDs: [String]?, allowDuplicates: Bool)
    }

    public private(set) var appliedPlan: BLEScanPlan?

    public init() {}

    public mutating func transition(to desired: BLEScanPlan) -> Action {
        if desired == appliedPlan {
            return .noChange
        }
        let previous = appliedPlan
        appliedPlan = desired
        switch desired {
        case .stopped:
            return previous == nil ? .noChange : .stopScan
        case .active(let serviceUUIDs, let allowDuplicates):
            return .startScan(serviceUUIDs: serviceUUIDs, allowDuplicates: allowDuplicates)
        }
    }

    public mutating func reset() {
        appliedPlan = nil
    }
}

/// Zero-latency discovery coalescer: emits immediately for new peripherals or metadata changes
/// (e.g. scan-response name/services/manufacturer payload), while coalescing duplicate RSSI churn.
public struct BLEDiscoveryCoalescer: Sendable {
    public enum Decision: Equatable, Sendable {
        case emitNow
        case scheduleFlush(after: TimeInterval)
        case alreadyScheduled
    }

    public let minDuplicateInterval: TimeInterval
    public private(set) var lastEmitUptime: TimeInterval?
    public private(set) var hasPendingFlush: Bool = false

    public init(minDuplicateInterval: TimeInterval = 0.20) {
        self.minDuplicateInterval = max(0, minDuplicateInterval)
    }

    public static func isMaterialChange(
        previous: BLEDiscoveredPeripheral?,
        current: BLEDiscoveredPeripheral
    ) -> Bool {
        guard let previous else { return true }
        if previous.name != current.name { return true }
        if previous.localName != current.localName { return true }
        if previous.advertisedServiceUUIDs != current.advertisedServiceUUIDs { return true }
        if previous.manufacturerData != current.manufacturerData { return true }
        if previous.isSystemConnected != current.isSystemConnected { return true }
        return false
    }

    public mutating func recordDiscovery(
        previous: BLEDiscoveredPeripheral?,
        current: BLEDiscoveredPeripheral,
        nowUptime: TimeInterval
    ) -> Decision {
        if Self.isMaterialChange(previous: previous, current: current) {
            lastEmitUptime = nowUptime
            hasPendingFlush = false
            return .emitNow
        }

        if let lastEmitUptime, minDuplicateInterval > 0 {
            let elapsed = nowUptime - lastEmitUptime
            if elapsed >= 0, elapsed < minDuplicateInterval {
                if hasPendingFlush {
                    return .alreadyScheduled
                }
                hasPendingFlush = true
                return .scheduleFlush(after: max(0.01, minDuplicateInterval - elapsed))
            }
        }

        lastEmitUptime = nowUptime
        hasPendingFlush = false
        return .emitNow
    }

    public mutating func consumeScheduledFlush(nowUptime: TimeInterval) -> Bool {
        guard hasPendingFlush else { return false }
        hasPendingFlush = false
        lastEmitUptime = nowUptime
        return true
    }

    public mutating func reset() {
        hasPendingFlush = false
    }
}
