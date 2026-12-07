import Foundation

// MARK: - BLE Radio & Network Contracts

/// Exclusive BLE hardware lease slot identifier.
public enum BLESlotID: String, CaseIterable, Codable, Hashable, Sendable {
    case vehicleHead
    case controller
    case batteryBMS

    public var displayName: String {
        switch self {
        case .vehicleHead: return "车机"
        case .controller: return "电机控制器"
        case .batteryBMS: return "智能 BMS"
        }
    }
}

/// Discovered BLE peripheral metadata emitted by the radio broker.
public struct BLEDiscoveredPeripheral: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var rssi: Int
    public var advertisedServiceUUIDs: [String]
    public var manufacturerData: Data?
    public var localName: String?
    public var isSystemConnected: Bool
    public var lastSeen: Date

    public init(
        id: UUID,
        name: String,
        rssi: Int,
        advertisedServiceUUIDs: [String] = [],
        manufacturerData: Data? = nil,
        localName: String? = nil,
        isSystemConnected: Bool = false,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.manufacturerData = manufacturerData
        self.localName = localName
        self.isSystemConnected = isSystemConnected
        self.lastSeen = lastSeen
    }
}

/// Optional pre-subscribe GATT write descriptor (such as a link auth handshake payload).
public struct BLEPreSubscribeWrite: Equatable, Sendable {
    public var serviceUUID: String
    public var characteristicUUID: String
    public var payload: Data
    public var writeWithResponse: Bool

    public init(
        serviceUUID: String,
        characteristicUUID: String,
        payload: Data,
        writeWithResponse: Bool = true
    ) {
        self.serviceUUID = serviceUUID
        self.characteristicUUID = characteristicUUID
        self.payload = payload
        self.writeWithResponse = writeWithResponse
    }
}

/// Declarative GATT profile describing a plugin's expected services and characteristics.
public struct BLELinkProfile: Equatable, Sendable {
    public var slotID: BLESlotID
    public var pluginID: String
    public var serviceUUIDs: [String]
    public var excludedServiceUUIDs: [String]
    public var excludedNameKeywords: [String]
    public var notifyCharacteristicUUIDs: [String]
    public var writeCharacteristicUUIDs: [String]
    public var readCharacteristicUUIDs: [String]
    public var preSubscribeAuthWrite: BLEPreSubscribeWrite?
    public var isAlwaysPowered: Bool
    public var gattSettleDelaySeconds: TimeInterval
    public var requiresUnfilteredForegroundScan: Bool
    public var silentWriteFlipTimeoutSeconds: TimeInterval

    public init(
        slotID: BLESlotID,
        pluginID: String,
        serviceUUIDs: [String],
        excludedServiceUUIDs: [String] = [],
        excludedNameKeywords: [String] = [],
        notifyCharacteristicUUIDs: [String] = [],
        writeCharacteristicUUIDs: [String] = [],
        readCharacteristicUUIDs: [String] = [],
        preSubscribeAuthWrite: BLEPreSubscribeWrite? = nil,
        isAlwaysPowered: Bool = false,
        gattSettleDelaySeconds: TimeInterval = 0,
        requiresUnfilteredForegroundScan: Bool = false,
        silentWriteFlipTimeoutSeconds: TimeInterval = 2.5
    ) {
        self.slotID = slotID
        self.pluginID = pluginID
        self.serviceUUIDs = serviceUUIDs
        self.excludedServiceUUIDs = excludedServiceUUIDs
        self.excludedNameKeywords = excludedNameKeywords
        self.notifyCharacteristicUUIDs = notifyCharacteristicUUIDs
        self.writeCharacteristicUUIDs = writeCharacteristicUUIDs
        self.readCharacteristicUUIDs = readCharacteristicUUIDs
        self.preSubscribeAuthWrite = preSubscribeAuthWrite
        self.isAlwaysPowered = isAlwaysPowered
        self.gattSettleDelaySeconds = gattSettleDelaySeconds
        self.requiresUnfilteredForegroundScan = requiresUnfilteredForegroundScan
        self.silentWriteFlipTimeoutSeconds = silentWriteFlipTimeoutSeconds
    }
}

