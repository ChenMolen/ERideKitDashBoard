import Combine
import CoreGraphics
import ERideCore
import ERideDomain
import ERideNavigation
import ERidePreviewServer
import ERideRadio
import ERideRendering
import Foundation
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot
import Security
import SwiftUI
import UIKit

/// 组合根（Composition Root）：装配三平面引擎、4D 硬件插件、平台适配器与 6 个高内聚 ViewModel。
/// 支持 `activeProfile == nil`（0 台车冷启动与纯演示模式）零异常运行。
@MainActor
final class AppContainer: ObservableObject {
    // MARK: - Core & Subsystems

    let logger = AppLogger.shared
    let secretStore = ScopedKeychainStore()
    let preferences = AppPreferencesStore()
    let profileStore = ProfileStore()
    let historyStore = RideHistoryStore()
    let radioBroker: BLERadioBroker
    let networkMonitor = LocalNetworkMonitor()
    let telemetryHub = TelemetryHub()
    let capabilityRouter = CapabilityRouter()
    var autoRideController = AutoRideSessionController()
    let tripRecorder = TripRecorder()
    let demoSimulator = DemoRideSimulator()
    let renderer = DashboardRenderer()
    let httpServer = HTTPPreviewServer(availableThemes: ThemeRegistry.allDescriptors)
    let amapClient: AmapWebServiceClient
    let weatherService: AmapWeatherService
    let navigationEngine: CyclingNavigationEngine
    let gpsCalibrator = GPSSpeedCalibrator()
    let manualCalibrator = CircumferenceCalibrator()

    // MARK: - Platform Adapters

    let keepAlive = BackgroundKeepAlive()
    let locationMotion = LocationMotionProvider()
    let notificationService = RideNotificationService()

    // MARK: - 6 ViewModels

    let sessionVM = SessionViewModel()
    let telemetryVM = TelemetryViewModel()
    let garageVM = GarageViewModel()
    let calibrationVM = CalibrationViewModel()
    let navigationVM = NavigationViewModel()
    let historyVM = HistoryViewModel()

    // MARK: - Dynamic Active Plugins (Slot 1..4)

    private var activePluginProfileID: UUID?
    private var activePluginSignature: (String?, String?, String?, String?) = (nil, nil, nil, nil)
    private var vehicleHead: (any VehicleHeadPlugin)?
    private var displayOutput: (any DisplayOutputPort)?
    private var controllerClient: GenericControllerClient?
    private var batteryClient: GenericBatteryClient?
    private var pairingSession: NinebotPairingSession?
    private var pairingEpoch: UInt64 = 0

    #if DEBUG
    private var debugProbe: NinebotDebugProbe?
    private var debugLinkSession: (any BLELinkSessionProtocol)?
    private var debugProbeTargetID: UUID?
    private var debugProbeEpoch: UInt64 = 0
    private var debugProbeInFlight: Bool = false
    #endif

    // MARK: - Render Pump & Scheduling

    private final class RenderBox: @unchecked Sendable {
        private let lock = NSLock()
        var themeID: String = ThemeRegistry.defaultThemeID
        var signals = RenderSignals(snapshot: UnifiedRideSnapshot())
        var screenProfile: DashScreenProfile = .standard848x480
        var targetFPS: Int = 15
        var idleFrameGateEnabled: Bool = true
        var previewVisible: Bool = true
        var httpPreviewActive: Bool = false
        var hasHTTPViewers: Bool = false
        var displayOutput: (any DisplayOutputPort)?
        var displayAcceptsFrames: Bool = false
        var deliveryMode: DisplayDeliveryMode = .pushDriven(targetFps: 15)
        var displayDemandActive: Bool = false
        private var previewDispatchInFlight: Bool = false
        private var lastHTTPJPEGUptime: TimeInterval = 0
        var frameGate = DashboardFrameGate()

        struct RenderState {
            let themeID: String
            let signals: RenderSignals
            let screenProfile: DashScreenProfile
            let targetFPS: Int
            let idleFrameGateEnabled: Bool
            let previewVisible: Bool
            let httpPreviewActive: Bool
            let hasHTTPViewers: Bool
            let displayOutput: (any DisplayOutputPort)?
            let displayAcceptsFrames: Bool
            let deliveryMode: DisplayDeliveryMode
            let displayDemandActive: Bool
        }

        func write(
            themeID: String,
            signals: RenderSignals,
            screenProfile: DashScreenProfile,
            targetFPS: Int,
            idleFrameGateEnabled: Bool,
            previewVisible: Bool,
            httpPreviewActive: Bool,
            hasHTTPViewers: Bool,
            displayOutput: (any DisplayOutputPort)?,
            displayAcceptsFrames: Bool,
            deliveryMode: DisplayDeliveryMode
        ) {
            lock.withLock {
                let changedDisplay = self.displayOutput !== displayOutput
                self.themeID = themeID
                self.signals = signals
                self.screenProfile = screenProfile
                self.targetFPS = targetFPS
                self.idleFrameGateEnabled = idleFrameGateEnabled
                self.previewVisible = previewVisible
                self.httpPreviewActive = httpPreviewActive
                self.hasHTTPViewers = hasHTTPViewers
                self.displayOutput = displayOutput
                self.displayAcceptsFrames = displayAcceptsFrames
                self.deliveryMode = deliveryMode
                if changedDisplay {
                    self.displayDemandActive = displayAcceptsFrames
                }
            }
        }

