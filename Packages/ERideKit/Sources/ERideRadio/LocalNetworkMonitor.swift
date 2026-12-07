import Combine
import Darwin
import ERideDomain
import Foundation
import Network

/// Result of inspecting active non-loopback IPv4 network interfaces.
public struct NetworkInterfaceProbeResult: Equatable, Sendable {
    public let wifiIP: String?
    public let fallbackIP: String?
    public let allIPv4Addresses: [String]

    public init(wifiIP: String?, fallbackIP: String?, allIPv4Addresses: [String]) {
        self.wifiIP = wifiIP
        self.fallbackIP = fallbackIP
        self.allIPv4Addresses = allIPv4Addresses
    }
}

/// Vendor-neutral local IPv4 and path monitor publishing `LocalNetworkContext`.
public final class LocalNetworkMonitor: @unchecked Sendable {
    public typealias InterfaceProbe = @Sendable () -> NetworkInterfaceProbeResult

    private let lock = NSLock()
    private let refreshLock = NSRecursiveLock()
    private let monitorQueue = DispatchQueue(label: "com.eridekit.radio.network", qos: .utility)
    private let probe: InterfaceProbe

    private var pathMonitor: NWPathMonitor?
    private var hasCellularPath: Bool
    private var _currentContext: LocalNetworkContext
    private var _onChange: (@Sendable (LocalNetworkContext) -> Void)?

    private let contextSubject: CurrentValueSubject<LocalNetworkContext, Never>
    private var streamContinuations: [UUID: AsyncStream<LocalNetworkContext>.Continuation] = [:]

    public init(
        probe: InterfaceProbe? = nil,
        initialHasCellular: Bool = false
    ) {
        let resolvedProbe: InterfaceProbe = probe ?? { Self.defaultInterfaceProbe() }
        self.probe = resolvedProbe
        self.hasCellularPath = initialHasCellular
        let initialContext = Self.buildContext(from: resolvedProbe(), hasCellular: initialHasCellular)
        self._currentContext = initialContext
        self.contextSubject = CurrentValueSubject(initialContext)
    }

    deinit {
        stop()
    }

    // MARK: - Public API

    public var currentContext: LocalNetworkContext {
        lock.lock()
        defer { lock.unlock() }
        return _currentContext
    }

    public var onChange: (@Sendable (LocalNetworkContext) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onChange
        }
        set {
            lock.lock()
            _onChange = newValue
            lock.unlock()
        }
    }

    public var contextPublisher: AnyPublisher<LocalNetworkContext, Never> {
        contextSubject.eraseToAnyPublisher()
    }

    public func contextStream() -> AsyncStream<LocalNetworkContext> {
        AsyncStream { continuation in
            let streamID = UUID()
            lock.lock()
            let current = _currentContext
            streamContinuations[streamID] = continuation
            lock.unlock()

            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.streamContinuations.removeValue(forKey: streamID)
                self.lock.unlock()
            }
        }
    }

    public func start() {
        lock.lock()
        if pathMonitor != nil {
            lock.unlock()
            return
        }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let cellular = path.usesInterfaceType(.cellular)
            self.lock.lock()
            self.hasCellularPath = cellular
            self.lock.unlock()
            _ = self.refreshNowSync()
        }
        monitor.start(queue: monitorQueue)
        refreshNow()
    }

    public func stop() {
        lock.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        lock.unlock()
        monitor?.cancel()
    }

    public func refreshNow() {
        monitorQueue.async { [weak self] in
            _ = self?.refreshNowSync()
        }
    }

    @discardableResult
    public func refreshNowSync() -> LocalNetworkContext {
        refreshLock.lock()
        defer { refreshLock.unlock() }

        let probeResult = probe()

        lock.lock()
        let cellular = hasCellularPath
        let nextContext = Self.buildContext(from: probeResult, hasCellular: cellular)
        let changed = (nextContext != _currentContext)
        if changed {
            _currentContext = nextContext
        }
        let callback = changed ? _onChange : nil
        let continuations = changed ? Array(streamContinuations.values) : []
        lock.unlock()

        if changed {
            contextSubject.send(nextContext)
            callback?(nextContext)
            for continuation in continuations {
                continuation.yield(nextContext)
            }
        }
        return nextContext
    }

    /// Updates the cellular path flag (useful for deterministic unit tests) and refreshes context.
    @discardableResult
    public func updateCellularAvailability(_ hasCellular: Bool) -> LocalNetworkContext {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        lock.lock()
        hasCellularPath = hasCellular
        lock.unlock()
        return refreshNowSync()
    }

    // MARK: - Probe & Normalization

    public static func buildContext(
        from probeResult: NetworkInterfaceProbeResult,
        hasCellular: Bool
    ) -> LocalNetworkContext {
        let filteredWifi = probeResult.wifiIP.flatMap { isUsableLocalIPv4($0) ? $0 : nil }
        let filteredFallback = probeResult.fallbackIP.flatMap { isUsableLocalIPv4($0) ? $0 : nil }

        var orderedAddresses: [String] = []
        var seen = Set<String>()

        if let wifi = filteredWifi, seen.insert(wifi).inserted {
            orderedAddresses.append(wifi)
        }
        for address in probeResult.allIPv4Addresses where isUsableLocalIPv4(address) {
            if seen.insert(address).inserted {
                orderedAddresses.append(address)
            }
        }
        if let fallback = filteredFallback, seen.insert(fallback).inserted {
            orderedAddresses.append(fallback)
        }

        let resolvedFallback = filteredFallback ?? orderedAddresses.first(where: { $0 != filteredWifi })
        return LocalNetworkContext(
            wifiIP: filteredWifi,
            fallbackIP: resolvedFallback,
            allIPv4Addresses: orderedAddresses,
            hasCellular: hasCellular
        )
    }

    public static func defaultInterfaceProbe() -> NetworkInterfaceProbeResult {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return NetworkInterfaceProbeResult(wifiIP: nil, fallbackIP: nil, allIPv4Addresses: [])
        }
        defer { freeifaddrs(ifaddrPointer) }

        var wifiIP: String?
        var otherIPs: [String] = []
        var seen = Set<String>()

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = current.pointee.ifa_addr else {
                continue
            }

            guard addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }

            let nullTerminatedPrefix = hostBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let ip = String(decoding: nullTerminatedPrefix, as: UTF8.self)
            guard isUsableLocalIPv4(ip) else { continue }

            guard let namePtr = current.pointee.ifa_name else {
                continue
            }
            let ifName = String(cString: namePtr)
            if ifName == "en0" {
                if wifiIP == nil {
                    wifiIP = ip
                }
            } else if seen.insert(ip).inserted {
                otherIPs.append(ip)
            }
        }

        var allAddresses: [String] = []
        if let wifiIP {
            allAddresses.append(wifiIP)
        }
        for ip in otherIPs where ip != wifiIP {
            allAddresses.append(ip)
        }

        return NetworkInterfaceProbeResult(
            wifiIP: wifiIP,
            fallbackIP: otherIPs.first,
            allIPv4Addresses: allAddresses
        )
    }

    private static func isUsableLocalIPv4(_ ip: String) -> Bool {
        guard LocalNetworkContext.isValidIPv4(ip) else { return false }
        if ip.hasPrefix("169.254.") || ip.hasPrefix("0.") || ip.hasPrefix("127.") {
            return false
        }
        return true
    }
}