/// Connection lifecycle state of a managed BLE link session.
public enum BLELinkSessionState: Equatable, Sendable {
    case idle
    case bluetoothUnavailable(String)
    case scanning
    case awaitingPowerOn(peripheralName: String, peripheralID: UUID)
    case connecting(peripheralName: String, peripheralID: UUID)
    case connected(peripheralName: String, peripheralID: UUID)
    case reconnecting(reason: String)
    case failed(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var statusText: String {
        switch self {
        case .idle:
            return "未连接"
        case .bluetoothUnavailable(let detail):
            return detail.isEmpty ? "蓝牙不可用" : detail
        case .scanning:
            return "扫描中"
        case .awaitingPowerOn(let name, _):
            return name.isEmpty ? "等待车辆通电" : "等待 \(name) 通电"
        case .connecting(let name, _):
            return "正在连接 \(name)"
        case .connected(let name, _):
            return "已连接 \(name)"
        case .reconnecting(let reason):
            return reason.isEmpty ? "重连中" : "重连中: \(reason)"
        case .failed(let reason):
            return reason.isEmpty ? "连接失败" : reason
        }
    }
}

/// Controls how a `BLELinkSessionProtocol` waits for a link-layer connection to establish.
public enum BLELinkConnectMode: Equatable, Sendable {
    /// Interactive / manual connect with a bounded pre-connect + GATT timeout.
    case interactive(timeoutSeconds: TimeInterval = 15.0)
    /// Passive OS-level pending connect waiting silently for a bound peripheral to power on
    /// and advertise without pre-connect timeout churn; once link-layer `didConnect` fires,
    /// GATT discovery/setup still enforces `postConnectTimeoutSeconds`.
    case awaitPowerOn(postConnectTimeoutSeconds: TimeInterval = 15.0)
}

/// Vendor-neutral classification for errors thrown across `BLELinkSessionProtocol`.
public enum BLELinkErrorKind: Equatable, Sendable {
    case bluetoothUnavailable
    case peripheralNotFound
    case excludedPeripheral
    case leaseDenied
    case connectionTimeout
    case cancelled
    case other
}

/// Optional error conformance allowing `ERideCore` and plugins to classify BLE radio errors
/// without depending on concrete radio implementations.
public protocol BLELinkErrorClassifiable: Error, Sendable {
    var bleLinkErrorKind: BLELinkErrorKind { get }
}

/// Managed GATT link session leased for a single hardware slot.
public protocol BLELinkSessionProtocol: AnyObject, Sendable {
    var slotID: BLESlotID { get }
    var permission: BLELinkPermission { get }
    var state: BLELinkSessionState { get }
    var connectedPeripheralID: UUID? { get }
    var connectedPeripheralName: String? { get }
    var discoveredCharacteristics: [String: [String]] { get }

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? { get set }
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)? { get set }
    var onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)? { get set }
    var onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)? { get set }
    var onLog: (@Sendable (String) -> Void)? { get set }

    func connect(peripheralID: UUID) async throws
    func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws
    func disconnect()
    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws
    func readValue(characteristicUUID: String)
    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String)
}

public extension BLELinkSessionProtocol {
    func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws {
        _ = mode
        try await connect(peripheralID: peripheralID)
    }

    func write(_ data: Data, to characteristicUUID: String? = nil) throws {
        try write(data, auditFrame: nil, to: characteristicUUID)
    }
}

/// Central radio broker managing scan scheduling, device leases, and link sessions.
public protocol BLERadioBrokerProtocol: AnyObject, Sendable {
    var bluetoothAvailable: Bool { get }
    var bluetoothStateDescription: String { get }
    var discoveredPeripherals: [BLEDiscoveredPeripheral] { get }

    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? { get set }
    var onBluetoothStateChanged: (@Sendable (_ available: Bool, _ description: String) -> Void)? { get set }

    func startScan(for slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool)
    func stopScan(for slot: BLESlotID)
    func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral]

    func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool
    func releaseLease(peripheralID: UUID, for slot: BLESlotID)
    func leaseHolder(for peripheralID: UUID) -> BLESlotID?

    func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol

    func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID)
}

public extension BLERadioBrokerProtocol {
    func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID) {
        session.disconnect()
    }
}

/// Vendor-neutral local IPv4 network snapshot for display reachability and hotspot matching.
public struct LocalNetworkContext: Equatable, Sendable {
    public var wifiIP: String?
    public var fallbackIP: String?
    public var allIPv4Addresses: [String]
    public var hasCellular: Bool

    public init(
        wifiIP: String? = nil,
        fallbackIP: String? = nil,
        allIPv4Addresses: [String] = [],
        hasCellular: Bool = false
    ) {
        self.wifiIP = wifiIP
        self.fallbackIP = fallbackIP
        self.allIPv4Addresses = allIPv4Addresses
        self.hasCellular = hasCellular
    }

    public var preferredLocalIP: String? {
        wifiIP ?? fallbackIP
    }

    public static func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  let value = Int(part), (0...255).contains(value),
                  String(value) == part else {
                return false
            }
        }
        return true
    }
}

// MARK: - 4D Hardware Plugin Ports

/// Slot 1 port: vehicle head / body telemetry unit.
public protocol VehicleHeadPlugin: AnyObject, Sendable {
    var pluginID: String { get }
    var displayName: String { get }
    var linkProfile: BLELinkProfile { get }
    var isConnected: Bool { get }
    var isAuthenticated: Bool { get }
    var statusText: String { get }

