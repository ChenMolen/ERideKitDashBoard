import ERideCore
import ERideDomain
import Foundation
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot

/// 独立蓝牙扫描外设列表状态：仅被 `BLEScannerSheetView` 与 `NinebotVehicleSheetView` 订阅，
/// 彻底隔离 CoreBluetooth 高频 RSSI 广播抖动，避免后台扫描重绘车库或主仪表页面。
@MainActor
final class BLEScannerStore: ObservableObject {
    @Published private(set) var allDiscoveredPeripherals: [BLEDiscoveredPeripheral] = []
    @Published private(set) var scanningSlots: Set<BLESlotID> = []
    @Published private(set) var bluetoothAvailable: Bool = true
    @Published private(set) var bluetoothStateDescription: String = ""

    func updateDiscoveredPeripherals(_ list: [BLEDiscoveredPeripheral]) {
        if allDiscoveredPeripherals != list {
            allDiscoveredPeripherals = list
        }
    }

    func updateBluetoothState(available: Bool, description: String) {
        if bluetoothAvailable != available { bluetoothAvailable = available }
        if bluetoothStateDescription != description { bluetoothStateDescription = description }
    }

    func updateScanningSlot(_ slot: BLESlotID, isScanning: Bool) {
        if isScanning {
            if !scanningSlots.contains(slot) {
                scanningSlots.insert(slot)
            }
        } else {
            if scanningSlots.contains(slot) {
                scanningSlots.remove(slot)
            }
        }
    }
}

/// 车库多车管理、4 张活跃硬件槽位卡、实时瀑布图、按槽位蓝牙扫描与九号配对向导 ViewModel。
@MainActor
final class GarageViewModel: ObservableObject {
    /// 隔离的蓝牙扫描发现子状态（RSSI 高频刷新不会触发 `GarageViewModel.objectWillChange`）。
    let scannerStore = BLEScannerStore()

    @Published private(set) var profiles: [VehicleProfile] = []
    @Published private(set) var activeProfileID: UUID?
    @Published private(set) var lastProfileStoreWarning: String?
    @Published private(set) var activeDisplayModelName: String = ""

    @Published private(set) var vehicleHeadState: BLELinkSessionState = .idle
    @Published private(set) var vehicleHeadAuthenticated: Bool = false
    @Published private(set) var vehicleHeadStatusText: String = "未配置"
    @Published private(set) var vehicleHeadActiveChannel: NinebotNUSChannel = .nordic
    @Published private(set) var vehicleHeadAvailableChannels: [NinebotNUSChannel] = []
    @Published private(set) var vehicleHeadCredentialConfigured: Bool = false
    @Published private(set) var vehicleHeadCredentialSummary: String = "尚未配对"

    @Published private(set) var controllerState: BLELinkSessionState = .idle
    @Published private(set) var controllerConnectedID: UUID?

    @Published private(set) var batteryState: BLELinkSessionState = .idle
    @Published private(set) var displayStatusMessage: String = "未推流"
    @Published private(set) var displayConnected: Bool = false
    @Published private(set) var displayRunning: Bool = false
    @Published private(set) var liveWaterfall = DataSourceWaterfall()

    // Ninebot isolated pairing wizard state
    @Published private(set) var pairingInProgress: Bool = false
    @Published private(set) var pairingBusy: Bool = false
    @Published private(set) var pairingConnectedID: UUID?
    @Published private(set) var pairingDeviceName: String = ""
    @Published private(set) var pairingAvailableChannels: [NinebotNUSChannel] = []
    @Published private(set) var pairingActiveChannel: NinebotNUSChannel = .nordic
    @Published private(set) var pairingNameCandidates: [String] = []
    @Published private(set) var pairingSNHex: String = ""
    @Published private(set) var pairingAuthParamHex: String = ""
    @Published private(set) var pairingLogs: [String] = []

    #if DEBUG
    @Published var debugRawCaptureEnabled: Bool = false {
        didSet { container?.setDebugRawCaptureEnabled(debugRawCaptureEnabled) }
    }
    @Published private(set) var debugRawRXHex: String = ""
    @Published private(set) var debugProbeConnected: Bool = false
    #endif

