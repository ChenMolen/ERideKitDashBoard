import Foundation
import ERideDomain

/// Weak-listener multicast dispatcher for `BLERadioBrokerProtocol.onDiscoveredPeripheralsChanged`.
/// Eliminates unbounded closure chaining when clients are repeatedly created and torn down.
internal final class BrokerDiscoveryMultiplexer: @unchecked Sendable {
    static let shared = BrokerDiscoveryMultiplexer()

    private struct WeakListener {
        let ownerID: ObjectIdentifier
        weak var owner: AnyObject?
        let handler: @Sendable ([BLEDiscoveredPeripheral]) -> Void
    }

    private final class BrokerEntry {
        weak var broker: (any BLERadioBrokerProtocol)?
        var upstreamHandler: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
        var listeners: [WeakListener] = []
        var hooked = false
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: BrokerEntry] = [:]

    private init() {}

    func register(
        broker: any BLERadioBrokerProtocol,
        owner: AnyObject,
        handler: @escaping @Sendable ([BLEDiscoveredPeripheral]) -> Void
    ) {
        let brokerID = ObjectIdentifier(broker)
        let ownerID = ObjectIdentifier(owner)

        lock.withLock {
            pruneDeadEntriesLocked()

            let entry = entries[brokerID] ?? {
                let created = BrokerEntry()
                created.broker = broker
                entries[brokerID] = created
                return created
            }()
            entry.broker = broker
            entry.listeners.removeAll { $0.owner == nil || $0.ownerID == ownerID }
            entry.listeners.append(WeakListener(ownerID: ownerID, owner: owner, handler: handler))

            if !entry.hooked {
                entry.hooked = true
                entry.upstreamHandler = broker.onDiscoveredPeripheralsChanged
                broker.onDiscoveredPeripheralsChanged = { [weak self] peripherals in
                    self?.dispatch(brokerID: brokerID, peripherals: peripherals)
                }
            }
        }
    }

    func unregister(broker: any BLERadioBrokerProtocol, ownerID: ObjectIdentifier) {
        let brokerID = ObjectIdentifier(broker)
        lock.withLock {
            guard let entry = entries[brokerID] else { return }
            entry.listeners.removeAll { $0.owner == nil || $0.ownerID == ownerID }
            if entry.listeners.isEmpty {
                if let liveBroker = entry.broker, entry.hooked {
                    liveBroker.onDiscoveredPeripheralsChanged = entry.upstreamHandler
                }
                entries.removeValue(forKey: brokerID)
            }
        }
    }

    private func dispatch(brokerID: ObjectIdentifier, peripherals: [BLEDiscoveredPeripheral]) {
        let (upstream, handlers): ((@Sendable ([BLEDiscoveredPeripheral]) -> Void)?, [@Sendable ([BLEDiscoveredPeripheral]) -> Void]) = lock.withLock {
            guard let entry = entries[brokerID] else { return (nil, []) }
            entry.listeners.removeAll { $0.owner == nil }
            let liveHandlers = entry.listeners.map(\.handler)
            let upstream = entry.upstreamHandler
            if liveHandlers.isEmpty {
                if let liveBroker = entry.broker, entry.hooked {
                    liveBroker.onDiscoveredPeripheralsChanged = upstream
                }
                entries.removeValue(forKey: brokerID)
            }
            return (upstream, liveHandlers)
        }
        upstream?(peripherals)
        for handler in handlers {
            handler(peripherals)
        }
    }

    private func pruneDeadEntriesLocked() {
        var deadKeys: [ObjectIdentifier] = []
        for (key, entry) in entries {
            entry.listeners.removeAll { $0.owner == nil }
            if entry.broker == nil || entry.listeners.isEmpty {
                if let liveBroker = entry.broker, entry.hooked {
                    liveBroker.onDiscoveredPeripheralsChanged = entry.upstreamHandler
                }
                deadKeys.append(key)
            }
        }
        for key in deadKeys {
            entries.removeValue(forKey: key)
        }
    }
}