    var onObservation: (@Sendable (TelemetryObservation) -> Void)? { get set }
    var onConnectionStateChanged: (@Sendable (BLELinkSessionState, String) -> Void)? { get set }
    var onLog: (@Sendable (String) -> Void)? { get set }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral) -> Int
    func start(
        profile: VehicleProfile,
        broker: any BLERadioBrokerProtocol,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    )
    func stop()
    func connect(deviceID: UUID)
    func reloadConfiguration(profile: VehicleProfile)
    func triggerManualConnect()
    func nudgeReconnectIfNeeded()
}

public extension VehicleHeadPlugin {
    func triggerManualConnect() {}
    func nudgeReconnectIfNeeded() {}
}

/// Slot 3 port: motor controller driver.
public protocol MotorControllerDriver: Sendable {
    var pluginID: String { get }
    var displayName: String { get }
    var linkProfile: BLELinkProfile { get }
    var commandGuard: any CommandGuardPolicy { get }
    var defaultPollIntervalMs: Int { get }
    var autoConnectEnabled: Bool { get }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int
    func configure(profile: VehicleProfile)
    func initialHandshakeCommands() -> [Data]
    func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)?
    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation]
    func resetSession()
}

public extension MotorControllerDriver {
    var autoConnectEnabled: Bool { true }
}

/// Slot 4 port: battery / energy observation plugin.
public protocol BatteryPlugin: AnyObject, Sendable {
    var pluginID: String { get }
    var displayName: String { get }
    var onObservation: (@Sendable (TelemetryObservation) -> Void)? { get set }

    func start(profile: VehicleProfile)
    func stop()
}

/// Slot 4 port: smart BMS BLE protocol driver (Phase 1 tested shell, Phase 2 hardware drivers).
public protocol SmartBMSDriver: Sendable {
    var pluginID: String { get }
    var displayName: String { get }
    var linkProfile: BLELinkProfile { get }
    var commandGuard: any CommandGuardPolicy { get }
    var defaultPollIntervalMs: Int { get }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int
    func configure(profile: VehicleProfile)
    func initialHandshakeCommands() -> [Data]
    func pollCommand(nowUptime: TimeInterval) -> Data?
    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation]
    func ingestAdvertisement(
        _ peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval
    ) -> TelemetryObservation?
    func resetSession()
}

// MARK: - Display Output Port (Slot 2, Pure Foundation)

/// Display pipeline delivery paradigm.
public enum DisplayDeliveryMode: Equatable, Sendable {
    case pushDriven(targetFps: Int)
    case pullDriven
}

/// Pixel buffer memory layout descriptor.
public enum DisplayPixelFormat: String, Codable, Equatable, Sendable {
    case bgra32
    case rgba32
}

/// Pure-Foundation frame container carrying either a zero-copy native buffer or raw pixel bytes.
public struct DisplayFrame: @unchecked Sendable {
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int
    public var pixelFormat: DisplayPixelFormat
    public var timestampUptime: TimeInterval
    public var nativeBuffer: AnyObject?
    public var pixelData: Data?

    public init(
        width: Int,
        height: Int,
        bytesPerRow: Int,
        pixelFormat: DisplayPixelFormat = .bgra32,
        timestampUptime: TimeInterval,
        nativeBuffer: AnyObject? = nil,
        pixelData: Data? = nil
    ) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.pixelFormat = pixelFormat
        self.timestampUptime = timestampUptime
        self.nativeBuffer = nativeBuffer
        self.pixelData = pixelData
    }
}

/// Runtime telemetry reported by an active display output plugin.
public struct DisplayStats: Equatable, Sendable {
    public var isRunning: Bool
    public var dashboardConnected: Bool
    public var statusMessage: String
    public var portConflictDetected: Bool
    public var rttMs: Double?
    public var actualFPS: Double
    public var framesSent: UInt64
    public var skippedCongestionFrames: UInt64

    public init(
        isRunning: Bool = false,
        dashboardConnected: Bool = false,
        statusMessage: String = "未推流",
        portConflictDetected: Bool = false,
        rttMs: Double? = nil,
        actualFPS: Double = 0,
        framesSent: UInt64 = 0,
        skippedCongestionFrames: UInt64 = 0
    ) {
        self.isRunning = isRunning
        self.dashboardConnected = dashboardConnected
        self.statusMessage = statusMessage
        self.portConflictDetected = portConflictDetected
        self.rttMs = rttMs
        self.actualFPS = actualFPS
        self.framesSent = framesSent
        self.skippedCongestionFrames = skippedCongestionFrames
    }
}