    weak var container: AppContainer?

    var allDiscoveredPeripherals: [BLEDiscoveredPeripheral] { scannerStore.allDiscoveredPeripherals }
    var scanningSlots: Set<BLESlotID> { scannerStore.scanningSlots }
    var bluetoothAvailable: Bool { scannerStore.bluetoothAvailable }
    var bluetoothStateDescription: String { scannerStore.bluetoothStateDescription }

    var activeProfile: VehicleProfile? {
        if let container {
            return container.currentActiveProfile
        }
        guard let activeProfileID else { return nil }
        return profiles.first { $0.id == activeProfileID }
    }

    func syncProfiles(_ list: [VehicleProfile], activeID: UUID?, warning: String?) {
        if profiles != list { profiles = list }
        if activeProfileID != activeID { activeProfileID = activeID }
        if lastProfileStoreWarning != warning { lastProfileStoreWarning = warning }
        let nextDisplayName: String = {
            guard let active = list.first(where: { $0.id == activeID }) else {
                return ""
            }
            if active.displayPluginID == NinebotDisplayPlugin.pluginID {
                return NinebotDisplayConfig.decode(from: active, pluginID: NinebotDisplayPlugin.pluginID).model.displayName
            }
            return ""
        }()
        if activeDisplayModelName != nextDisplayName {
            activeDisplayModelName = nextDisplayName
        }
    }

    func updateVehicleHeadStatus(
        state: BLELinkSessionState,
        authenticated: Bool,
        statusText: String,
        activeChannel: NinebotNUSChannel,
        availableChannels: [NinebotNUSChannel]
    ) {
        if vehicleHeadState != state { vehicleHeadState = state }
        if vehicleHeadAuthenticated != authenticated { vehicleHeadAuthenticated = authenticated }
        if vehicleHeadStatusText != statusText { vehicleHeadStatusText = statusText }
        if vehicleHeadActiveChannel != activeChannel { vehicleHeadActiveChannel = activeChannel }
        if vehicleHeadAvailableChannels != availableChannels { vehicleHeadAvailableChannels = availableChannels }
    }

    func updateCredentialStatus(configured: Bool, summary: String) {
        if vehicleHeadCredentialConfigured != configured { vehicleHeadCredentialConfigured = configured }
        if vehicleHeadCredentialSummary != summary { vehicleHeadCredentialSummary = summary }
    }

    func updateControllerState(_ state: BLELinkSessionState, connectedID: UUID?) {
        if controllerState != state { controllerState = state }
        if controllerConnectedID != connectedID { controllerConnectedID = connectedID }
    }

    func updateBatteryState(_ state: BLELinkSessionState) {
        if batteryState != state { batteryState = state }
    }

    func updateDisplayStats(_ stats: DisplayStats) {
        if displayStatusMessage != stats.statusMessage { displayStatusMessage = stats.statusMessage }
        if displayConnected != stats.dashboardConnected { displayConnected = stats.dashboardConnected }
        if displayRunning != stats.isRunning { displayRunning = stats.isRunning }
    }

    func updateLiveWaterfall(_ waterfall: DataSourceWaterfall) {
        if liveWaterfall.rows != waterfall.rows {
            liveWaterfall = waterfall
        }
    }

    func updateDiscoveredPeripherals(_ list: [BLEDiscoveredPeripheral]) {
        scannerStore.updateDiscoveredPeripherals(list)
    }

    func updateBluetoothState(available: Bool, description: String) {
        scannerStore.updateBluetoothState(available: available, description: description)
    }

    func updateScanningSlot(_ slot: BLESlotID, isScanning: Bool) {
        scannerStore.updateScanningSlot(slot, isScanning: isScanning)
    }

