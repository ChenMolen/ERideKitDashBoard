import Combine
import ERideDomain
@testable import ERideRadio
import XCTest

private final class ProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    var result: NetworkInterfaceProbeResult

    init(_ initial: NetworkInterfaceProbeResult) {
        self.result = initial
    }

    func get() -> NetworkInterfaceProbeResult {
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    func set(_ newValue: NetworkInterfaceProbeResult) {
        lock.lock()
        result = newValue
        lock.unlock()
    }
}

private final class ProbeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LocalNetworkContext] = []

    var events: [LocalNetworkContext] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func append(_ context: LocalNetworkContext) {
        lock.lock()
        items.append(context)
        lock.unlock()
    }
}

final class LocalNetworkMonitorTests: XCTestCase {
    func testEn0PriorityAndLinkLocalFiltering() {
        let monitor = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(
                wifiIP: "172.20.10.2",
                fallbackIP: "10.0.0.5",
                allIPv4Addresses: [
                    "169.254.12.34",
                    "0.0.0.0",
                    "127.0.0.1",
                    "10.0.0.5",
                    "172.20.10.2"
                ]
            )
        })

        let context = monitor.refreshNowSync()
        XCTAssertEqual(context.wifiIP, "172.20.10.2")
        XCTAssertEqual(context.fallbackIP, "10.0.0.5")
        XCTAssertEqual(context.preferredLocalIP, "172.20.10.2")
        XCTAssertEqual(context.allIPv4Addresses, ["172.20.10.2", "10.0.0.5"])
        XCTAssertFalse(context.hasCellular)
    }

    func testLoopbackSubnet127Slash8IsFilteredOut() {
        let monitor = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(
                wifiIP: "127.0.0.2",
                fallbackIP: "127.255.255.254",
                allIPv4Addresses: ["127.0.0.1", "127.0.0.2", "127.10.20.30", "10.0.1.5"]
            )
        })

        let context = monitor.refreshNowSync()
        XCTAssertNil(context.wifiIP)
        XCTAssertEqual(context.fallbackIP, "10.0.1.5")
        XCTAssertEqual(context.preferredLocalIP, "10.0.1.5")
        XCTAssertEqual(context.allIPv4Addresses, ["10.0.1.5"])
    }

    func testConcurrentRefreshNowSyncDeliversSnapshotsInOrder() async {
        let probeBox = ProbeBox(
            NetworkInterfaceProbeResult(
                wifiIP: "10.0.0.1",
                fallbackIP: nil,
                allIPv4Addresses: ["10.0.0.1"]
            )
        )
        let monitor = LocalNetworkMonitor(probe: { probeBox.get() })
        let collector = ProbeCollector()
        monitor.onChange = { ctx in
            collector.append(ctx)
        }

        await withTaskGroup(of: Void.self) { group in
            for step in 2...60 {
                group.addTask {
                    probeBox.set(
                        NetworkInterfaceProbeResult(
                            wifiIP: "10.0.0.\(step)",
                            fallbackIP: nil,
                            allIPv4Addresses: ["10.0.0.\(step)"]
                        )
                    )
                    _ = monitor.refreshNowSync()
                }
            }
        }

        let finalContext = monitor.refreshNowSync()
        if let lastDelivered = collector.events.last {
            XCTAssertEqual(lastDelivered, monitor.currentContext)
        }
        XCTAssertEqual(finalContext, monitor.currentContext)
    }

    func testFallbackIPWhenWifiUnavailable() {
        let monitor = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(
                wifiIP: nil,
                fallbackIP: "10.8.0.2",
                allIPv4Addresses: ["169.254.1.2", "10.8.0.2"]
            )
        })

        let context = monitor.currentContext
        XCTAssertNil(context.wifiIP)
        XCTAssertEqual(context.fallbackIP, "10.8.0.2")
        XCTAssertEqual(context.preferredLocalIP, "10.8.0.2")
        XCTAssertEqual(context.allIPv4Addresses, ["10.8.0.2"])
    }

    func testRefreshNowSyncPublishesChangesAndDeduplicates() async {
        let probeBox = ProbeBox(
            NetworkInterfaceProbeResult(
                wifiIP: "172.20.10.2",
                fallbackIP: nil,
                allIPv4Addresses: ["172.20.10.2"]
            )
        )

        let monitor = LocalNetworkMonitor(probe: {
            probeBox.get()
        })

        let collector = ProbeCollector()
        monitor.onChange = { ctx in
            collector.append(ctx)
        }

        var combineEvents: [LocalNetworkContext] = []
        let cancellable = monitor.contextPublisher.sink { combineEvents.append($0) }
        defer { cancellable.cancel() }

        // Duplicate refresh with unchanged probe must not emit extra change events
        _ = monitor.refreshNowSync()
        XCTAssertTrue(collector.events.isEmpty)
        XCTAssertEqual(combineEvents.count, 1)

        // Mutate probe and refresh synchronously
        probeBox.set(
            NetworkInterfaceProbeResult(
                wifiIP: "172.20.10.9",
                fallbackIP: "10.0.0.7",
                allIPv4Addresses: ["172.20.10.9", "10.0.0.7"]
            )
        )

        let refreshed = monitor.refreshNowSync()
        XCTAssertEqual(refreshed.wifiIP, "172.20.10.9")
        XCTAssertEqual(collector.events.count, 1)
        XCTAssertEqual(combineEvents.count, 2)

        // Cellular availability update emits new context
        let cellularUpdated = monitor.updateCellularAvailability(true)
        XCTAssertTrue(cellularUpdated.hasCellular)
        XCTAssertEqual(collector.events.count, 2)

        // AsyncStream yields current snapshot immediately
        var iterator = monitor.contextStream().makeAsyncIterator()
        let firstStreamValue = await iterator.next()
        XCTAssertEqual(firstStreamValue, cellularUpdated)
    }

    func testDefaultInterfaceProbeAndLifecycle() {
        let monitor = LocalNetworkMonitor()
        let snapshot = monitor.refreshNowSync()
        for ip in snapshot.allIPv4Addresses {
            XCTAssertTrue(LocalNetworkContext.isValidIPv4(ip))
            XCTAssertFalse(ip.hasPrefix("169.254."))
            XCTAssertFalse(ip.hasPrefix("0."))
            XCTAssertNotEqual(ip, "127.0.0.1")
        }
        monitor.start()
        monitor.stop()
    }
}