/// Startup parameters passed when starting a display output plugin.
public struct DisplayStartConfig: Equatable, Sendable {
    public var localIP: String
    public var targetIP: String
    public var screenProfile: DashScreenProfile
    public var targetFPS: Int
    public var idleFrameGateEnabled: Bool
    public var allowReusePort: Bool
    public var pluginConfigData: Data?

    public init(
        localIP: String,
        targetIP: String,
        screenProfile: DashScreenProfile,
        targetFPS: Int = 15,
        idleFrameGateEnabled: Bool = true,
        allowReusePort: Bool = false,
        pluginConfigData: Data? = nil
    ) {
        self.localIP = localIP
        self.targetIP = targetIP
        self.screenProfile = screenProfile
        self.targetFPS = targetFPS
        self.idleFrameGateEnabled = idleFrameGateEnabled
        self.allowReusePort = allowReusePort
        self.pluginConfigData = pluginConfigData
    }
}

/// Slot 2 port: external dashboard display streaming / projection output.
public protocol DisplayOutputPort: AnyObject, Sendable {
    var pluginID: String { get }
    var displayName: String { get }
    var deliveryMode: DisplayDeliveryMode { get }
    var currentScreenProfile: DashScreenProfile { get }
    var acceptsVideoFrames: Bool { get }
    var currentStats: DisplayStats { get }

    var onStatsChanged: (@Sendable (DisplayStats) -> Void)? { get set }
    var onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)? { get set }
    var onDemandChanged: (@Sendable (Bool) -> Void)? { get set }
    var onPullFrameRequested: (@Sendable () -> DisplayFrame?)? { get set }
    var onLog: (@Sendable (String) -> Void)? { get set }

    func matchesNetworkContext(_ ctx: LocalNetworkContext) -> Bool
    func probeReachability(context: LocalNetworkContext, config: DisplayStartConfig?) async -> Bool
    func start(config: DisplayStartConfig)
    func stop()
    func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool)
    func submitFrame(_ frame: DisplayFrame)
}

// MARK: - Infrastructure Ports & UI Plugin Routing Metadata

/// Diagnostic logger port supporting secret registration and automatic redaction.
public protocol RideLoggerProtocol: AnyObject, Sendable {
    func registerSecret(_ secret: String)
    func log(_ message: String, category: String)
    func redact(_ text: String) -> String
    func exportText() -> String
}

public extension RideLoggerProtocol {
    func log(_ message: String) {
        log(message, category: "APP")
    }
}

/// Scoped secure credential storage port (per-profile/plugin or global scope).
public protocol SecretStoreProtocol: AnyObject, Sendable {
    func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data>
    func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws
    func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws

    func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data>
    func saveGlobalSecret(_ data: Data, scope: String, key: String) throws
    func deleteGlobalSecret(scope: String, key: String) throws
}

public extension SecretStoreProtocol {
    func loadGlobalString(scope: String, key: String) -> CredentialLoadResult<String> {
        switch loadGlobalSecret(scope: scope, key: key) {
        case .notConfigured:
            return .notConfigured
        case .corrupted(let reason):
            return .corrupted(reason: reason)
        case .loaded(let data):
            guard let string = String(data: data, encoding: .utf8) else {
                return .corrupted(reason: "Secret payload is not valid UTF-8")
            }
            return .loaded(string)
        }
    }

    func saveGlobalString(_ value: String, scope: String, key: String) throws {
        try saveGlobalSecret(Data(value.utf8), scope: scope, key: key)
    }
}

/// Hardware slot category displayed in the Garage tab.
public enum PluginSlotKind: String, Codable, CaseIterable, Hashable, Sendable {
    case vehicleHead
    case displayOutput
    case motorController
    case batteryAndRange

    public var displayName: String {
        switch self {
        case .vehicleHead: return "车机"
        case .displayOutput: return "仪表投屏"
        case .motorController: return "电机控制器"
        case .batteryAndRange: return "电池与续航"
        }
    }
}

/// UI metadata descriptor allowing the Garage UI to route plugin-specific settings sheets cleanly.
public struct PluginSettingsDescriptor: Identifiable, Equatable, Sendable {
    public var id: String { pluginID }
    public var pluginID: String
    public var slotKind: PluginSlotKind
    public var displayName: String
    public var summary: String
    public var supportsBLEScanning: Bool
    public var supportsDedicatedSettingsSheet: Bool

    public init(
        pluginID: String,
        slotKind: PluginSlotKind,
        displayName: String,
        summary: String = "",
        supportsBLEScanning: Bool = false,
        supportsDedicatedSettingsSheet: Bool = true
    ) {
        self.pluginID = pluginID
        self.slotKind = slotKind
        self.displayName = displayName
        self.summary = summary
        self.supportsBLEScanning = supportsBLEScanning
        self.supportsDedicatedSettingsSheet = supportsDedicatedSettingsSheet
    }
}