    func updatePairingState(
        inProgress: Bool? = nil,
        busy: Bool? = nil,
        connectedID: UUID?? = nil,
        deviceName: String? = nil,
        availableChannels: [NinebotNUSChannel]? = nil,
        activeChannel: NinebotNUSChannel? = nil,
        nameCandidates: [String]? = nil,
        snHex: String? = nil,
        authParamHex: String? = nil
    ) {
        if let inProgress { pairingInProgress = inProgress }
        if let busy { pairingBusy = busy }
        if let connectedID { pairingConnectedID = connectedID }
        if let deviceName { pairingDeviceName = deviceName }
        if let availableChannels { pairingAvailableChannels = availableChannels }
        if let activeChannel { pairingActiveChannel = activeChannel }
        if let nameCandidates { pairingNameCandidates = nameCandidates }
        if let snHex { pairingSNHex = snHex }
        if let authParamHex { pairingAuthParamHex = authParamHex }
    }

    func appendPairingLog(_ line: String) {
        pairingLogs.append(line)
        if pairingLogs.count > 120 {
            pairingLogs.removeFirst(pairingLogs.count - 120)
        }
    }

    func clearPairingLogs() {
        pairingLogs.removeAll()
    }

    #if DEBUG
    func updateDebugProbeState(connected: Bool, rawRXHex: String) {
        debugProbeConnected = connected
        debugRawRXHex = rawRXHex
    }
    #endif

    // MARK: - Profile & Slot Operations

    func saveProfile(_ profile: VehicleProfile, activate: Bool = true) {
        container?.saveProfile(profile, activate: activate)
    }

    func deleteProfile(id: UUID) {
        container?.deleteProfile(id: id)
    }

    func setActiveProfile(id: UUID) {
        container?.setActiveProfile(id: id)
    }

    func previewWaterfall(for draftProfile: VehicleProfile) -> DataSourceWaterfall {
        FieldArbiter.buildWaterfall(
            profile: draftProfile,
            observations: [],
            nowUptime: ProcessInfo.processInfo.systemUptime
        )
    }

    enum PluginConfigJSONError: LocalizedError {
        case invalidUTF8
        case invalidJSONObject

        var errorDescription: String? {
            switch self {
            case .invalidUTF8:
                return "无法以 UTF-8 编码解析配置文本"
            case .invalidJSONObject:
                return "参数配置必须是合法的 JSON 对象（{ ... }）"
            }
        }
    }

    func updateActiveProfile(_ transform: (inout VehicleProfile) -> Void) {
        guard var profile = container?.currentActiveProfile ?? activeProfile else { return }
        transform(&profile)
        container?.saveProfile(profile, activate: false)
    }

    func pluginConfigData(for pluginID: String) -> Data? {
        guard let profile = container?.currentActiveProfile ?? activeProfile else { return nil }
        return profile.pluginConfigs[pluginID] ?? PluginRegistry.defaultConfigData(for: pluginID)
    }