        func setScreenProfileIfCurrent(_ profile: DashScreenProfile, for display: any DisplayOutputPort) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                guard displayOutput === display else { return }
                self.screenProfile = profile
                frameGate.wakeImmediately(at: now)
            }
        }

        func setDisplayDemandActive(_ active: Bool, for display: any DisplayOutputPort) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                guard displayOutput === display else { return }
                self.displayDemandActive = active
                if active {
                    frameGate.wakeImmediately(at: now)
                }
            }
        }

        func setDisplayRuntime(
            display: (any DisplayOutputPort)?,
            screenProfile: DashScreenProfile,
            deliveryMode: DisplayDeliveryMode
        ) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                let changedDisplay = self.displayOutput !== display
                self.displayOutput = display
                self.screenProfile = screenProfile
                self.deliveryMode = deliveryMode
                if changedDisplay {
                    let accepts = display?.acceptsVideoFrames ?? false
                    self.displayAcceptsFrames = accepts
                    self.displayDemandActive = accepts
                }
                frameGate.wakeImmediately(at: now)
            }
        }

        func clearDisplayState() {
            lock.withLock {
                self.displayOutput = nil
                self.displayAcceptsFrames = false
                self.displayDemandActive = false
                self.deliveryMode = .pushDriven(targetFps: 15)
            }
        }

        func snapshotState() -> RenderState {
            lock.withLock {
                RenderState(
                    themeID: themeID,
                    signals: signals,
                    screenProfile: screenProfile,
                    targetFPS: targetFPS,
                    idleFrameGateEnabled: idleFrameGateEnabled,
                    previewVisible: previewVisible,
                    httpPreviewActive: httpPreviewActive,
                    hasHTTPViewers: hasHTTPViewers,
                    displayOutput: displayOutput,
                    displayAcceptsFrames: displayAcceptsFrames,
                    deliveryMode: deliveryMode,
                    displayDemandActive: displayDemandActive
                )
            }
        }

        func wakeFrameGate(at now: TimeInterval) {
            lock.withLock {
                frameGate.wakeImmediately(at: now)
            }
        }

        func setPreviewVisible(_ visible: Bool) {
            lock.withLock {
                previewVisible = visible
            }
        }

        func resetFrameGate() {
            lock.withLock {
                frameGate.reset()
            }
        }

        func shouldRenderFrame(
            at now: TimeInterval,
            effectiveFPS: Int,
            idleGateEnabled: Bool,
            speedKmh: Double?,
            powerWatts: Double?,
            themeHasAmbientAnimation: Bool
        ) -> Bool {
            lock.withLock {
                frameGate.shouldRenderFrame(
                    at: now,
                    targetFPS: effectiveFPS,
                    idleGateEnabled: idleGateEnabled,
                    speedKmh: speedKmh,
                    powerWatts: powerWatts,
                    themeHasAmbientAnimation: themeHasAmbientAnimation
                )
            }
        }

        func tryBeginPreviewDispatch() -> Bool {
            lock.withLock {
                guard !previewDispatchInFlight else { return false }
                previewDispatchInFlight = true
                return true
            }
        }

        func finishPreviewDispatch() {
            lock.withLock {
                previewDispatchInFlight = false
            }
        }

        func shouldEncodeHTTPJPEG(now: TimeInterval, hasViewers: Bool) -> Bool {
            let interval = hasViewers ? 0.10 : 1.0
            return lock.withLock {
                guard now - lastHTTPJPEGUptime >= interval else { return false }
                lastHTTPJPEGUptime = now
                return true
            }
        }

        func statusSnapshot() -> (themeID: String, snapshot: UnifiedRideSnapshot, displayStats: DisplayStats) {
            lock.withLock {
                (themeID, signals.snapshot, displayOutput?.currentStats ?? DisplayStats())
            }
        }

        func isDisplayDemandActive() -> Bool {
            lock.withLock {
                displayDemandActive
            }
        }
    }

    private let renderBox = RenderBox()
    private let renderQueue = DispatchQueue(label: "com.eridekit.dashboard.renderPump", qos: .userInitiated)
    private let renderTickInFlightLock = NSLock()
    private var renderTickInFlight = false
    private var renderPumpTimer: DispatchSourceTimer?

    private var uiTimer: Timer?
    private var currentUITickInterval: TimeInterval = 0.05
    private var cancellables: Set<AnyCancellable> = []

    private var latestCoordinate: NavigationGeoPoint?
    private var latestHeading: Double = 0
    private var isInBackground = false
    private var isDashboardTabSelected = true
    private var isFullscreenPreviewVisible = false
    private var lastTelemetryPublishUptime: TimeInterval = 0
    private var lastWaterfallPublishUptime: TimeInterval = 0
    private var lastReachabilityProbeUptime: TimeInterval = 0
    private var activeStreamLocalIP: String?
    private var streamStartedAtUptime: TimeInterval = 0
    private var lastStreamRecoveryUptime: TimeInterval = 0
    private var lastTripMetrics: TripMetricsInput = .zero
    private var lastControllerRPM: Int?
    private var lastDisplayWakeState: DisplayWakeState = .disabled
    private var pendingAutoArchiveGraceActive = false
    private var cachedAmapKey: String?
    private var cachedDisplaySettings: PluginRegistry.DisplayRuntimeSettings?
    private var lastDiscoveryUIPublishUptime: TimeInterval = 0

    // MARK: - Init

    init() {
        self.radioBroker = BLERadioBroker(restoreIdentifier: "com.eridekit.dashboard.ble", logger: AppLogger.shared)
        self.amapClient = AmapWebServiceClient(logger: AppLogger.shared, secretStore: secretStore)
        self.weatherService = AmapWeatherService(client: amapClient, logger: AppLogger.shared, secretStore: secretStore)
        self.navigationEngine = CyclingNavigationEngine(client: amapClient, logger: AppLogger.shared, secretStore: secretStore)

        // Wire ViewModels <-> Container
        sessionVM.container = self
        garageVM.container = self
        calibrationVM.container = self
        navigationVM.container = self
        historyVM.container = self
        navigationVM.bind(engine: navigationEngine)

        runLegacyMigrationIfNeeded()
        registerKnownSecretsForRedaction()
        wireInfrastructureCallbacks()
        startRenderPumpTimer()

        // Sync initial store snapshots & reconcile persisted ride snapshots with current Garage vehicle names
        syncPreferencesToViewModels(preferences.snapshot)
        for profile in profileStore.profiles {
            historyStore.updateVehicleName(forProfileID: profile.id, newName: profile.name)
        }
        historyVM.syncVehicleNames(from: profileStore.profiles)
        historyVM.syncRecords(historyStore.records, warning: historyStore.lastLoadWarning)
        garageVM.syncProfiles(profileStore.profiles, activeID: profileStore.activeProfileID, warning: profileStore.lastLoadWarning)
        refreshAmapKeyStatus()

        // Cold-start safe: activeProfile may be nil (0 vehicles)
        activateProfile(profileStore.activeProfile)
        refreshLearnedWhPerKmForActiveProfile()

        networkMonitor.start()
        locationMotion.start()
        if preferences.httpPreviewEnabled {
            httpServer.start(port: preferences.httpPreviewPort)
        }

        updateTickLoopCadence()
        tick()
    }

    // MARK: - Legacy Non-Destructive Migration

    private func runLegacyMigrationIfNeeded() {
        preferences.migrateLegacyPreferences(
            from: .standard,
            keyPrefix: "lingbo",
            themeAliasMap: ["bmw": "motopro"]
        )
        let canonical = ThemeRegistry.canonicalID(preferences.selectedThemeID)
        if canonical != preferences.selectedThemeID {
            preferences.selectedThemeID = canonical
        }

        // Migrate Amap global key from legacy Keychain if new ScopedKeychainStore is unconfigured
        if case .notConfigured = secretStore.loadGlobalString(
            scope: AmapWebServiceClient.defaultCredentialScope,
            key: AmapWebServiceClient.defaultCredentialKey
        ) {
            if let legacyAmap = readLegacyKeychainString(
                service: "com.lingbodashboard.amap",
                account: "amap_web_service_key"
            ), !legacyAmap.isEmpty {
                try? secretStore.saveGlobalString(
                    legacyAmap,
                    scope: AmapWebServiceClient.defaultCredentialScope,
                    key: AmapWebServiceClient.defaultCredentialKey
                )
                logger.registerSecret(legacyAmap)
                logger.log("已从旧版 Keychain 迁移高德 Web 服务密钥", category: "MIGRATE")
            }
        }
    }

    private func registerKnownSecretsForRedaction() {
        if case .loaded(let amapKey) = amapClient.loadSavedKeyResult() {
            logger.registerSecret(amapKey)
        }
        if let profile = profileStore.activeProfile,
           case .loaded(let cred) = NinebotPairingSession.loadCredential(profileID: profile.id, secretStore: secretStore) {
            registerCredentialSecrets(cred)
        }
    }

    private func registerCredentialSecrets(_ cred: NinebotCredential) {
        logger.registerSecret(cred.pwdHex)
        logger.registerSecret(cred.snHex)
        logger.registerSecret(cred.authParamHex)
    }

    // MARK: - Infrastructure Wiring

    private func wireInfrastructureCallbacks() {
        keepAlive.onLog = { [weak self] msg in self?.logger.log(msg, category: "BG") }
        locationMotion.onLog = { [weak self] msg in self?.logger.log(msg, category: "GPS") }
        notificationService.onLog = { [weak self] msg in self?.logger.log(msg, category: "NOTIF") }

        locationMotion.onGPSUpdate = { [weak self] gps in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.telemetryVM.updateGPS(gps)
                self.telemetryHub.publish(self.locationMotion.currentObservation())
                let c = self.profileStore.activeProfile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
                self.gpsCalibrator.recordGPSSample(
                    speedKmh: gps.speedKmh,
                    speedAccuracyMs: gps.speedAccuracy,
                    horizontalAccuracyM: gps.horizontalAccuracy,
                    hasValidFix: gps.hasValidFix,
                    coordinate: gps.coordinate,
                    uptime: gps.uptime,
                    currentCircumferenceMeters: c
                )
                if let coord = gps.coordinate {
                    self.latestCoordinate = coord
                    self.latestHeading = gps.headingDegrees
                    if self.navigationEngine.activeRoute != nil {
                        self.navigationEngine.updateLocation(
                            coord,
                            headingDegrees: gps.headingDegrees,
                            simpleMode: self.preferences.navSimpleMode,
                            key: nil
                        )
                    }
                }
            }
        }

        let hubForMotion = telemetryHub
        let motionProvider = locationMotion
        locationMotion.onMotionUpdate = { _ in
            // TelemetryHub.publish is thread-safe; avoid bouncing 25Hz IMU samples onto @MainActor
            hubForMotion.publish(motionProvider.currentObservation())
        }

        // Centralized BLE broker discovery -> immediate internal client ingest + throttled UI scanner store
        radioBroker.discoveredPeripheralsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                guard let self else { return }
                self.controllerClient?.ingestDiscoveredPeripherals(list)
                self.batteryClient?.ingestDiscoveredPeripherals(list)
                let now = ProcessInfo.processInfo.systemUptime
                let isScanning = !self.garageVM.scannerStore.scanningSlots.isEmpty || self.garageVM.pairingInProgress
                let minInterval: TimeInterval = isScanning ? 0.20 : 1.0
                if now - self.lastDiscoveryUIPublishUptime >= minInterval || list.count != self.garageVM.scannerStore.allDiscoveredPeripherals.count {
                    self.lastDiscoveryUIPublishUptime = now
                    self.garageVM.updateDiscoveredPeripherals(list)
                }
            }
            .store(in: &cancellables)

        radioBroker.bluetoothStatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                let wasAvailable = self.garageVM.scannerStore.bluetoothAvailable
                self.garageVM.updateBluetoothState(available: status.available, description: status.description)
                if status.available && !wasAvailable {
                    self.nudgeAutoConnectSlots()
                }
            }
            .store(in: &cancellables)

        networkMonitor.onChange = { [weak self] net in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleNetworkContextChanged(net)
            }
        }

        preferences.onChange = { [weak self] snap in
            Task { @MainActor [weak self] in
                self?.syncPreferencesToViewModels(snap)
            }
        }

        profileStore.onChange = { [weak self] profiles, activeID in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.garageVM.syncProfiles(profiles, activeID: activeID, warning: self.profileStore.lastLoadWarning)
                    self.historyVM.syncVehicleNames(from: profiles)
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.garageVM.syncProfiles(profiles, activeID: activeID, warning: self.profileStore.lastLoadWarning)
                    self.historyVM.syncVehicleNames(from: profiles)
                }
            }
        }

        historyStore.onChange = { [weak self] records in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.historyVM.syncRecords(records, warning: self.historyStore.lastLoadWarning)
                self.refreshLearnedWhPerKmForActiveProfile()
            }
        }

        capabilityRouter.onDisplayWakeStateChanged = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastDisplayWakeState = state
                self.sessionVM.updateDisplayWakeState(state)
            }
        }
        capabilityRouter.onVehicleExitedDisplay = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.logger.log("车机主动退出投屏页，本趟不再自动拉起", category: "WAKE")
                self.autoRideController.noteManualProjectionStopped()
                self.syncAutoRideViewModel()
                if self.displayOutput?.currentStats.isRunning == true {
                    self.stopStreaming(userInitiated: false)
                }
                self.sessionVM.bannerNotice = "仪表已退出投屏，本趟将不再自动拉起，下次开机恢复"
            }
        }
        capabilityRouter.onAutoParamsDiscovered = { [weak self] params in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let name = params.controllerModelName, !name.isEmpty {
                    self.logger.log("控制器自动参数同步：\(name)", category: "CTRL")
                }
            }
        }

        // HTTPPreviewServer callbacks
        httpServer.onReadyPort = { [weak self] port in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sessionVM.updateHTTPServerStatus(boundPort: port, token: self.httpServer.sessionToken)
            }
        }
        httpServer.onSelectTheme = { [weak self] rawID in
            Task { @MainActor [weak self] in
                self?.selectTheme(rawID)
            }
        }
        httpServer.onToggleDemo = { [weak self] enabled in
            Task { @MainActor [weak self] in
                self?.setDemoMode(enabled)
            }
        }
        httpServer.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                if action == "reset_trip" || action == "archive_trip" {
                    self?.archiveOrResetManualTrip()
                }
            }
        }
        httpServer.logsProvider = { [weak self] in
            self?.logger.exportText() ?? ""
        }
        let box = renderBox
        httpServer.statusProvider = {
            let (themeID, snap, stats) = box.statusSnapshot()
            let desc = ThemeRegistry.resolvedDescriptor(forID: themeID)
            return HTTPPreviewServer.StatusPayload(
                theme: desc.id,
                themeName: desc.displayName,
                demoMode: snap.isSimulated,
                speedKmh: snap.speedKmh ?? 0,
                rpm: snap.motorRPM ?? 0,
                powerWatts: snap.powerWatts ?? 0,
                voltage: snap.busVoltageVolts ?? snap.batteryVoltageVolts ?? 0,
                current: snap.lineCurrentAmps ?? 0,
                batteryPercent: snap.batteryPercent ?? 0,
                ecuTempC: Int((snap.controllerTempC ?? 0).rounded()),
                motorTempC: Int((snap.motorTempC ?? 0).rounded()),
                source: snap.primaryOrigin?.displayLabel ?? "IDLE",
                bleStatus: snap.controllerConnected ? (snap.controllerDeviceName ?? "已连接") : "未连接",
                streamStatus: stats.statusMessage,
                dashboardConnected: stats.dashboardConnected,
                rttMs: stats.rttMs,
                streamFPS: stats.actualFPS,
                circumferenceMeters: snap.circumferenceMeters
            )
        }
        httpServer.onLog = { [weak self] msg in
            self?.logger.log(msg, category: "HTTP")
        }
    }

    // MARK: - Dynamic Profile & 4D Plugin Assembly

    private func activateProfile(_ profile: VehicleProfile?) {
        let newSignature: (String?, String?, String?, String?) = (
            profile?.vehiclePluginID,
            profile?.displayPluginID,
            profile?.controllerPluginID,
            profile?.batteryPluginID
        )

        // If same profile ID & same plugin IDs, reload configuration in-place without dropping links
        if let profile,
           profile.id == activePluginProfileID,
           newSignature == activePluginSignature {
            reloadActiveProfileInPlace(profile)
            return
        }

        // Full teardown of previous plugins
        teardownActivePlugins()
        activePluginProfileID = profile?.id
        activePluginSignature = newSignature
        telemetryHub.clearAll()
        telemetryVM.clearHardwareTelemetry()
        lastTripMetrics = .zero
        tripRecorder.resetTrip()
        autoRideController = AutoRideSessionController()
        syncAutoRideViewModel()

        guard let profile else {
            cachedDisplaySettings = nil
            renderBox.clearDisplayState()
            sessionVM.syncProfileCapabilities(hasDisplay: false, hasWake: false, hasPowerSource: false)
            garageVM.updateCredentialStatus(configured: false, summary: "未选择车辆")
            garageVM.updateVehicleHeadStatus(
                state: .idle,
                authenticated: false,
                statusText: "未配置",
                activeChannel: .nordic,
                availableChannels: []
            )
            telemetryVM.updateVehicleHeadKeepaliveReplies(0)
            garageVM.updateControllerState(.idle, connectedID: nil)
            garageVM.updateBatteryState(.idle)
            garageVM.updateDisplayStats(DisplayStats())
            telemetryVM.updateScreenProfile(.standard848x480)
            garageVM.updateLiveWaterfall(telemetryHub.buildWaterfall(profile: nil, nowUptime: ProcessInfo.processInfo.systemUptime))
            updateTickLoopCadence()
            return
        }

        // 1. Slot 1: Vehicle Head
        var registeredCapabilities: [Any] = []
        if let head = PluginRegistry.makeVehicleHead(for: profile) {
            head.onObservation = { [weak self, weak head] obs in
                Task { @MainActor [weak self, weak head] in
                    guard let self, let head, self.vehicleHead === head else { return }
                    self.telemetryHub.publish(obs)
                    if let nb = head as? NinebotTelemetrySession {
                        self.telemetryVM.updateNinebotTelemetry(nb.latestTelemetry)
                        self.telemetryVM.updateVehicleHeadKeepaliveReplies(nb.tftKeepaliveReplies)
                        self.garageVM.updateVehicleHeadStatus(
                            state: self.garageVM.vehicleHeadState,
                            authenticated: nb.isAuthenticated,
                            statusText: nb.statusText,
                            activeChannel: nb.activeChannel,
                            availableChannels: nb.availableChannels
                        )
                    }
                }
            }
            head.onConnectionStateChanged = { [weak self, weak head] state, text in
                Task { @MainActor [weak self, weak head] in
                    guard let self, let head, self.vehicleHead === head else { return }
                    let nb = head as? NinebotTelemetrySession
                    self.telemetryVM.updateVehicleHeadKeepaliveReplies(nb?.tftKeepaliveReplies ?? 0)
                    self.garageVM.updateVehicleHeadStatus(
                        state: state,
                        authenticated: nb?.isAuthenticated ?? head.isAuthenticated,
                        statusText: text,
                        activeChannel: nb?.activeChannel ?? .nordic,
                        availableChannels: nb?.availableChannels ?? []
                    )
                    self.evaluateAutoRide(now: ProcessInfo.processInfo.systemUptime)
                    self.updateTickLoopCadence()
                }
            }
            head.onLog = { [weak self] msg in
                self?.logger.log(msg, category: "HEAD")
            }
            vehicleHead = head
            head.start(profile: profile, broker: radioBroker, secretStore: secretStore, logger: logger)
            registeredCapabilities.append(head)
        } else {
            garageVM.updateVehicleHeadStatus(
                state: .idle,
                authenticated: false,
                statusText: "未配置",
                activeChannel: .nordic,
                availableChannels: []
            )
            telemetryVM.updateVehicleHeadKeepaliveReplies(0)
        }

        let slotBindings = SlotPeripheralBindings.decode(from: profile)

        // 2. Slot 2: Display Output
        if let display = PluginRegistry.makeDisplayOutput(for: profile) {
            bindDisplayCallbacks(display)
            displayOutput = display
            cachedDisplaySettings = PluginRegistry.resolveDisplaySettings(for: profile, display: display)
            refreshEffectiveScreenProfile(display.currentScreenProfile)
        } else {
            cachedDisplaySettings = nil
            renderBox.clearDisplayState()
            telemetryVM.updateScreenProfile(.standard848x480)
        }

        // 3. Slot 3: Motor Controller (bindBrokerDiscovery: false to avoid callback clobbering!)
        if let driver = PluginRegistry.makeControllerDriver(for: profile) {
            let client = GenericControllerClient(
                driver: driver,
                broker: radioBroker,
                logger: logger,
                bindBrokerDiscovery: false
            )
            client.onStateChanged = { [weak self, weak client] state in
                Task { @MainActor [weak self, weak client] in
                    guard let self, let client, self.controllerClient === client else { return }
                    self.garageVM.updateControllerState(state, connectedID: client.connectedDeviceID)
                    self.evaluateAutoRide(now: ProcessInfo.processInfo.systemUptime)
                    self.updateTickLoopCadence()
                }
            }
            client.onObservation = { [weak self, weak client] obs in
                Task { @MainActor [weak self, weak client] in
                    guard let self, let client, self.controllerClient === client else { return }
                    self.telemetryHub.publish(obs)
                    if let rpm = obs.motorRPM {
                        self.lastControllerRPM = rpm
                        self.gpsCalibrator.recordControllerSample(
                            rpm: rpm,
                            speedKmh: obs.speedKmh ?? 0,
                            uptime: obs.observedUptime
                        )
                        if self.manualCalibrator.isRecording {
                            self.manualCalibrator.recordControllerSample(rpm: rpm, uptime: obs.observedUptime)
                        }
                    }
                    if let lb = driver as? LingboControllerDriver {
                        self.telemetryVM.updateLingboTelemetry(lb.lastTelemetry, basicInfo: lb.lastBasicInfo)
                    }
                    if self.isInBackground && self.autoRideController.phase == .idle {
                        self.evaluateAutoRide(now: ProcessInfo.processInfo.systemUptime)
                    }
                }
            }
            client.onStatsChanged = { [weak self, weak client] hz, valid in
                Task { @MainActor [weak self, weak client] in
                    guard let self, let client, self.controllerClient === client else { return }
                    let badCRC = (driver as? LingboControllerDriver)?.frameStats.checksumErrors ?? 0
                    self.telemetryVM.updateControllerStats(hz: hz, valid: valid, badCRC: badCRC)
                }
            }
            client.onLog = { [weak self] msg in
                self?.logger.log(msg, category: "CTRL")
            }
            client.boundPeripheralID = slotBindings.controllerPeripheralID
            client.configure(profile: profile)
            controllerClient = client
            if driver.autoConnectEnabled {
                client.start()
            } else {
                garageVM.updateControllerState(.idle, connectedID: nil)
            }
            registeredCapabilities.append(driver)
        } else {
            garageVM.updateControllerState(.idle, connectedID: nil)
        }

        // 4. Slot 4: Smart BMS (Phase 1 nil, ready for Phase 2)
        if let bmsDriver = PluginRegistry.makeBatteryDriver(for: profile) {
            let bClient = GenericBatteryClient(
                driver: bmsDriver,
                broker: radioBroker,
                logger: logger,
                bindBrokerDiscovery: false
            )
            bClient.onStateChanged = { [weak self, weak bClient] state in
                Task { @MainActor [weak self, weak bClient] in
                    guard let self, let bClient, self.batteryClient === bClient else { return }
                    self.garageVM.updateBatteryState(state)
                }
            }
            bClient.onObservation = { [weak self, weak bClient] obs in
                Task { @MainActor [weak self, weak bClient] in
                    guard let self, let bClient, self.batteryClient === bClient else { return }
                    self.telemetryHub.publish(obs)
                }
            }
            bClient.boundPeripheralID = slotBindings.batteryBMSPeripheralID
            bClient.configure(profile: profile)
            batteryClient = bClient
            if PluginRegistry.isBatteryAutoConnectEnabled(for: profile) {
                bClient.start()
            } else {
                garageVM.updateBatteryState(.idle)
            }
        } else {
            garageVM.updateBatteryState(.idle)
        }

        capabilityRouter.register(plugins: registeredCapabilities)
        lastDisplayWakeState = capabilityRouter.currentDisplayWakeState
        sessionVM.updateDisplayWakeState(lastDisplayWakeState)

        let hasPowerSource = profile.vehiclePluginID != nil || profile.controllerPluginID != nil || profile.displayPluginID != nil
        sessionVM.syncProfileCapabilities(
            hasDisplay: displayOutput != nil,
            hasWake: capabilityRouter.isDisplayWakeEnabled,
            hasPowerSource: hasPowerSource
        )
        refreshCredentialSummary(for: profile)
        syncThemeAppearanceToVehicleHead()
        garageVM.updateLiveWaterfall(telemetryHub.buildWaterfall(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime))
        updateTickLoopCadence()
    }

    @MainActor
    private func refreshEffectiveScreenProfile(_ overrideProfile: DashScreenProfile? = nil) {
        let effective = overrideProfile
            ?? displayOutput?.currentScreenProfile
            ?? cachedDisplaySettings?.screenProfile
            ?? .standard848x480
        telemetryVM.updateScreenProfile(effective)
        let deliveryMode = displayOutput?.deliveryMode
            ?? .pushDriven(targetFps: cachedDisplaySettings?.targetFPS ?? 15)
        renderBox.setDisplayRuntime(
            display: displayOutput,
            screenProfile: effective,
            deliveryMode: deliveryMode
        )
    }

    private func bindDisplayCallbacks(_ display: any DisplayOutputPort) {
        let box = renderBox
        let dashRenderer = renderer

        display.onStatsChanged = { [weak self, weak display] stats in
            Task { @MainActor [weak self, weak display] in
                guard let self, let display, self.displayOutput === display else { return }
                let prevRunning = self.garageVM.displayRunning
                self.telemetryVM.updateDisplayStats(stats)
                self.sessionVM.syncDisplayStats(stats)
                self.garageVM.updateDisplayStats(stats)
                if prevRunning != stats.isRunning {
                    self.updateTickLoopCadence()
                }
            }
        }
        display.onScreenProfileChanged = { [weak self, weak display] screenProfile in
            if let display {
                box.setScreenProfileIfCurrent(screenProfile, for: display)
            }
            Task { @MainActor [weak self, weak display] in
                guard let self, let display, self.displayOutput === display else { return }
                self.telemetryVM.updateScreenProfile(screenProfile)
            }
        }
        display.onDemandChanged = { [weak self, weak display] demanded in
            if let display {
                box.setDisplayDemandActive(demanded, for: display)
            }
            Task { @MainActor [weak self, weak display] in
                guard let self, let display, self.displayOutput === display else { return }
                self.updateTickLoopCadence()
            }
        }
        display.onPullFrameRequested = { [weak display] in
            guard let display else { return nil }
            let state = box.snapshotState()
            guard state.displayOutput === display else { return nil }
            var signals = state.signals
            signals.nowUptime = ProcessInfo.processInfo.systemUptime
            return dashRenderer.renderFrame(
                themeID: state.themeID,
                signals: signals,
                screenProfile: state.screenProfile
            )
        }
        display.onLog = { [weak self] msg in
            self?.logger.log(msg, category: "STREAM")
        }
    }

    private func reloadActiveProfileInPlace(_ profile: VehicleProfile) {
        let slotBindings = SlotPeripheralBindings.decode(from: profile)
        vehicleHead?.reloadConfiguration(profile: profile)
        controllerClient?.boundPeripheralID = slotBindings.controllerPeripheralID
        controllerClient?.configure(profile: profile)
        if let client = controllerClient {
            if !client.driver.autoConnectEnabled && !client.state.isConnected && client.state != .idle {
                client.stop()
            } else if client.driver.autoConnectEnabled && client.state == .idle {
                client.start()
            }
        }
        batteryClient?.boundPeripheralID = slotBindings.batteryBMSPeripheralID
        batteryClient?.configure(profile: profile)
        if let bClient = batteryClient {
            let autoConnect = PluginRegistry.isBatteryAutoConnectEnabled(for: profile)
            if !autoConnect && !bClient.state.isConnected && bClient.state != .idle {
                bClient.stop()
            } else if autoConnect && bClient.state == .idle {
                bClient.start()
            }
        }

        if let display = displayOutput,
           let nextSettings = PluginRegistry.resolveDisplaySettings(
               for: profile,
               display: display,
               previousSettings: cachedDisplaySettings
           ) {
            let prevSettings = cachedDisplaySettings
            let prevPluginData = prevSettings?.pluginConfigData
            cachedDisplaySettings = nextSettings
            let nextScreenProfile = nextSettings.screenProfile
            let pluginDataChanged = prevPluginData != nextSettings.pluginConfigData
            let nonRuntimeDisplayConfigChanged = PluginRegistry.didNonRuntimeDisplayConfigChange(
                from: prevSettings,
                to: nextSettings
            )
            if display.currentScreenProfile != nextScreenProfile
                || (display.currentStats.isRunning && nonRuntimeDisplayConfigChanged) {
                let wasRunning = display.currentStats.isRunning
                if wasRunning {
                    startStreaming(allowReusePort: nextSettings.allowReusePort, isAutomatic: true)
                    refreshEffectiveScreenProfile(display.currentScreenProfile)
                } else {
                    display.stop()
                    if let rebuilt = PluginRegistry.makeDisplayOutput(for: profile) {
                        bindDisplayCallbacks(rebuilt)
                        displayOutput = rebuilt
                        cachedDisplaySettings = PluginRegistry.resolveDisplaySettings(for: profile, display: rebuilt)
                        refreshEffectiveScreenProfile(rebuilt.currentScreenProfile)
                    }
                }
            } else if !display.currentStats.isRunning && pluginDataChanged {
                display.stop()
                if let rebuilt = PluginRegistry.makeDisplayOutput(for: profile) {
                    bindDisplayCallbacks(rebuilt)
                    displayOutput = rebuilt
                    cachedDisplaySettings = PluginRegistry.resolveDisplaySettings(for: profile, display: rebuilt)
                    refreshEffectiveScreenProfile(rebuilt.currentScreenProfile)
                }
            } else {
                display.updateRuntime(
                    targetFPS: nextSettings.targetFPS,
                    idleFrameGateEnabled: nextSettings.idleFrameGateEnabled
                )
                refreshEffectiveScreenProfile(nextScreenProfile)
            }
        } else if displayOutput == nil {
            cachedDisplaySettings = nil
            renderBox.clearDisplayState()
        }

        let hasPowerSource = profile.vehiclePluginID != nil || profile.controllerPluginID != nil || profile.displayPluginID != nil
        sessionVM.syncProfileCapabilities(
            hasDisplay: displayOutput != nil,
            hasWake: capabilityRouter.isDisplayWakeEnabled,
            hasPowerSource: hasPowerSource
        )
        refreshCredentialSummary(for: profile)
        renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
    }

    private func teardownActivePlugins() {
        #if DEBUG
        stopDebugProbeSession(restartOperational: false)
        #endif
        pairingEpoch &+= 1
        releaseNinebotPairingSession(restartOperational: false)
        if capabilityRouter.isDisplayWakeEnabled && (lastDisplayWakeState.isActiveOrWaking || capabilityRouter.currentDisplayWakeState.isActiveOrWaking) {
            capabilityRouter.requestDisplaySleep()
        }
        capabilityRouter.unregisterAll()
        displayOutput?.stop()
        displayOutput?.onStatsChanged = nil
        displayOutput?.onScreenProfileChanged = nil
        displayOutput?.onDemandChanged = nil
        displayOutput?.onPullFrameRequested = nil
        displayOutput?.onLog = nil
        displayOutput = nil
        renderBox.clearDisplayState()
        vehicleHead?.stop()
        vehicleHead?.onObservation = nil
        vehicleHead?.onConnectionStateChanged = nil
        vehicleHead?.onLog = nil
        vehicleHead = nil
        controllerClient?.stop()
        controllerClient?.onStateChanged = nil
        controllerClient?.onObservation = nil
        controllerClient?.onStatsChanged = nil
        controllerClient?.onLog = nil
        controllerClient = nil
        batteryClient?.stop()
        batteryClient?.onStateChanged = nil
        batteryClient?.onObservation = nil
        batteryClient?.onLog = nil
        batteryClient = nil
        activeStreamLocalIP = nil
        streamStartedAtUptime = 0
        sessionVM.syncDisplayStats(DisplayStats())
        garageVM.updateDisplayStats(DisplayStats())
    }

    private func refreshCredentialSummary(for profile: VehicleProfile) {
        guard let pluginID = profile.vehiclePluginID else {
            garageVM.updateCredentialStatus(configured: false, summary: "未配置车机")
            return
        }
        if pluginID == NinebotTelemetrySession.pluginID {
            switch NinebotPairingSession.loadCredential(profileID: profile.id, secretStore: secretStore) {
            case .notConfigured:
                garageVM.updateCredentialStatus(configured: false, summary: "尚未配对，按下方步骤扫描并配对")
            case .corrupted(let reason):
                garageVM.updateCredentialStatus(configured: false, summary: "凭证损坏：\(reason)")
            case .loaded(let cred):
                let name = cred.btName.isEmpty ? "九号车机" : cred.btName
                garageVM.updateCredentialStatus(configured: true, summary: "\(name) · \(cred.pwdMasked)")
                registerCredentialSecrets(cred)
            }
            return
        }

        let bindings = SlotPeripheralBindings.decode(from: profile)
        let desc = PluginRegistry.descriptor(for: pluginID)
        if let boundID = bindings.vehicleHeadPeripheralID {
            let boundName = (bindings.vehicleHeadPeripheralName?.isEmpty == false ? bindings.vehicleHeadPeripheralName : nil)
                ?? desc?.displayName
                ?? pluginID
            garageVM.updateCredentialStatus(
                configured: true,
                summary: "已绑定 \(boundName)（\(boundID.uuidString.prefix(8))）"
            )
        } else {
            garageVM.updateCredentialStatus(
                configured: false,
                summary: "\(desc?.displayName ?? pluginID) · 免配对（可直接在下方扫描/绑定）"
            )
        }
    }

    // MARK: - Main Tick Loop (20Hz Active / 1Hz Background Idle)

    private func startUITickLoop(interval: TimeInterval) {
        uiTimer?.invalidate()
        currentUITickInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        uiTimer = timer
    }

    private var needsHighFrequencyUITick: Bool {
        preferences.demoModeEnabled
            || (displayOutput?.currentStats.isRunning ?? false)
            || (displayOutput?.acceptsVideoFrames ?? false)
            || renderBox.isDisplayDemandActive()
            || autoRideController.phase.isActiveSession
            || autoRideController.manualRideActive
            || calibrationVM.isCalibrating
            || garageVM.controllerState.isConnected
            || garageVM.vehicleHeadAuthenticated
            || navigationEngine.activeRoute != nil
    }

    private func updateTickLoopCadence() {
        let desired: TimeInterval
        if isInBackground && !needsBackgroundKeepAlive {
            desired = 1.0
        } else if needsHighFrequencyUITick {
            desired = 0.05
        } else {
            // Foreground idle (0 vehicles or parked/disconnected): 4 Hz avoids burning main-thread budget
            desired = 0.25
        }
        guard abs(desired - currentUITickInterval) > 0.001 || uiTimer == nil else { return }
        startUITickLoop(interval: desired)
        if desired >= 0.5 {
            logger.log("已进入后台低功耗待机巡检 (1 Hz)", category: "BG")
        } else if desired >= 0.2 {
            logger.log("前台空闲待命节流 (4 Hz)", category: "BG")
        } else {
            logger.log("已恢复前台/骑行高频同步 (20 Hz)", category: "BG")
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let activeProfile = profileStore.activeProfile
        let prefs = preferences.snapshot

        maybeRefreshWeather(now: now, prefs: prefs)
        let activeWeather = prefs.weatherAlertEnabled ? weatherService.current : WeatherReading()
        navigationVM.updateWeather(activeWeather)

        let allowTripAndGPS = autoRideController.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: activeProfile?.autoRide.enabled ?? false,
            hasEligibleHardwarePowerSource: sessionVM.hasEligibleHardwarePowerSource,
            demoModeEnabled: prefs.demoModeEnabled,
            isCalibrating: calibrationVM.isCalibrating
        )

        let displayStats = displayOutput?.currentStats ?? DisplayStats()
        let isPowerOffGrace: Bool = {
            if case .powerOffGrace = autoRideController.phase { return true }
            return false
        }()

        var snap: UnifiedRideSnapshot
        var powerEvidences: [PowerEvidence] = []

        if prefs.demoModeEnabled {
            snap = demoSimulator.nextSnapshot(
                nowUptime: now,
                profile: activeProfile,
                dashboardConnected: displayStats.dashboardConnected,
                dashboardStatusText: displayStats.statusMessage,
                navSimpleMode: prefs.navSimpleMode,
                activeNavigation: navigationEngine.hudState
            )
            snap.weather = activeWeather
        } else {
            let result = telemetryHub.produceSnapshot(
                profile: activeProfile,
                tripMetrics: lastTripMetrics,
                displayStats: displayStats,
                navigation: navigationEngine.hudState,
                weather: activeWeather,
                allowGPSFallback: prefs.gpsFallbackEnabled && allowTripAndGPS && !isPowerOffGrace,
                capabilityRouter: capabilityRouter,
                nowUptime: now
            )
            snap = result.snapshot
            powerEvidences = result.powerEvidences

            evaluateAutoRide(now: now, snapshot: snap, powerEvidences: powerEvidences)

            let postAllowTrip = autoRideController.shouldAllowGPSFallbackAndTrip(
                autoRideEnabled: activeProfile?.autoRide.enabled ?? false,
                hasEligibleHardwarePowerSource: sessionVM.hasEligibleHardwarePowerSource,
                demoModeEnabled: false,
                isCalibrating: calibrationVM.isCalibrating
            )
            let postGrace: Bool = {
                if case .powerOffGrace = autoRideController.phase { return true }
                return false
            }()
            lastTripMetrics = tripRecorder.recordStep(
                snapshot: snap,
                profile: activeProfile,
                phase: autoRideController.phase,
                allowTripIntegration: postAllowTrip,
                allowGPSRecording: postAllowTrip && !postGrace,
                nowUptime: now
            )
            snap.tripDistanceKm = lastTripMetrics.tripDistanceKm
            snap.tripDurationSec = lastTripMetrics.tripDurationSec
            snap.maxSpeedKmh = lastTripMetrics.maxSpeedKmh
            snap.avgSpeedKmh = lastTripMetrics.avgSpeedKmh
            snap.peakPowerWatts = lastTripMetrics.peakPowerWatts
            snap.peakRegenWatts = lastTripMetrics.peakRegenWatts
            snap.tripEnergyWh = lastTripMetrics.tripEnergyWh
            snap.effectiveWhPerKm = lastTripMetrics.effectiveWhPerKm
            snap.speedHistory = lastTripMetrics.speedHistory
        }

        // Sync RenderBox for RenderPump (use cachedDisplaySettings — zero JSONDecoder on MainActor tick)
        let displaySettings = cachedDisplaySettings
        let screenProfile = displayOutput?.currentScreenProfile ?? telemetryVM.screenProfile
        let targetFPS = (displayOutput != nil) ? (displaySettings?.targetFPS ?? 15) : 15
        let idleGateEnabled = (displayOutput != nil) ? (displaySettings?.idleFrameGateEnabled ?? true) : true
        let deliveryMode = displayOutput?.deliveryMode ?? .pushDriven(targetFps: targetFPS)
        let previewVisible = !isInBackground && (isDashboardTabSelected || isFullscreenPreviewVisible)
        let httpActive = prefs.httpPreviewEnabled && sessionVM.httpBoundPort > 0
        let signals = RenderSignals(
            snapshot: snap,
            maxSpeedScale: activeProfile?.scale.maxSpeedScale ?? 80,
            maxPowerWatts: activeProfile?.scale.maxPowerWatts ?? 3000.0,
            keepoutDebug: prefs.keepoutDebugOverlay,
            appearanceMode: prefs.appearanceMode,
            nowUptime: now
        )
        renderBox.write(
            themeID: ThemeRegistry.canonicalID(prefs.selectedThemeID),
            signals: signals,
            screenProfile: screenProfile,
            targetFPS: targetFPS,
            idleFrameGateEnabled: idleGateEnabled,
            previewVisible: previewVisible,
            httpPreviewActive: httpActive,
            hasHTTPViewers: httpServer.hasActiveStreamClients,
            displayOutput: displayOutput,
            displayAcceptsFrames: displayOutput?.acceptsVideoFrames ?? false,
            deliveryMode: deliveryMode
        )

        // Throttle high-frequency UI telemetry publishing
        let isDynamicMotion = prefs.demoModeEnabled
            || (snap.speedKmh ?? 0) >= 0.3
            || abs(snap.powerWatts ?? 0) >= 15
            || snap.controllerConnected
            || snap.vehicleHeadConnected
        let publishInterval: TimeInterval = isDynamicMotion ? 0.10 : 1.0
        if now - lastTelemetryPublishUptime >= publishInterval {
            lastTelemetryPublishUptime = now
            telemetryVM.updateSnapshot(snap)
        }

        // Periodic live waterfall refresh (1Hz)
        if now - lastWaterfallPublishUptime >= 1.0 {
            lastWaterfallPublishUptime = now
            garageVM.updateLiveWaterfall(telemetryHub.buildWaterfall(profile: activeProfile, nowUptime: now))
        }

        // Sync calibrator progress while recording
        if calibrationVM.isCalibrating {
            calibrationVM.refreshCalibrators(gpsCalibrator: gpsCalibrator, manualCalibrator: manualCalibrator)
        }

        #if DEBUG
        if let probe = debugProbe, garageVM.debugProbeConnected {
            let rx = probe.rawRXHex
            if rx != garageVM.debugRawRXHex {
                garageVM.updateDebugProbeState(connected: true, rawRXHex: rx)
            }
        }
        #endif

        // Display reachability probe & stream auto-recovery
        maybeProbeDisplayReachability(now: now, profile: activeProfile, displayStats: displayStats)
        maybeRecoverStream(now: now, profile: activeProfile, displayStats: displayStats)
    }

    // MARK: - Push-Driven Render Pump

    private func startRenderPumpTimer() {
        renderPumpTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(4))
        let box = renderBox
        let dashRenderer = renderer
        let server = httpServer
        let tVM = telemetryVM
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let entered = self.renderTickInFlightLock.withLock { () -> Bool in
                guard !self.renderTickInFlight else { return false }
                self.renderTickInFlight = true
                return true
            }
            guard entered else { return }
            defer {
                self.renderTickInFlightLock.withLock {
                    self.renderTickInFlight = false
                }
            }

            let state = box.snapshotState()
            let isPushMode: Bool = {
                if case .pushDriven = state.deliveryMode { return true }
                return false
            }()
            let needStream = isPushMode && state.displayAcceptsFrames && state.displayOutput != nil
            let needHTTP = state.httpPreviewActive && state.hasHTTPViewers
            let needPreview = state.previewVisible
            guard needStream || needHTTP || needPreview else { return }

            let now = ProcessInfo.processInfo.systemUptime
            let themeDesc = ThemeRegistry.resolvedDescriptor(forID: state.themeID)

            let desiredFPS: Int
            if needStream {
                desiredFPS = max(1, min(state.screenProfile.maxFps, state.targetFPS))
            } else if (state.signals.snapshot.speedKmh ?? 0) >= 0.3 || themeDesc.hasAmbientAnimation || state.signals.snapshot.isSimulated {
                desiredFPS = 15
            } else {
                desiredFPS = 4
            }

            let effectiveIdleGate = needStream ? state.idleFrameGateEnabled : true
            guard box.shouldRenderFrame(
                at: now,
                effectiveFPS: desiredFPS,
                idleGateEnabled: effectiveIdleGate,
                speedKmh: state.signals.snapshot.speedKmh,
                powerWatts: state.signals.snapshot.powerWatts,
                themeHasAmbientAnimation: themeDesc.hasAmbientAnimation
            ) else { return }

            var signals = state.signals
            signals.nowUptime = now
            let capturePreview = needPreview || state.httpPreviewActive
            guard let rendered = dashRenderer.renderPixelBufferWithOptionalPreview(
                themeID: state.themeID,
                signals: signals,
                screenProfile: state.screenProfile,
                capturePreviewImage: capturePreview
            ) else { return }

            if needStream, let display = state.displayOutput {
                let frame = DashboardRenderer.wrapPixelBuffer(rendered.pixelBuffer, timestampUptime: now)
                display.submitFrame(frame)
            }

            if let cgImg = rendered.previewImage {
                if needPreview && box.tryBeginPreviewDispatch() {
                    Task { @MainActor in
                        tVM.updatePreviewImage(cgImg)
                        box.finishPreviewDispatch()
                    }
                }
                if state.httpPreviewActive && box.shouldEncodeHTTPJPEG(now: now, hasViewers: state.hasHTTPViewers) {
                    if let jpeg = DashboardRenderer.encodeJPEG(cgImg, quality: 0.78) {
                        server.updateFrameJPEG(jpeg)
                    }
                }
            }
        }
        timer.resume()
        renderPumpTimer = timer
    }

    // MARK: - Auto-Ride State Machine

    private func evaluateAutoRide(
        now: TimeInterval,
        snapshot: UnifiedRideSnapshot? = nil,
        powerEvidences: [PowerEvidence] = []
    ) {
        let profile = profileStore.activeProfile
        let policy = profile?.autoRide ?? AutoRidePolicy(enabled: false, autoStartProjectionOnPowerOn: false, autoArchiveOnPowerOff: false)
        let snap = snapshot ?? telemetryVM.snapshot
        let displayStats = displayOutput?.currentStats ?? DisplayStats()
        let activeDisplayWake: Bool = {
            if case .active = lastDisplayWakeState { return true }
            return false
        }()

        let input = AutoRideSessionController.Input(
            nowUptime: now,
            policy: policy,
            hasEligibleHardwarePowerSource: sessionVM.hasEligibleHardwarePowerSource,
            powerEvidences: powerEvidences,
            currentSpeedKmh: snap.speedKmh,
            currentPowerWatts: snap.powerWatts,
            armedDistanceMeters: tripRecorder.armedDistanceMeters,
            tripDistanceKm: tripRecorder.currentTripDistanceKm,
            tripActiveSeconds: tripRecorder.currentTripActiveSeconds,
            displayReachable: sessionVM.dashboardReachableHint,
            displayWakeEnabled: capabilityRouter.isDisplayWakeEnabled,
            displayWakeActive: activeDisplayWake,
            streamRunning: displayStats.isRunning,
            dashboardConnected: displayStats.dashboardConnected,
            archiveNotificationEnabled: preferences.archiveNotificationEnabled,
            demoModeEnabled: preferences.demoModeEnabled,
            isCalibrating: calibrationVM.isCalibrating
        )

        let prevPhase = autoRideController.phase
        let actions = autoRideController.evaluate(input)
        if prevPhase != autoRideController.phase {
            logger.log("自动骑行状态切换：\(prevPhase) -> \(autoRideController.phase)", category: "TRIP")
            if case .armed = autoRideController.phase {
                capabilityRouter.wakeCoordinator.beginPowerSession(at: now)
            } else if case .idle = autoRideController.phase {
                capabilityRouter.wakeCoordinator.endPowerSession()
            }
            updateTickLoopCadence()
        }
        syncAutoRideViewModel()
        executeAutoRideActions(actions)
    }

    private func syncAutoRideViewModel() {
        sessionVM.syncAutoRide(
            phase: autoRideController.phase,
            statusText: autoRideController.statusBannerText,
            manualRideActive: autoRideController.manualRideActive,
            projectionSuppressed: autoRideController.manualProjectionSuppressed
        )
    }

    private func executeAutoRideActions(_ actions: [AutoRideSessionController.Action]) {
        let now = ProcessInfo.processInfo.systemUptime
        let activeProfile = profileStore.activeProfile
        for action in actions {
            switch action {
            case .ensureRideKeepAlive:
                if preferences.keepAliveEnabled && !keepAlive.isRunning {
                    _ = keepAlive.start()
                }
                UIApplication.shared.isIdleTimerDisabled = true
                if preferences.archiveNotificationEnabled {
                    notificationService.requestAuthorizationIfNeeded()
                }
            case .releaseRideKeepAlive:
                if !needsBackgroundKeepAlive {
                    keepAlive.stop()
                    UIApplication.shared.isIdleTimerDisabled = false
                }
            case .beginArmedPreBuffer:
                tripRecorder.beginArmedPreBuffer(profile: activeProfile)
            case .commitArmedPreBufferToRide:
                tripRecorder.commitArmedPreBuffer(profile: activeProfile)
            case .discardArmedPreBufferSilently:
                tripRecorder.discardArmedPreBuffer()
                lastTripMetrics = .zero
            case .requestDisplayWake:
                let modeID = activeDisplayWakeModeID(for: activeProfile)
                capabilityRouter.requestDisplayWake(modeID: modeID, reason: .autoRidePowerOn, nowUptime: now)
            case .startDisplayProjection:
                if displayOutput?.currentStats.isRunning != true {
                    startStreaming(allowReusePort: false, isAutomatic: true)
                }
            case .stopDisplayProjection:
                if displayOutput?.currentStats.isRunning == true {
                    stopStreaming(userInitiated: false)
                }
            case .archiveTrip(let notifyUser):
                archiveCurrentTrip(notifyUser: notifyUser)
            case .discardPendingTripSilently:
                tripRecorder.resetTrip()
                lastTripMetrics = .zero
            }
        }
    }

    private func archiveCurrentTrip(notifyUser: Bool) {
        let profile = profileStore.activeProfile
        let circumference = profile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
        if tripRecorder.hasActiveTripData {
            let archived = tripRecorder.makeArchiveRecord(circumferenceMeters: circumference, profile: profile)
            historyStore.append(archived.record, detail: archived.detail)
            logger.log(
                String(
                    format: "已归档行程[%@]：%.2f km，极速 %.1f km/h，明细 %d 点",
                    archived.record.vehicleNameSnapshot,
                    archived.record.distanceKm,
                    archived.record.maxSpeedKmh,
                    archived.detail.samples.count
                ),
                category: "TRIP"
            )
            sessionVM.bannerNotice = String(format: "行程已归档（%@ · %.2f km）", archived.record.vehicleNameSnapshot, archived.record.distanceKm)
            if notifyUser && preferences.archiveNotificationEnabled {
                notificationService.notifyRideArchived(
                    vehicleName: archived.record.vehicleNameSnapshot,
                    distanceKm: archived.record.distanceKm,
                    durationSec: archived.record.durationSec
                )
            }
        }
        tripRecorder.resetTrip()
        lastTripMetrics = .zero
        renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
    }

    // MARK: - Network, Weather & Stream Recovery

    private func handleNetworkContextChanged(_ net: LocalNetworkContext) {
        sessionVM.updateNetworkLocalIP(net.preferredLocalIP)
        if let ip = net.preferredLocalIP {
            logger.log("网络状态更新：本机 IP \(ip)", category: "NET")
        }
        if net.preferredLocalIP != activeStreamLocalIP {
            sessionVM.updateDashboardReachableHint(false)
        }
        if displayOutput?.matchesNetworkContext(net) == true {
            nudgeAutoConnectSlots()
        }
        if displayOutput?.currentStats.isRunning == true,
           let newIP = net.preferredLocalIP,
           newIP != activeStreamLocalIP {
            logger.log("检测到本机 Wi-Fi IP 切换（\(activeStreamLocalIP ?? "无") -> \(newIP)），自动换绑投屏", category: "STREAM")
            startStreaming(allowReusePort: false, isAutomatic: true)
        }
    }

    private func maybeProbeDisplayReachability(now: TimeInterval, profile: VehicleProfile?, displayStats: DisplayStats) {
        guard let display = displayOutput, !displayStats.isRunning else { return }
        let isArmed = (autoRideController.phase == .armed)
        let interval: TimeInterval = isArmed ? 1.5 : 6.0
        guard now - lastReachabilityProbeUptime >= interval else { return }
        let cachedNet = networkMonitor.currentContext
        guard display.matchesNetworkContext(cachedNet) || isArmed else {
            sessionVM.updateDashboardReachableHint(false)
            return
        }
        lastReachabilityProbeUptime = now

        let settings = cachedDisplaySettings
        let monitor = networkMonitor
        Task { [weak self, weak display] in
            guard let display else { return }
            let reachable = await Task.detached(priority: .utility) {
                // Refresh network interfaces off MainActor when armed to avoid getifaddrs stalls on UI thread
                let net = isArmed ? monitor.refreshNowSync() : cachedNet
                let startCfg = settings.map {
                    PluginRegistry.makeDisplayStartConfig(settings: $0, networkContext: net)
                }
                return await display.probeReachability(context: net, config: startCfg)
            }.value
            guard let self, self.displayOutput === display else { return }
            self.sessionVM.updateDashboardReachableHint(reachable)
            if reachable {
                self.nudgeAutoConnectSlots()
            }
        }
    }

    private func nudgeAutoConnectSlots() {
        guard radioBroker.bluetoothAvailable else { return }
        vehicleHead?.nudgeReconnectIfNeeded()
        controllerClient?.nudgeReconnectIfNeeded()
        batteryClient?.nudgeReconnectIfNeeded()
    }

    private func maybeRecoverStream(now: TimeInterval, profile: VehicleProfile?, displayStats: DisplayStats) {
        guard displayStats.isRunning, !displayStats.dashboardConnected,
              streamStartedAtUptime > 0,
              (now - streamStartedAtUptime) >= 8.0,
              (now - lastStreamRecoveryUptime) >= 8.0 else {
            return
        }
        lastStreamRecoveryUptime = now
        let net = networkMonitor.refreshNowSync()
        if let newIP = net.preferredLocalIP, newIP != activeStreamLocalIP {
            logger.log("推流自愈：检测到新 IP \(newIP)，自动换绑重启推流", category: "STREAM")
            startStreaming(allowReusePort: false, isAutomatic: true)
        } else if capabilityRouter.isDisplayWakeEnabled, !lastDisplayWakeState.isActive {
            let modeID = activeDisplayWakeModeID(for: profile)
            capabilityRouter.requestDisplayWake(modeID: modeID, reason: .streamRecovery, nowUptime: now)
        }
    }

    private func maybeRefreshWeather(now: TimeInterval, prefs: AppPreferencesStore.Snapshot) {
        guard prefs.weatherAlertEnabled, !prefs.demoModeEnabled else { return }
        guard let key = cachedAmapKey, !key.isEmpty else { return }
        guard let wgs84 = latestCoordinate else { return }
        let gcj02 = CoordinateTransform.wgs84ToGCJ02(wgs84)
        guard weatherService.needsRefresh(key: key, gcj02: gcj02, uptimeSec: now) else { return }
        weatherService.markAttempt(key: key, uptimeSec: now)
        let service = weatherService
        Task.detached(priority: .utility) {
            await service.refresh(key: key, gcj02: gcj02)
        }
    }

    // MARK: - User Actions: Streaming & Trip & Display Wake

    func toggleStreaming(allowReusePort: Bool = false) {
        if displayOutput?.currentStats.isRunning == true {
            stopStreaming(userInitiated: true)
        } else {
            startStreaming(allowReusePort: allowReusePort, isAutomatic: false)
        }
    }

    func startStreaming(allowReusePort: Bool = false, isAutomatic: Bool = false) {
        guard let display = displayOutput,
              let profile = profileStore.activeProfile,
              let settings = PluginRegistry.resolveDisplaySettings(for: profile, display: display) else {
            if !isAutomatic {
                sessionVM.bannerNotice = "当前车辆未配置外接仪表投屏模块"
            }
            return
        }
        cachedDisplaySettings = settings
        if !isAutomatic {
            autoRideController.noteManualProjectionStarted()
            capabilityRouter.wakeCoordinator.noteManualProjectionStarted()
            syncAutoRideViewModel()
        }

        let net = networkMonitor.refreshNowSync()
        sessionVM.updateNetworkLocalIP(net.preferredLocalIP)
        let startCfg = PluginRegistry.makeDisplayStartConfig(
            settings: settings,
            networkContext: net,
            allowReusePortOverride: allowReusePort
        )
        if profile.displayPluginID == NinebotDisplayPlugin.pluginID {
            guard LocalNetworkContext.isValidIPv4(startCfg.targetIP) else {
                if !isAutomatic {
                    sessionVM.bannerNotice = "仪表目标 IP 无效（默认 5 寸 192.168.1.1 / 4.3 寸 192.168.169.1）"
                }
                return
            }
            guard net.preferredLocalIP != nil else {
                if !isAutomatic {
                    sessionVM.bannerNotice = "未检测到 Wi-Fi 局域网 IP，请先连接仪表热点"
                }
                return
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        activeStreamLocalIP = net.preferredLocalIP
        streamStartedAtUptime = now
        lastStreamRecoveryUptime = now
        sessionVM.bannerNotice = nil

        if preferences.keepAliveEnabled && !keepAlive.isRunning {
            _ = keepAlive.start()
        }
        UIApplication.shared.isIdleTimerDisabled = true
        updateTickLoopCadence()

        if capabilityRouter.isDisplayWakeEnabled {
            let modeID = activeDisplayWakeModeID(for: profile)
            capabilityRouter.requestDisplayWake(modeID: modeID, reason: .streamStart, nowUptime: now)
        }

        refreshEffectiveScreenProfile(startCfg.screenProfile)
        display.start(config: startCfg)
        renderBox.wakeFrameGate(at: now)
        updateTickLoopCadence()
    }

    func stopStreaming(userInitiated: Bool = true) {
        if userInitiated {
            autoRideController.noteManualProjectionStopped()
            capabilityRouter.wakeCoordinator.noteManualProjectionStopped()
            syncAutoRideViewModel()
        }
        activeStreamLocalIP = nil
        streamStartedAtUptime = 0
        displayOutput?.stop()
        if capabilityRouter.isDisplayWakeEnabled && (lastDisplayWakeState.isActiveOrWaking || capabilityRouter.currentDisplayWakeState.isActiveOrWaking) {
            capabilityRouter.requestDisplaySleep()
        }
        if !needsBackgroundKeepAlive {
            keepAlive.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        updateTickLoopCadence()
        logger.log(userInitiated ? "已手动停止投屏（本趟不再自动拉起）" : "已停止仪表投屏", category: "STREAM")
    }

    func toggleManualRide() {
        let now = ProcessInfo.processInfo.systemUptime
        let profile = profileStore.activeProfile
        let policy = profile?.autoRide ?? AutoRidePolicy()

        if autoRideController.manualRideActive || autoRideController.phase.isActiveSession {
            let prevPhase = autoRideController.phase
            let actions = autoRideController.triggerManualRideStop(
                distanceKm: tripRecorder.currentTripDistanceKm,
                activeSeconds: tripRecorder.currentTripActiveSeconds,
                policy: policy,
                archiveNotificationEnabled: preferences.archiveNotificationEnabled
            )
            if prevPhase != autoRideController.phase && autoRideController.phase == .idle {
                capabilityRouter.wakeCoordinator.endPowerSession()
            }
            syncAutoRideViewModel()
            executeAutoRideActions(actions)
            updateTickLoopCadence()
            if !tripRecorder.hasActiveTripData && actions.isEmpty {
                sessionVM.bannerNotice = "已结束行程"
            }
        } else {
            if preferences.demoModeEnabled {
                preferences.demoModeEnabled = false
            }
            tripRecorder.beginManualTrip(profile: profile, uptime: now)
            lastTripMetrics = .zero
            let actions = autoRideController.triggerManualRideStart(nowUptime: now)
            syncAutoRideViewModel()
            executeAutoRideActions(actions)
            updateTickLoopCadence()
            sessionVM.bannerNotice = "已开始记录行程"
        }
    }

    func archiveOrResetManualTrip() {
        if autoRideController.manualRideActive || autoRideController.phase.isActiveSession {
            toggleManualRide()
            return
        }
        let actions = autoRideController.triggerArchiveNow(
            distanceKm: tripRecorder.currentTripDistanceKm,
            activeSeconds: tripRecorder.currentTripActiveSeconds,
            policy: profileStore.activeProfile?.autoRide ?? AutoRidePolicy(),
            archiveNotificationEnabled: preferences.archiveNotificationEnabled
        )
        syncAutoRideViewModel()
        executeAutoRideActions(actions)
        if actions.isEmpty {
            archiveCurrentTrip(notifyUser: false)
        }
        demoSimulator.reset()
        renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
    }

    func archiveRideNow() {
        let policy = profileStore.activeProfile?.autoRide ?? AutoRidePolicy()
        let prevPhase = autoRideController.phase
        let actions = autoRideController.triggerArchiveNow(
            distanceKm: tripRecorder.currentTripDistanceKm,
            activeSeconds: tripRecorder.currentTripActiveSeconds,
            policy: policy,
            archiveNotificationEnabled: preferences.archiveNotificationEnabled
        )
        if prevPhase != autoRideController.phase && autoRideController.phase == .idle {
            capabilityRouter.wakeCoordinator.endPowerSession()
        }
        syncAutoRideViewModel()
        executeAutoRideActions(actions)
        updateTickLoopCadence()
    }

    func cancelPendingAutoArchive() {
        autoRideController.cancelPendingArchive()
        syncAutoRideViewModel()
        logger.log("用户取消了本次自动归档倒计时", category: "TRIP")
    }

    private func activeDisplayWakeModeID(for profile: VehicleProfile?) -> String? {
        guard let profile, profile.vehiclePluginID == NinebotTelemetrySession.pluginID else { return nil }
        return NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID).tftProjectionMode.rawValue
    }

    func requestManualDisplayWake(forceIfAuthenticated: Bool) {
        let modeID = activeDisplayWakeModeID(for: profileStore.activeProfile)
        let ok = capabilityRouter.requestDisplayWake(
            modeID: modeID,
            reason: .manualUser,
            nowUptime: ProcessInfo.processInfo.systemUptime,
            forceIfAuthenticated: forceIfAuthenticated
        )
        if !ok {
            sessionVM.bannerNotice = "车机尚未认证连接或处于冷却中，请先在「车库 → 车机」确认连接状态"
        }
    }

    func requestManualDisplaySleep() {
        capabilityRouter.requestDisplaySleep()
    }

    var needsBackgroundKeepAlive: Bool {
        (displayOutput?.currentStats.isRunning ?? false)
            || calibrationVM.isCalibrating
            || autoRideController.phase.isActiveSession
            || autoRideController.manualRideActive
    }

    // MARK: - Theme & Global Preferences

    private func syncPreferencesToViewModels(_ snap: AppPreferencesStore.Snapshot) {
        sessionVM.syncPreferences(snap)
        navigationVM.syncPreferences(snap)
        navigationEngine.setSimpleMode(snap.navSimpleMode)
        if !snap.weatherAlertEnabled {
            weatherService.clear()
        }
        syncThemeAppearanceToVehicleHead()
    }

    private func syncThemeAppearanceToVehicleHead() {
        let desc = ThemeRegistry.resolvedDescriptor(forID: preferences.selectedThemeID)
        capabilityRouter.syncOverlayAppearance(isLight: desc.isLightAppearance)
    }

    func selectTheme(_ rawThemeID: String) {
        let canonical = ThemeRegistry.canonicalID(rawThemeID)
        preferences.selectedThemeID = canonical
        renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
        syncThemeAppearanceToVehicleHead()
        let desc = ThemeRegistry.resolvedDescriptor(forID: canonical)
        logger.log("切换仪表主题：\(desc.displayName)", category: "UI")
    }

    func cycleTheme(step: Int) {
        let all = ThemeRegistry.allDescriptors
        guard !all.isEmpty else { return }
        let current = ThemeRegistry.canonicalID(preferences.selectedThemeID)
        let idx = all.firstIndex(where: { $0.id == current }) ?? 0
        let nextIdx = (idx + step + all.count) % all.count
        selectTheme(all[nextIdx].id)
    }

    func setDemoMode(_ enabled: Bool) {
        preferences.demoModeEnabled = enabled
        let now = ProcessInfo.processInfo.systemUptime
        if enabled {
            demoSimulator.reset()
            if !autoRideController.manualRideActive && autoRideController.phase.isActiveSession {
                evaluateAutoRide(now: now)
            }
        }
        renderBox.wakeFrameGate(at: now)
        updateTickLoopCadence()
    }

    func setKeepoutDebug(_ enabled: Bool) {
        preferences.keepoutDebugOverlay = enabled
        renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        preferences.appearanceMode = mode
    }

    func setKeepAliveEnabled(_ enabled: Bool) {
        preferences.keepAliveEnabled = enabled
        if !enabled && keepAlive.isRunning {
            keepAlive.stop()
        }
    }

    func setGPSFallbackEnabled(_ enabled: Bool) {
        preferences.gpsFallbackEnabled = enabled
    }

    func setArchiveNotificationEnabled(_ enabled: Bool) {
        preferences.archiveNotificationEnabled = enabled
        if enabled {
            notificationService.requestAuthorizationIfNeeded()
        }
    }

    func setHTTPPreviewEnabled(_ enabled: Bool) {
        preferences.httpPreviewEnabled = enabled
        if enabled {
            httpServer.start(port: preferences.httpPreviewPort)
        } else {
            httpServer.stop()
            sessionVM.updateHTTPServerStatus(boundPort: 0, token: "")
        }
    }

    func setHTTPPreviewPort(_ port: UInt16) {
        preferences.httpPreviewPort = port
        if preferences.httpPreviewEnabled {
            httpServer.start(port: preferences.httpPreviewPort)
        }
    }

    func calibrateIMUZero() {
        locationMotion.calibrateIMUZero()
        sessionVM.bannerNotice = "惯导姿态零点已校准"
    }

    func requestAlwaysLocation() {
        locationMotion.requestAlwaysPermission()
    }

    func setDashboardTabSelected(_ selected: Bool) {
        isDashboardTabSelected = selected
        renderBox.setPreviewVisible(!isInBackground && (isDashboardTabSelected || isFullscreenPreviewVisible))
        if selected {
            renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    func setFullscreenPreviewVisible(_ visible: Bool) {
        isFullscreenPreviewVisible = visible
        renderBox.setPreviewVisible(!isInBackground && (isDashboardTabSelected || isFullscreenPreviewVisible))
        if visible {
            renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    func renderAllThumbnailsAsync(completion: @escaping @MainActor (String, CGImage) -> Void) {
        var sample = telemetryVM.snapshot
        let activeProfile = profileStore.activeProfile
        if (sample.speedKmh ?? 0) < 1 && !sample.isSimulated {
            sample = demoSimulator.nextSnapshot(
                nowUptime: ProcessInfo.processInfo.systemUptime,
                profile: activeProfile,
                dashboardConnected: true,
                dashboardStatusText: "预览",
                navSimpleMode: preferences.navSimpleMode,
                activeNavigation: nil
            )
        }
        let signals = RenderSignals(
            snapshot: sample,
            maxSpeedScale: activeProfile?.scale.maxSpeedScale ?? 80,
            maxPowerWatts: activeProfile?.scale.maxPowerWatts ?? 3000.0,
            keepoutDebug: preferences.keepoutDebugOverlay,
            appearanceMode: preferences.appearanceMode,
            nowUptime: 1.0
        )
        let screenProfile = telemetryVM.screenProfile
        var fx = RenderPowerFX()
        fx.step(snapshot: sample, maxSpeedScale: signals.maxSpeedScale, maxPowerWatts: signals.maxPowerWatts, nowUptime: 1.0)
        fx.displayedSpeed = sample.speedKmh ?? 0
        fx.displayedPowerW = sample.powerWatts ?? 0
        fx.powerFraction = max(0, min(1, (sample.powerWatts ?? 0) / max(500, signals.maxPowerWatts)))
        let rc = DashRenderContext(screenProfile: screenProfile, signals: signals, fx: fx)
        let dashRenderer = renderer
        let descriptors = ThemeRegistry.allDescriptors

        renderQueue.async {
            for desc in descriptors {
                if let img = dashRenderer.renderCGImage(themeID: desc.id, context: rc) {
                    Task { @MainActor in
                        completion(desc.id, img)
                    }
                }
            }
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isInBackground = false
            renderBox.setPreviewVisible(isDashboardTabSelected || isFullscreenPreviewVisible)
            networkMonitor.refreshNow()
            nudgeAutoConnectSlots()
            if needsBackgroundKeepAlive && preferences.keepAliveEnabled {
                _ = keepAlive.start()
            }
            updateTickLoopCadence()
            renderBox.wakeFrameGate(at: ProcessInfo.processInfo.systemUptime)
        case .inactive:
            if needsBackgroundKeepAlive && preferences.keepAliveEnabled {
                _ = keepAlive.start()
            }
        case .background:
            isInBackground = true
            renderBox.setPreviewVisible(false)
            if needsBackgroundKeepAlive {
                if preferences.keepAliveEnabled && !keepAlive.isRunning {
                    _ = keepAlive.start()
                }
                let taskLabel = (displayOutput?.currentStats.isRunning ?? false)
                    ? "投屏"
                    : (calibrationVM.isCalibrating ? "GPS 校准采样" : "自动骑行记录")
                logger.log(keepAlive.isRunning ? "App 已切入后台，静音保活维持\(taskLabel)运行" : "警告：已切后台但后台保活未开启，\(taskLabel)可能被挂起", category: "BG")
            }
            updateTickLoopCadence()
        @unknown default:
            break
        }
    }

    // MARK: - Garage & Profile Management

    var currentActiveProfile: VehicleProfile? {
        profileStore.activeProfile
    }

    func saveProfile(_ profile: VehicleProfile, activate: Bool) {
        let isExisting = profileStore.profile(for: profile.id) != nil
        if isExisting {
            profileStore.update(profile)
            tripRecorder.updateVehicleName(forProfileID: profile.id, newName: profile.name)
            historyStore.updateVehicleName(forProfileID: profile.id, newName: profile.name)
            if activate {
                profileStore.setActiveProfile(id: profile.id)
            }
        } else {
            profileStore.add(profile, activate: activate)
        }
        garageVM.syncProfiles(
            profileStore.profiles,
            activeID: profileStore.activeProfileID,
            warning: profileStore.lastLoadWarning
        )
        historyVM.syncVehicleNames(from: profileStore.profiles)

        if profileStore.activeProfileID == profile.id {
            activateProfile(profileStore.activeProfile)
            refreshLearnedWhPerKmForActiveProfile()
        }
    }

    func deleteProfile(id: UUID) {
        let wasActive = (profileStore.activeProfileID == id)
        profileStore.delete(id: id)
        garageVM.syncProfiles(
            profileStore.profiles,
            activeID: profileStore.activeProfileID,
            warning: profileStore.lastLoadWarning
        )
        historyVM.syncVehicleNames(from: profileStore.profiles)
        if wasActive {
            activateProfile(profileStore.activeProfile)
            refreshLearnedWhPerKmForActiveProfile()
        }
    }

    func setActiveProfile(id: UUID) {
        profileStore.setActiveProfile(id: id)
        garageVM.syncProfiles(
            profileStore.profiles,
            activeID: profileStore.activeProfileID,
            warning: profileStore.lastLoadWarning
        )
        activateProfile(profileStore.activeProfile)
        refreshLearnedWhPerKmForActiveProfile()
    }

    // MARK: - Slot BLE Scanning & Binding

    func boundVehicleHeadPeripheralID() -> UUID? {
        guard let profile = profileStore.activeProfile else { return nil }
        if let id = SlotPeripheralBindings.decode(from: profile).vehicleHeadPeripheralID {
            return id
        }
        if profile.vehiclePluginID == NinebotTelemetrySession.pluginID {
            return NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID).boundPeripheralID
        }
        return nil
    }

    func boundControllerPeripheralID() -> UUID? {
        if let id = controllerClient?.boundPeripheralID {
            return id
        }
        guard let profile = profileStore.activeProfile else { return nil }
        return SlotPeripheralBindings.decode(from: profile).controllerPeripheralID
    }

    func boundBatteryPeripheralID() -> UUID? {
        if let id = batteryClient?.boundPeripheralID {
            return id
        }
        guard let profile = profileStore.activeProfile else { return nil }
        return SlotPeripheralBindings.decode(from: profile).batteryBMSPeripheralID
    }

    func partitionedPeripherals(for slot: BLESlotID) -> (recommended: [BLEDiscoveredPeripheral], other: [BLEDiscoveredPeripheral]) {
        let list = garageVM.allDiscoveredPeripherals
        var recommended: [BLEDiscoveredPeripheral] = []
        var other: [BLEDiscoveredPeripheral] = []

        let activeProfile = profileStore.activeProfile
        let matcher: (BLEDiscoveredPeripheral) -> Int = {
            switch slot {
            case .vehicleHead:
                let boundID = boundVehicleHeadPeripheralID()
                if let head = vehicleHead {
                    return { dev in
                        if let boundID, dev.id == boundID { return 100 }
                        return head.matchConfidence(for: dev)
                    }
                }
                let slotMatcher = PluginRegistry.makeSlotMatcher(for: .vehicleHead, profile: activeProfile)
                return { dev in slotMatcher(dev, boundID) }
            case .controller:
                let boundID = boundControllerPeripheralID()
                if let driver = controllerClient?.driver {
                    return { dev in driver.matchConfidence(for: dev, boundPeripheralID: boundID) }
                }
                let slotMatcher = PluginRegistry.makeSlotMatcher(for: .controller, profile: activeProfile)
                return { dev in slotMatcher(dev, boundID) }
            case .batteryBMS:
                let boundID = boundBatteryPeripheralID()
                if let bDriver = batteryClient?.driver {
                    return { dev in bDriver.matchConfidence(for: dev, boundPeripheralID: boundID) }
                }
                let slotMatcher = PluginRegistry.makeSlotMatcher(for: .batteryBMS, profile: activeProfile)
                return { dev in slotMatcher(dev, boundID) }
            }
        }()

        for dev in list {
            if matcher(dev) > 0 {
                recommended.append(dev)
            } else {
                other.append(dev)
            }
        }
        return (recommended, other)
    }

    func startSlotScan(slot: BLESlotID) {
        let linkProfile: BLELinkProfile?
        switch slot {
        case .vehicleHead:
            linkProfile = vehicleHead?.linkProfile
                ?? PluginRegistry.defaultLinkProfile(for: .vehicleHead, profile: profileStore.activeProfile)
        case .controller:
            linkProfile = controllerClient?.driver.linkProfile
                ?? PluginRegistry.defaultLinkProfile(for: .controller, profile: profileStore.activeProfile)
        case .batteryBMS:
            linkProfile = batteryClient?.driver.linkProfile
                ?? PluginRegistry.defaultLinkProfile(for: .batteryBMS, profile: profileStore.activeProfile)
        }
        guard let linkProfile else { return }
        garageVM.updateScanningSlot(slot, isScanning: true)
        radioBroker.startScan(for: slot, profile: linkProfile, allowDuplicates: true)
    }

    func stopSlotScan(slot: BLESlotID) {
        garageVM.updateScanningSlot(slot, isScanning: false)
        radioBroker.stopScan(for: slot)
    }

    func refreshSystemConnected(for slot: BLESlotID) {
        let uuids: [String]
        switch slot {
        case .vehicleHead:
            uuids = vehicleHead?.linkProfile.serviceUUIDs
                ?? PluginRegistry.defaultLinkProfile(for: .vehicleHead, profile: profileStore.activeProfile)?.serviceUUIDs
                ?? []
        case .controller:
            uuids = controllerClient?.driver.linkProfile.serviceUUIDs
                ?? PluginRegistry.defaultLinkProfile(for: .controller, profile: profileStore.activeProfile)?.serviceUUIDs
                ?? []
        case .batteryBMS:
            uuids = batteryClient?.driver.linkProfile.serviceUUIDs
                ?? PluginRegistry.defaultLinkProfile(for: .batteryBMS, profile: profileStore.activeProfile)?.serviceUUIDs
                ?? []
        }
        let connected = radioBroker.retrieveSystemConnectedPeripherals(serviceUUIDs: uuids)
        if !connected.isEmpty {
            var merged = garageVM.allDiscoveredPeripherals
            for dev in connected where !merged.contains(where: { $0.id == dev.id }) {
                merged.append(dev)
            }
            garageVM.updateDiscoveredPeripherals(merged)
        }
    }

    func toggleSlotConnection(slot: BLESlotID) {
        switch slot {
        case .vehicleHead:
            guard let head = vehicleHead, let profile = profileStore.activeProfile else { return }
            if garageVM.vehicleHeadState == .idle || { if case .bluetoothUnavailable = garageVM.vehicleHeadState { return true }; return false }() {
                head.start(profile: profile, broker: radioBroker, secretStore: secretStore, logger: logger)
                head.triggerManualConnect()
            } else {
                head.stop()
            }
        case .controller:
            guard let client = controllerClient else { return }
            if client.state == .idle || { if case .bluetoothUnavailable = client.state { return true }; return false }() {
                client.start()
            } else {
                client.stop()
            }
        case .batteryBMS:
            guard let client = batteryClient else { return }
            if client.state == .idle || { if case .bluetoothUnavailable = client.state { return true }; return false }() {
                client.start()
            } else {
                client.stop()
            }
        }
    }

    func connectAndBindPeripheral(slot: BLESlotID, peripheral: BLEDiscoveredPeripheral) {
        stopSlotScan(slot: slot)
        switch slot {
        case .vehicleHead:
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.setPeripheral(id: peripheral.id, name: peripheral.name, for: .vehicleHead)
                bindings.encode(into: &profile)
                if profile.vehiclePluginID == NinebotTelemetrySession.pluginID {
                    var cfg = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
                    cfg.boundPeripheralID = peripheral.id
                    if let data = cfg.encodedData() {
                        profile.pluginConfigs[NinebotTelemetrySession.pluginID] = data
                    }
                }
                saveProfile(profile, activate: false)
            }
            vehicleHead?.connect(deviceID: peripheral.id)
            logger.log("已手动绑定车机蓝牙：\(peripheral.name)", category: "BLE")
        case .controller:
            controllerClient?.boundPeripheralID = peripheral.id
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.controllerPeripheralID = peripheral.id
                bindings.controllerPeripheralName = peripheral.name
                bindings.encode(into: &profile)
                if profile.controllerPluginID == LingboControllerDriver.pluginID {
                    var cfg = LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
                    cfg.boundPeripheralName = peripheral.name
                    if let data = cfg.encodedData() {
                        profile.pluginConfigs[LingboControllerDriver.pluginID] = data
                    }
                }
                saveProfile(profile, activate: false)
            }
            controllerClient?.connect(deviceID: peripheral.id)
            logger.log("已手动绑定控制器蓝牙：\(peripheral.name)", category: "BLE")
        case .batteryBMS:
            batteryClient?.boundPeripheralID = peripheral.id
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.batteryBMSPeripheralID = peripheral.id
                bindings.batteryBMSPeripheralName = peripheral.name
                bindings.encode(into: &profile)
                saveProfile(profile, activate: false)
            }
            batteryClient?.connect(deviceID: peripheral.id)
            logger.log("已手动绑定 BMS 蓝牙：\(peripheral.name)", category: "BLE")
        }
    }

    func forgetBoundPeripheral(slot: BLESlotID) {
        switch slot {
        case .vehicleHead:
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.setPeripheral(id: nil, name: nil, for: .vehicleHead)
                bindings.encode(into: &profile)
                if profile.vehiclePluginID == NinebotTelemetrySession.pluginID {
                    var cfg = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
                    cfg.boundPeripheralID = nil
                    if let data = cfg.encodedData() {
                        profile.pluginConfigs[NinebotTelemetrySession.pluginID] = data
                    }
                }
                saveProfile(profile, activate: false)
            }
            logger.log("已清除记住的车机蓝牙设备", category: "BLE")
        case .controller:
            controllerClient?.boundPeripheralID = nil
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.controllerPeripheralID = nil
                bindings.controllerPeripheralName = nil
                bindings.encode(into: &profile)
                if profile.controllerPluginID == LingboControllerDriver.pluginID {
                    var cfg = LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
                    cfg.boundPeripheralName = nil
                    if let data = cfg.encodedData() {
                        profile.pluginConfigs[LingboControllerDriver.pluginID] = data
                    }
                }
                saveProfile(profile, activate: false)
            }
            logger.log("已清除记住的控制器蓝牙设备", category: "BLE")
        case .batteryBMS:
            batteryClient?.boundPeripheralID = nil
            if var profile = profileStore.activeProfile {
                var bindings = SlotPeripheralBindings.decode(from: profile)
                bindings.batteryBMSPeripheralID = nil
                bindings.batteryBMSPeripheralName = nil
                bindings.encode(into: &profile)
                saveProfile(profile, activate: false)
            }
            logger.log("已清除记住的 BMS 蓝牙设备", category: "BLE")
        }
    }

    // MARK: - Isolated Ninebot Pairing Session (Exclusive .vehicleHead Lease Handoff)

    func connectNinebotPairing(device: BLEDiscoveredPeripheral) async throws {
        // 1. Release operational .vehicleHead lease first!
        stopSlotScan(slot: .vehicleHead)
        #if DEBUG
        stopDebugProbeSession(restartOperational: false)
        #endif
        vehicleHead?.stop()
        pairingSession?.release()
        pairingSession = nil
        pairingEpoch &+= 1
        let expectedEpoch = pairingEpoch
        garageVM.updatePairingState(inProgress: true, busy: true)
        try? await Task.sleep(nanoseconds: 120_000_000)

        guard pairingEpoch == expectedEpoch else {
            return
        }

        let session = NinebotPairingSession(broker: radioBroker, secretStore: secretStore, logger: logger)
        session.onLog = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.garageVM.appendPairingLog(msg)
            }
        }
        pairingSession = session
        defer {
            if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(busy: false)
            }
        }

        do {
            try await session.connect(deviceID: device.id, scanName: device.name, broker: radioBroker, logger: logger)
            guard pairingSession === session, pairingEpoch == expectedEpoch else {
                session.release()
                return
            }
            garageVM.updatePairingState(
                inProgress: true,
                connectedID: device.id,
                deviceName: session.gattDeviceName.isEmpty ? device.name : session.gattDeviceName,
                availableChannels: session.availableChannels,
                activeChannel: session.activeChannel,
                nameCandidates: session.nameCandidates
            )
        } catch {
            session.release()
            if pairingSession === session, pairingEpoch == expectedEpoch {
                pairingSession = nil
                garageVM.updatePairingState(inProgress: false, busy: false, connectedID: nil)
                restartVehicleHeadIfNeeded()
            } else if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(inProgress: false, busy: false, connectedID: nil)
            }
            throw error
        }
    }

    func runNinebotAutoProbe(extraKey1: String, advSNLen: Int?) async -> NinebotPairingSession.AutoProbeHit? {
        guard let session = pairingSession else { return nil }
        let expectedEpoch = pairingEpoch
        garageVM.updatePairingState(busy: true)
        defer {
            if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(busy: false)
            }
        }
        let hit = await session.autoProbeAll(extraKey1: extraKey1, advSNLen: advSNLen)
        guard pairingSession === session, pairingEpoch == expectedEpoch else {
            session.release()
            return nil
        }
        if let hit {
            garageVM.updatePairingState(
                activeChannel: hit.channel,
                snHex: NinebotHex.encode(hit.sn),
                authParamHex: NinebotHex.encode(hit.authParam)
            )
        }
        return hit
    }

    func runNinebotPrecomm(key1: String, channel: NinebotNUSChannel?, advSNLen: Int?) async throws -> (authParam: Data, sn: Data, channel: NinebotNUSChannel) {
        guard let session = pairingSession else {
            throw NinebotEnc2Error.message("配对会话未连接，请先在列表点击车辆")
        }
        let expectedEpoch = pairingEpoch
        garageVM.updatePairingState(busy: true)
        defer {
            if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(busy: false)
            }
        }
        let res = try await session.probePrecomm(key1: key1, channel: channel, advSNLen: advSNLen)
        guard pairingSession === session, pairingEpoch == expectedEpoch else {
            session.release()
            throw NinebotEnc2Error.message("配对会话已关闭")
        }
        garageVM.updatePairingState(
            activeChannel: res.channel,
            snHex: NinebotHex.encode(res.sn),
            authParamHex: NinebotHex.encode(res.authParam)
        )
        return res
    }

    func runNinebotVerifyPassword(key1: String, pwd: Data, channel: NinebotNUSChannel?, advSNLen: Int?) async throws -> NinebotPairingSession.HandshakeStepResult {
        guard let session = pairingSession, let profile = profileStore.activeProfile else {
            throw NinebotEnc2Error.message("请先选择车辆并连接配对会话")
        }
        let expectedEpoch = pairingEpoch
        garageVM.updatePairingState(busy: true)
        defer {
            if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(busy: false)
            }
        }

        let res = try await session.verifyPassword(
            profileID: profile.id,
            key1: key1,
            pwd: pwd,
            channel: channel,
            advSNLen: advSNLen,
            secretStore: secretStore
        )
        guard pairingSession === session, pairingEpoch == expectedEpoch else {
            session.release()
            throw NinebotEnc2Error.message("配对会话已关闭")
        }
        if res.ok {
            garageVM.updatePairingState(
                activeChannel: res.channel,
                snHex: NinebotHex.encode(res.sn),
                authParamHex: NinebotHex.encode(res.authParam)
            )
            finalizePairingCredentialAndRestartOperational(
                btName: res.key1,
                channel: res.channel,
                boardAddr: res.bleBoardAddr,
                peripheralID: garageVM.pairingConnectedID
            )
        }
        return res
    }

    func runNinebotPairNewPassword(
        key1: String,
        newPwd: Data,
        channel: NinebotNUSChannel?,
        advSNLen: Int?,
        userConfirmed: Bool,
        onReadyForPButton: @escaping @Sendable () async -> Void
    ) async throws -> NinebotPairingSession.HandshakeStepResult {
        guard let session = pairingSession, let profile = profileStore.activeProfile else {
            throw NinebotEnc2Error.message("请先选择车辆并连接配对会话")
        }
        let expectedEpoch = pairingEpoch
        garageVM.updatePairingState(busy: true)
        defer {
            if pairingEpoch == expectedEpoch {
                garageVM.updatePairingState(busy: false)
            }
        }

        let res = try await session.pairNewPassword(
            profileID: profile.id,
            key1: key1,
            newPwd: newPwd,
            channel: channel,
            advSNLen: advSNLen,
            userConfirmed: userConfirmed,
            secretStore: secretStore,
            logger: logger,
            onReadyForPButton: onReadyForPButton
        )
        guard pairingSession === session, pairingEpoch == expectedEpoch else {
            session.release()
            throw NinebotEnc2Error.message("配对会话已关闭")
        }
        if res.ok {
            garageVM.updatePairingState(
                activeChannel: res.channel,
                snHex: NinebotHex.encode(res.sn),
                authParamHex: NinebotHex.encode(res.authParam)
            )
            finalizePairingCredentialAndRestartOperational(
                btName: res.key1,
                channel: res.channel,
                boardAddr: res.bleBoardAddr,
                peripheralID: garageVM.pairingConnectedID
            )
        }
        return res
    }

    private func finalizePairingCredentialAndRestartOperational(
        btName: String,
        channel: NinebotNUSChannel,
        boardAddr: UInt8,
        peripheralID: UUID?
    ) {
        pairingEpoch &+= 1
        pairingSession?.release()
        pairingSession = nil
        garageVM.updatePairingState(inProgress: false, busy: false, connectedID: nil)

        garageVM.updateActiveProfile { p in
            var bindings = SlotPeripheralBindings.decode(from: p)
            if let peripheralID {
                bindings.vehicleHeadPeripheralID = peripheralID
            }
            if !btName.isEmpty {
                bindings.vehicleHeadPeripheralName = btName
            }
            bindings.encode(into: &p)

            var cfg = NinebotVehicleConfig.decode(from: p, pluginID: NinebotTelemetrySession.pluginID)
            cfg.preferredChannel = channel
            cfg.bleBoardAddr = boardAddr
            if let peripheralID {
                cfg.boundPeripheralID = peripheralID
            }
            cfg.autoConnect = true
            if let data = cfg.encodedData() {
                p.pluginConfigs[NinebotTelemetrySession.pluginID] = data
            }
        }
        if let profile = profileStore.activeProfile {
            refreshCredentialSummary(for: profile)
            if let head = vehicleHead {
                head.start(profile: profile, broker: radioBroker, secretStore: secretStore, logger: logger)
            }
        }
        sessionVM.bannerNotice = "已加密保存九号车机凭证（\(btName.isEmpty ? "九号车机" : btName)）"
    }

    func releaseNinebotPairingSession(restartOperational: Bool = true) {
        let wasInProgress = (pairingSession != nil) || garageVM.pairingInProgress
        pairingEpoch &+= 1
        pairingSession?.release()
        pairingSession = nil
        garageVM.updatePairingState(inProgress: false, busy: false, connectedID: nil)
        if restartOperational && wasInProgress {
            restartVehicleHeadIfNeeded()
        }
    }

    private func restartVehicleHeadIfNeeded() {
        guard let profile = profileStore.activeProfile,
              profile.vehiclePluginID == NinebotTelemetrySession.pluginID else {
            return
        }
        let cfg = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
        if cfg.autoConnect,
           case .loaded = NinebotPairingSession.loadCredential(profileID: profile.id, secretStore: secretStore) {
            vehicleHead?.start(profile: profile, broker: radioBroker, secretStore: secretStore, logger: logger)
        }
    }

    func importNinebotCredentialJSON(_ rawJSON: String) throws -> NinebotCredential {
        guard let profile = profileStore.activeProfile else {
            throw NinebotEnc2Error.message("请先在车库新建或选择车辆")
        }
        let cred = try NinebotPairingSession.importCredentialJSON(rawJSON, profileID: profile.id, secretStore: secretStore, logger: logger)
        applyImportedNinebotCredential(cred, profile: profile)
        return cred
    }

    func saveNinebotCredential(_ credential: NinebotCredential) throws {
        guard let profile = profileStore.activeProfile else {
            throw NinebotEnc2Error.message("请先在车库新建或选择车辆")
        }
        try NinebotCredentialStorage.save(credential, profileID: profile.id, secretStore: secretStore)
        registerCredentialSecrets(credential)
        applyImportedNinebotCredential(credential, profile: profile)
    }

    private func applyImportedNinebotCredential(_ cred: NinebotCredential, profile: VehicleProfile) {
        registerCredentialSecrets(cred)
        garageVM.updateActiveProfile { p in
            var bindings = SlotPeripheralBindings.decode(from: p)
            if let pid = UUID(uuidString: cred.peripheralUUID) {
                bindings.vehicleHeadPeripheralID = pid
            }
            if !cred.btName.isEmpty {
                bindings.vehicleHeadPeripheralName = cred.btName
            }
            bindings.encode(into: &p)

            var cfg = NinebotVehicleConfig.decode(from: p, pluginID: NinebotTelemetrySession.pluginID)
            if let ch = cred.nusChannel { cfg.preferredChannel = ch }
            if let board = cred.bleBoardAddr { cfg.bleBoardAddr = board }
            if let pid = UUID(uuidString: cred.peripheralUUID) { cfg.boundPeripheralID = pid }
            cfg.autoConnect = true
            if let data = cfg.encodedData() {
                p.pluginConfigs[NinebotTelemetrySession.pluginID] = data
            }
        }
        if let updated = profileStore.activeProfile {
            refreshCredentialSummary(for: updated)
            vehicleHead?.start(profile: updated, broker: radioBroker, secretStore: secretStore, logger: logger)
        }
        sessionVM.bannerNotice = "已导入并加密保存九号车机凭证（\(cred.btName.isEmpty ? "已配置" : cred.btName)）"
    }

    func loadActiveNinebotCredential() -> NinebotCredential? {
        guard let profile = profileStore.activeProfile else { return nil }
        if case .loaded(let cred) = NinebotPairingSession.loadCredential(profileID: profile.id, secretStore: secretStore) {
            return cred
        }
        return nil
    }

    func exportActiveNinebotCredentialJSON() -> CredentialLoadResult<String> {
        guard let profile = profileStore.activeProfile else { return .notConfigured }
        return NinebotPairingSession.exportCredentialJSON(profileID: profile.id, secretStore: secretStore)
    }

    func clearActiveNinebotCredential() {
        guard let profile = profileStore.activeProfile else { return }
        vehicleHead?.stop()
        try? NinebotPairingSession.clearCredential(profileID: profile.id, secretStore: secretStore)
        refreshCredentialSummary(for: profile)
        sessionVM.bannerNotice = "已清除当前车辆的九号配对凭证"
    }

    func readLegacyKeychainNinebotCredentialData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lingbodashboard.ninebot.enc2",
            kSecAttrAccount as String: "vehicle_credential_v1",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    func importLegacyKeychainNinebotCredential() throws -> NinebotCredential {
        guard let data = readLegacyKeychainNinebotCredentialData(),
              let raw = String(data: data, encoding: .utf8) else {
            throw NinebotEnc2Error.message("未找到旧版 LingboDashBoard 保存的九号凭证")
        }
        if let cred = try? JSONDecoder().decode(NinebotCredential.self, from: data), cred.isValid {
            try saveNinebotCredential(cred)
            return cred
        }
        return try importNinebotCredentialJSON(raw)
    }

    private func readLegacyKeychainString(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - #if DEBUG Isolated Raw Hex Probe

    #if DEBUG
    private struct DebugRawCommandGuardPolicy: CommandGuardPolicy {
        let policyID = "guard.debug_raw_probe"
        func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
            _ = frame
            _ = permission
            return .allowed
        }
    }

    func startDebugProbeSession() async throws {
        guard let profile = profileStore.activeProfile,
              profile.vehiclePluginID == NinebotTelemetrySession.pluginID else {
            throw NinebotEnc2Error.message("请先选择并启用九号车机车辆")
        }
        let cfg = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
        let targetID: UUID? = cfg.boundPeripheralID
            ?? loadActiveNinebotCredential().flatMap { UUID(uuidString: $0.peripheralUUID) }
            ?? garageVM.allDiscoveredPeripherals.first(where: { NinebotTelemetrySession().matchConfidence(for: $0) > 0 })?.id
        guard let targetID else {
            throw NinebotEnc2Error.message("未找到绑定的九号蓝牙设备，请先在「车机」扫描或绑定")
        }

        // Release operational/pairing sessions before opening DEBUG probe on .vehicleHead
        vehicleHead?.stop()
        releaseNinebotPairingSession(restartOperational: false)
        stopDebugProbeSession(restartOperational: false)
        debugProbeInFlight = true
        let expectedEpoch = debugProbeEpoch
        defer {
            if debugProbeEpoch == expectedEpoch {
                debugProbeInFlight = false
            }
        }
        try? await Task.sleep(nanoseconds: 120_000_000)

        guard debugProbeEpoch == expectedEpoch else {
            return
        }

        let probe = NinebotDebugProbe()
        probe.rawCaptureEnabled = garageVM.debugRawCaptureEnabled
        let linkProfile = NinebotTelemetrySession().linkProfile
        var session: (any BLELinkSessionProtocol)?
        var acquiredLease = false
        do {
            let opened = try radioBroker.openSession(
                slot: .vehicleHead,
                profile: linkProfile,
                permission: .explicitUserPairing,
                guardPolicy: DebugRawCommandGuardPolicy()
            )
            session = opened
            guard radioBroker.acquireLease(peripheralID: targetID, for: .vehicleHead) else {
                throw NinebotEnc2Error.message("无法获取 .vehicleHead 蓝牙租约")
            }
            acquiredLease = true
            debugProbe = probe
            debugLinkSession = opened
            debugProbeTargetID = targetID
            opened.onValueReceived = { _, data in
                probe.appendRawRX(data)
            }
            try await opened.connect(peripheralID: targetID)
            guard debugProbeEpoch == expectedEpoch else {
                return
            }
            garageVM.updateDebugProbeState(connected: true, rawRXHex: probe.rawRXHex)
        } catch {
            if debugProbeEpoch == expectedEpoch {
                session?.onValueReceived = nil
                session?.disconnect()
                if acquiredLease {
                    radioBroker.releaseLease(peripheralID: targetID, for: .vehicleHead)
                }
                debugLinkSession = nil
                debugProbe = nil
                debugProbeTargetID = nil
                garageVM.updateDebugProbeState(connected: false, rawRXHex: "")
                restartVehicleHeadIfNeeded()
            }
            throw error
        }
    }

    func stopDebugProbeSession(restartOperational: Bool = true) {
        let wasActive = (debugLinkSession != nil) || (debugProbeTargetID != nil) || garageVM.debugProbeConnected || debugProbeInFlight
        debugProbeEpoch &+= 1
        debugProbeInFlight = false
        let pid = debugLinkSession?.connectedPeripheralID ?? debugProbeTargetID
        debugLinkSession?.onValueReceived = nil
        debugLinkSession?.disconnect()
        debugLinkSession = nil
        debugProbeTargetID = nil
        if let pid {
            radioBroker.releaseLease(peripheralID: pid, for: .vehicleHead)
        }
        debugProbe = nil
        garageVM.updateDebugProbeState(connected: false, rawRXHex: "")
        if restartOperational && wasActive {
            restartVehicleHeadIfNeeded()
        }
    }

    func setDebugRawCaptureEnabled(_ enabled: Bool) {
        debugProbe?.rawCaptureEnabled = enabled
    }

    func sendDebugRawHex(_ hex: String, characteristicUUID: String) throws {
        guard let probe = debugProbe, let session = debugLinkSession else {
            throw NinebotEnc2Error.message("DEBUG 探针通道未连接")
        }
        try probe.sendRawHex(hex, targetCharacteristicUUID: characteristicUUID, session: session, logger: logger)
    }

    func clearDebugRawBuffer() {
        debugProbe?.clearRawBuffer()
        garageVM.updateDebugProbeState(connected: garageVM.debugProbeConnected, rawRXHex: "")
    }
    #endif

    // MARK: - Calibration

    func startGPSCalibration() {
        calibrationVM.setLastGPSResult(nil)
        if controllerClient?.state.isConnected != true {
            controllerClient?.start()
        }
        locationMotion.start()
        if preferences.keepAliveEnabled {
            _ = keepAlive.start()
        }
        UIApplication.shared.isIdleTimerDisabled = true
        gpsCalibrator.startRecording()
        calibrationVM.refreshCalibrators(gpsCalibrator: gpsCalibrator, manualCalibrator: manualCalibrator)
        updateTickLoopCadence()
        let c = profileStore.activeProfile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
        logger.log(String(format: "开始 GPS 速度校准（当前等效 C = %.4f m）", c), category: "CAL")
    }

    @discardableResult
    func stopGPSCalibration() -> GPSSpeedCalibrator.Result? {
        let c = profileStore.activeProfile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
        let result = gpsCalibrator.stopAndAnalyze(currentCircumferenceMeters: c)
        calibrationVM.setLastGPSResult(result)
        calibrationVM.refreshCalibrators(gpsCalibrator: gpsCalibrator, manualCalibrator: manualCalibrator)
        if !needsBackgroundKeepAlive {
            keepAlive.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        updateTickLoopCadence()
        if let r = result {
            logger.log(
                String(
                    format: "GPS 校准完成：%@ | 推荐 C=%.4fm（原 %.4fm, %+.1f%%）| 有效点=%d | R²=%.3f",
                    r.confidence.rawValue, r.recommendedCircumferenceM, r.previousCircumferenceM,
                    r.changePercent, r.steadySampleCount, r.rSquared
                ),
                category: "CAL"
            )
        } else {
            logger.log("GPS 校准结束：稳态有效样本不足（少于 5 个）", category: "CAL")
        }
        return result
    }

    func applyGPSCalibrationResult(_ result: GPSSpeedCalibrator.Result) {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        let ts = fmt.string(from: Date())
        let summary = String(format: "GPS 校准 (%@ · %@ · %d点 · R²=%.2f)", ts, result.confidence.rawValue, result.steadySampleCount, result.rSquared)
        updateActiveVehicleCircumference(result.recommendedCircumferenceM, summary: summary)
        sessionVM.bannerNotice = String(format: "已应用 GPS 校准系数 C = %.4f m（%+.1f%%）", result.recommendedCircumferenceM, result.changePercent)
    }

    func exportGPSSamplesCSV() -> String {
        gpsCalibrator.exportSamplesCSV()
    }

    func startManual100mCalibration() {
        if controllerClient?.state.isConnected != true {
            controllerClient?.start()
        }
        if preferences.keepAliveEnabled {
            _ = keepAlive.start()
        }
        manualCalibrator.startRecording()
        calibrationVM.refreshCalibrators(gpsCalibrator: gpsCalibrator, manualCalibrator: manualCalibrator)
        updateTickLoopCadence()
    }

    func stopManual100mCalibration(knownDistanceMeters: Double) -> CircumferenceCalibrator.CalibrationResult? {
        let res = manualCalibrator.stopRecording(knownDistanceMeters: knownDistanceMeters)
        calibrationVM.refreshCalibrators(gpsCalibrator: gpsCalibrator, manualCalibrator: manualCalibrator)
        if !needsBackgroundKeepAlive {
            keepAlive.stop()
        }
        updateTickLoopCadence()
        return res
    }

    func applyManual100mCalibration(_ result: CircumferenceCalibrator.CalibrationResult) {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        let ts = fmt.string(from: Date())
        let summary = String(format: "100m 标定 (%@ · D=%.0fm · R=%.1f转)", ts, result.knownDistanceMeters, result.totalRevolutions)
        updateActiveVehicleCircumference(result.computedCircumferenceMeters, summary: summary)
        sessionVM.bannerNotice = String(format: "已应用 100m 实测周长 C = %.4f m", result.computedCircumferenceMeters)
    }

    func updateActiveVehicleCircumference(_ value: Double, summary: String? = nil) {
        guard var profile = profileStore.activeProfile else { return }
        let clamped = max(0.20, min(3.50, value))
        if abs(profile.calibration.circumferenceMeters - clamped) > 0.0001 {
            profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        }
        profile.calibration.circumferenceMeters = clamped
        if let summary {
            profile.calibration.lastCalibrationSummary = summary
        } else {
            profile.calibration.lastCalibrationSummary = String(format: "手动微调 (%.4f m)", clamped)
        }
        saveProfile(profile, activate: false)
        logger.log(String(format: "车辆[%@] 等效周长 C 更新为 %.4f m", profile.name, clamped), category: "CFG")
    }

    func restoreActiveVehiclePreviousCircumference() {
        guard var profile = profileStore.activeProfile else { return }
        let prev = profile.calibration.previousCircumferenceMeters
        profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        profile.calibration.circumferenceMeters = prev
        profile.calibration.lastCalibrationSummary = String(format: "已恢复上次系数 (%.4f m)", prev)
        saveProfile(profile, activate: false)
        sessionVM.bannerNotice = String(format: "已恢复上次系数 C = %.4f m", prev)
    }

    // MARK: - Navigation & Weather

    private func refreshAmapKeyStatus() {
        switch amapClient.loadSavedKeyResult() {
        case .loaded(let key) where !key.isEmpty:
            cachedAmapKey = key
            logger.registerSecret(key)
            let masked = key.count >= 8 ? "\(key.prefix(4))••••\(key.suffix(4))" : "••••"
            navigationVM.updateAmapKeyStatus(configured: true, masked: masked)
        default:
            cachedAmapKey = nil
            navigationVM.updateAmapKeyStatus(configured: false, masked: "")
        }
    }

    func saveAndValidateAmapKey(_ key: String) async throws -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = try await amapClient.validateKey(trimmed)
        try amapClient.saveAPIKey(trimmed)
        logger.registerSecret(trimmed)
        refreshAmapKeyStatus()
        return msg
    }

    func clearAmapKey() {
        try? amapClient.clearAPIKey()
        refreshAmapKeyStatus()
    }

    func searchNavigationPOI(query: String) async throws -> [NavigationPOI] {
        let origin = latestCoordinate ?? NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        return try await amapClient.searchPOI(query: query, around: origin, key: nil)
    }

    func startNavigation(to poi: NavigationPOI) async throws {
        preferences.addRecentDestination(poi)
        let origin = latestCoordinate ?? NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        try await navigationEngine.startNavigation(
            originWGS84: origin,
            destination: poi,
            mode: preferences.navTravelMode,
            simpleMode: preferences.navSimpleMode,
            key: nil
        )
        selectTheme("navhud")
    }

    func stopNavigation() {
        navigationEngine.stopNavigation()
    }

    func setNavSimpleMode(_ simple: Bool) {
        preferences.navSimpleMode = simple
    }

    func setNavTravelMode(_ mode: NavigationTravelMode) {
        preferences.navTravelMode = mode
    }

    func setWeatherAlertEnabled(_ enabled: Bool) {
        preferences.weatherAlertEnabled = enabled
    }

    // MARK: - History & Per-Vehicle Energy Learning

    func currentLiveTripPreview() -> (record: RideSessionRecord, detail: RideDetailLog)? {
        guard !preferences.demoModeEnabled else { return nil }
        let c = profileStore.activeProfile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
        return tripRecorder.buildCurrentTripSnapshotDetail(circumferenceMeters: c, profile: profileStore.activeProfile)
    }

    func loadRideDetail(for rideID: UUID) -> RideDetailLog? {
        historyStore.loadDetail(for: rideID)
    }

    func deleteRideRecord(id: UUID) {
        historyStore.delete(id: id)
    }

    func exportHistoryCSV(records: [RideSessionRecord]) -> String {
        historyStore.exportCSV(records: records) { [weak self] profileID in
            self?.profileStore.profile(for: profileID)?.name
        }
    }

    func importLegacyHistoryJSON(data: Data, assignProfileID: UUID?) throws -> Int {
        let fallbackName = assignProfileID.flatMap { profileStore.profile(for: $0)?.name } ?? "历史车辆"
        return try historyStore.importLegacyJSON(
            data: data,
            fallbackVehicleName: fallbackName,
            assignProfileID: assignProfileID
        )
    }

    func legacyHistoryFileURL() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let url = docs.appendingPathComponent("lingbo_ride_history.json")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func importLegacyHistoryFromDocuments(assignProfileID: UUID?) throws -> Int {
        guard let url = legacyHistoryFileURL() else { return 0 }
        let data = try Data(contentsOf: url)
        return try importLegacyHistoryJSON(data: data, assignProfileID: assignProfileID)
    }

    private func refreshLearnedWhPerKmForActiveProfile() {
        guard var profile = profileStore.activeProfile, profile.batteryPack.autoLearnWhPerKm else { return }
        if let learned = RideHistoryStore.computeLearnedWhPerKm(
            from: historyStore.records,
            forProfileID: profile.id,
            fallbackPrior: profile.batteryPack.baseWhPerKm
        ) {
            let summary = String(
                format: "已根据本车近 %d 趟有效骑行（共 %.1f km）自动学习：%.1f Wh/km",
                learned.sampleCount, learned.totalDistanceKm, learned.whPerKm
            )
            if abs(profile.batteryPack.baseWhPerKm - learned.whPerKm) >= 0.05 || profile.batteryPack.learnedWhPerKmSummary != summary {
                profile.batteryPack.baseWhPerKm = learned.whPerKm
                profile.batteryPack.learnedWhPerKmSummary = summary
                profileStore.update(profile)
            }
        } else {
            let defaultSummary = "本车尚无 ≥1 km 实测功率行程，暂用参考 \(Int(profile.batteryPack.baseWhPerKm.rounded())) Wh/km"
            if profile.batteryPack.learnedWhPerKmSummary != defaultSummary {
                profile.batteryPack.learnedWhPerKmSummary = defaultSummary
                profileStore.update(profile)
            }
        }
    }
}