    func pluginConfigJSONText(for pluginID: String) -> String {
        guard let rawData = pluginConfigData(for: pluginID) else {
            return "{\n\n}"
        }
        if let obj = try? JSONSerialization.jsonObject(with: rawData),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: pretty, encoding: .utf8) {
            return text
        }
        return String(data: rawData, encoding: .utf8) ?? "{}"
    }

    func validatePluginConfigJSON(_ jsonText: String) -> Result<Data, Error> {
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawData = trimmed.data(using: .utf8) else {
            return .failure(PluginConfigJSONError.invalidUTF8)
        }
        do {
            let parsed = try JSONSerialization.jsonObject(with: rawData)
            guard parsed is [String: Any] else {
                return .failure(PluginConfigJSONError.invalidJSONObject)
            }
            let normalized = try JSONSerialization.data(withJSONObject: parsed, options: [.sortedKeys])
            return .success(normalized)
        } catch {
            return .failure(error)
        }
    }

    func savePluginConfigJSON(_ jsonText: String, for pluginID: String) throws {
        let data = try validatePluginConfigJSON(jsonText).get()
        updateActiveProfile { profile in
            profile.pluginConfigs[pluginID] = data
        }
    }

    func updatePluginConfig<T: Codable>(
        _ transform: (inout T) -> Void,
        for defaultConfig: @autoclosure () -> T,
        pluginID: String
    ) {
        updateActiveProfile { profile in
            var config: T = {
                if let data = profile.pluginConfigs[pluginID],
                   let decoded = try? JSONDecoder().decode(T.self, from: data) {
                    return decoded
                }
                return defaultConfig()
            }()
            transform(&config)
            if let data = try? JSONEncoder().encode(config) {
                profile.pluginConfigs[pluginID] = data
            }
        }
    }

    func resetPluginConfigToDefault(for pluginID: String) {
        updateActiveProfile { profile in
            if let def = PluginRegistry.defaultConfigData(for: pluginID) {
                profile.pluginConfigs[pluginID] = def
            } else {
                profile.pluginConfigs.removeValue(forKey: pluginID)
            }
        }
    }

    func updateNinebotConfig(_ transform: (inout NinebotVehicleConfig) -> Void) {
        guard var profile = container?.currentActiveProfile ?? activeProfile else { return }
        var cfg = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
        transform(&cfg)
        if let data = cfg.encodedData() {
            profile.pluginConfigs[NinebotTelemetrySession.pluginID] = data
            container?.saveProfile(profile, activate: false)
        }
    }

    func updateLingboConfig(_ transform: (inout LingboVehicleConfig) -> Void) {
        guard var profile = container?.currentActiveProfile ?? activeProfile else { return }
        var cfg = LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
        transform(&cfg)
        if let data = cfg.encodedData() {
            profile.pluginConfigs[LingboControllerDriver.pluginID] = data
            container?.saveProfile(profile, activate: false)
        }
    }

    func updateNinebotDisplayConfig(_ transform: (inout NinebotDisplayConfig) -> Void) {
        guard var profile = container?.currentActiveProfile ?? activeProfile else { return }
        var cfg = NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
        transform(&cfg)
        if let data = cfg.encodedData() {
            profile.pluginConfigs[NinebotDisplayPlugin.pluginID] = data
            container?.saveProfile(profile, activate: false)
        }
    }

    func boundPeripheralID(for slot: BLESlotID) -> UUID? {
        guard let profile = container?.currentActiveProfile ?? activeProfile else { return nil }
        let bindings = SlotPeripheralBindings.decode(from: profile)
        switch slot {
        case .vehicleHead:
            if let id = bindings.vehicleHeadPeripheralID {
                return id
            }
            if profile.vehiclePluginID == NinebotTelemetrySession.pluginID,
               let id = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID).boundPeripheralID {
                return id
            }
            return container?.boundVehicleHeadPeripheralID()
        case .controller:
            return bindings.controllerPeripheralID
                ?? container?.boundControllerPeripheralID()
        case .batteryBMS:
            return bindings.batteryBMSPeripheralID
                ?? container?.boundBatteryPeripheralID()
        }
    }

    func boundPeripheralName(for slot: BLESlotID) -> String {
        guard let profile = container?.currentActiveProfile ?? activeProfile else { return "" }
        let bindings = SlotPeripheralBindings.decode(from: profile)
        switch slot {
        case .vehicleHead:
            if let name = bindings.vehicleHeadPeripheralName, !name.isEmpty {
                return name
            }
            guard profile.vehiclePluginID == NinebotTelemetrySession.pluginID else { return "" }
            return loadNinebotCredential()?.btName ?? ""
        case .controller:
            if let name = bindings.controllerPeripheralName, !name.isEmpty {
                return name
            }
            guard profile.controllerPluginID == LingboControllerDriver.pluginID else { return "" }
            return LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID).boundPeripheralName ?? ""
        case .batteryBMS:
            return bindings.batteryBMSPeripheralName ?? ""
        }
    }

    func partitionedPeripherals(for slot: BLESlotID) -> (recommended: [BLEDiscoveredPeripheral], other: [BLEDiscoveredPeripheral]) {
        container?.partitionedPeripherals(for: slot) ?? ([], allDiscoveredPeripherals)
    }

    func startScan(for slot: BLESlotID) {
        container?.startSlotScan(slot: slot)
    }

    func stopScan(for slot: BLESlotID) {
        container?.stopSlotScan(slot: slot)
    }

    func refreshSystemConnected(for slot: BLESlotID) {
        container?.refreshSystemConnected(for: slot)
    }

    func toggleSlotConnection(slot: BLESlotID) {
        container?.toggleSlotConnection(slot: slot)
    }

    func connectAndBindPeripheral(slot: BLESlotID, peripheral: BLEDiscoveredPeripheral) {
        container?.connectAndBindPeripheral(slot: slot, peripheral: peripheral)
    }

    func forgetBoundPeripheral(slot: BLESlotID) {
        container?.forgetBoundPeripheral(slot: slot)
    }

    // MARK: - Ninebot Pairing Wizard

    func connectForPairing(_ device: BLEDiscoveredPeripheral) async throws {
        try await container?.connectNinebotPairing(device: device)
    }

    func runAutoProbe(extraKey1: String, advSNLen: Int?) async -> NinebotPairingSession.AutoProbeHit? {
        await container?.runNinebotAutoProbe(extraKey1: extraKey1, advSNLen: advSNLen)
    }

    func runPrecomm(key1: String, channel: NinebotNUSChannel?, advSNLen: Int?) async throws -> (authParam: Data, sn: Data, channel: NinebotNUSChannel) {
        guard let container else {
            throw NinebotEnc2Error.message("容器未就绪")
        }
        return try await container.runNinebotPrecomm(key1: key1, channel: channel, advSNLen: advSNLen)
    }

    func verifyPassword(key1: String, pwd: Data, channel: NinebotNUSChannel?, advSNLen: Int?) async throws -> NinebotPairingSession.HandshakeStepResult {
        guard let container else {
            throw NinebotEnc2Error.message("容器未就绪")
        }
        return try await container.runNinebotVerifyPassword(key1: key1, pwd: pwd, channel: channel, advSNLen: advSNLen)
    }

    func pairNewPassword(
        key1: String,
        newPwd: Data,
        channel: NinebotNUSChannel?,
        advSNLen: Int?,
        userConfirmed: Bool,
        onReadyForPButton: @escaping @Sendable () async -> Void
    ) async throws -> NinebotPairingSession.HandshakeStepResult {
        guard let container else {
            throw NinebotEnc2Error.message("容器未就绪")
        }
        return try await container.runNinebotPairNewPassword(
            key1: key1,
            newPwd: newPwd,
            channel: channel,
            advSNLen: advSNLen,
            userConfirmed: userConfirmed,
            onReadyForPButton: onReadyForPButton
        )
    }

    func selectPairingChannel(_ channel: NinebotNUSChannel) {
        pairingActiveChannel = channel
    }

    func releasePairingSession() {
        container?.releaseNinebotPairingSession()
    }

    func importNinebotCredentialJSON(_ rawJSON: String) throws -> NinebotCredential {
        guard let container else {
            throw NinebotEnc2Error.message("容器未就绪")
        }
        return try container.importNinebotCredentialJSON(rawJSON)
    }

    func saveManualNinebotCredential(_ credential: NinebotCredential) throws {
        try container?.saveNinebotCredential(credential)
    }

    func loadNinebotCredential() -> NinebotCredential? {
        container?.loadActiveNinebotCredential()
    }

    func exportNinebotCredentialJSON() -> CredentialLoadResult<String> {
        container?.exportActiveNinebotCredentialJSON() ?? .notConfigured
    }

    func clearNinebotCredential() {
        container?.clearActiveNinebotCredential()
    }

    func hasLegacyKeychainNinebotCredential() -> Bool {
        container?.readLegacyKeychainNinebotCredentialData() != nil
    }

    func importLegacyKeychainNinebotCredential() throws -> NinebotCredential {
        guard let container else {
            throw NinebotEnc2Error.message("容器未就绪")
        }
        return try container.importLegacyKeychainNinebotCredential()
    }

    #if DEBUG
    func startDebugProbeSession() async throws {
        try await container?.startDebugProbeSession()
    }

    func stopDebugProbeSession() {
        container?.stopDebugProbeSession()
    }

    func sendDebugRawHex(_ hex: String, characteristicUUID: String) throws {
        try container?.sendDebugRawHex(hex, characteristicUUID: characteristicUUID)
    }

    func clearDebugRawBuffer() {
        container?.clearDebugRawBuffer()
    }
    #endif
}
