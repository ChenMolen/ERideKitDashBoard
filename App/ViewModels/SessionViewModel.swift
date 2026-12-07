import CoreGraphics
import ERideCore
import ERideDomain
import ERideRendering
import Foundation

/// 会话生命周期、五态自动骑行、投屏与手动行程控制、全局偏好 ViewModel。
@MainActor
final class SessionViewModel: ObservableObject {
    @Published private(set) var autoRidePhase: AutoRideSessionController.Phase = .idle
    @Published private(set) var autoRideStatusText: String = ""
    @Published private(set) var manualRideActive: Bool = false
    @Published private(set) var autoRideProjectionSuppressed: Bool = false

    @Published private(set) var isStreamingRunning: Bool = false
    @Published private(set) var dashboardConnected: Bool = false
    @Published private(set) var portConflictDetected: Bool = false
    @Published private(set) var dashboardReachableHint: Bool = false
    @Published private(set) var displayWakeState: DisplayWakeState = .disabled

    @Published private(set) var hasDisplayPlugin: Bool = false
    @Published private(set) var hasVehicleWakeCapability: Bool = false
    @Published private(set) var hasEligibleHardwarePowerSource: Bool = false

    @Published private(set) var selectedThemeID: String = ThemeRegistry.defaultThemeID
    @Published private(set) var appearanceMode: AppAppearanceMode = .system
    @Published private(set) var demoModeEnabled: Bool = false
    @Published private(set) var keepoutDebugOverlay: Bool = false
    @Published private(set) var keepAliveEnabled: Bool = true
    @Published private(set) var gpsFallbackEnabled: Bool = true
    @Published private(set) var archiveNotificationEnabled: Bool = true
    @Published private(set) var httpPreviewEnabled: Bool = false
    @Published private(set) var httpPreviewPort: UInt16 = 8080
    @Published private(set) var httpBoundPort: UInt16 = 0
    @Published private(set) var httpSessionToken: String = ""
    @Published private(set) var preferredLocalIP: String?
    @Published var bannerNotice: String?

    weak var container: AppContainer?

    var selectedThemeDescriptor: ThemeDescriptor {
        ThemeRegistry.resolvedDescriptor(forID: selectedThemeID)
    }

    var httpPreviewURLString: String? {
        guard httpPreviewEnabled, httpBoundPort > 0, let ip = preferredLocalIP else { return nil }
        return "http://\(ip):\(httpBoundPort)"
    }

    func syncPreferences(_ prefs: AppPreferencesStore.Snapshot) {
        let canonical = ThemeRegistry.canonicalID(prefs.selectedThemeID)
        if selectedThemeID != canonical { selectedThemeID = canonical }
        if appearanceMode != prefs.appearanceMode { appearanceMode = prefs.appearanceMode }
        if demoModeEnabled != prefs.demoModeEnabled { demoModeEnabled = prefs.demoModeEnabled }
        if keepoutDebugOverlay != prefs.keepoutDebugOverlay { keepoutDebugOverlay = prefs.keepoutDebugOverlay }
        if keepAliveEnabled != prefs.keepAliveEnabled { keepAliveEnabled = prefs.keepAliveEnabled }
        if gpsFallbackEnabled != prefs.gpsFallbackEnabled { gpsFallbackEnabled = prefs.gpsFallbackEnabled }
        if archiveNotificationEnabled != prefs.archiveNotificationEnabled { archiveNotificationEnabled = prefs.archiveNotificationEnabled }
        if httpPreviewEnabled != prefs.httpPreviewEnabled { httpPreviewEnabled = prefs.httpPreviewEnabled }
        if httpPreviewPort != prefs.httpPreviewPort { httpPreviewPort = prefs.httpPreviewPort }
    }

    func syncAutoRide(
        phase: AutoRideSessionController.Phase,
        statusText: String,
        manualRideActive: Bool,
        projectionSuppressed: Bool
    ) {
        if autoRidePhase != phase { autoRidePhase = phase }
        if autoRideStatusText != statusText { autoRideStatusText = statusText }
        if self.manualRideActive != manualRideActive { self.manualRideActive = manualRideActive }
        if autoRideProjectionSuppressed != projectionSuppressed { autoRideProjectionSuppressed = projectionSuppressed }
    }

    func syncProfileCapabilities(
        hasDisplay: Bool,
        hasWake: Bool,
        hasPowerSource: Bool
    ) {
        if hasDisplayPlugin != hasDisplay { hasDisplayPlugin = hasDisplay }
        if hasVehicleWakeCapability != hasWake { hasVehicleWakeCapability = hasWake }
        if hasEligibleHardwarePowerSource != hasPowerSource { hasEligibleHardwarePowerSource = hasPowerSource }
    }

    func syncDisplayStats(_ stats: DisplayStats) {
        if isStreamingRunning != stats.isRunning { isStreamingRunning = stats.isRunning }
        if dashboardConnected != stats.dashboardConnected { dashboardConnected = stats.dashboardConnected }
        if portConflictDetected != stats.portConflictDetected { portConflictDetected = stats.portConflictDetected }
    }

    func updateDashboardReachableHint(_ reachable: Bool) {
        if dashboardReachableHint != reachable { dashboardReachableHint = reachable }
    }

    func updateDisplayWakeState(_ state: DisplayWakeState) {
        if displayWakeState != state { displayWakeState = state }
    }

    func updateNetworkLocalIP(_ ip: String?) {
        if preferredLocalIP != ip { preferredLocalIP = ip }
    }

    func updateHTTPServerStatus(boundPort: UInt16, token: String) {
        if httpBoundPort != boundPort { httpBoundPort = boundPort }
        if httpSessionToken != token { httpSessionToken = token }
    }

    // MARK: - Actions

    func toggleStreaming(allowReusePort: Bool = false) {
        container?.toggleStreaming(allowReusePort: allowReusePort)
    }

    func toggleManualRide() {
        container?.toggleManualRide()
    }

    func archiveRideNow() {
        container?.archiveRideNow()
    }

    func cancelPendingAutoArchive() {
        container?.cancelPendingAutoArchive()
    }

    func wakeDisplay(forceIfAuthenticated: Bool = true) {
        container?.requestManualDisplayWake(forceIfAuthenticated: forceIfAuthenticated)
    }

    func stopDisplayWake() {
        container?.requestManualDisplaySleep()
    }

    func selectTheme(_ themeID: String) {
        container?.selectTheme(themeID)
    }

    func cycleTheme(step: Int) {
        container?.cycleTheme(step: step)
    }

    func setDemoMode(_ enabled: Bool) {
        container?.setDemoMode(enabled)
    }

    func setKeepoutDebug(_ enabled: Bool) {
        container?.setKeepoutDebug(enabled)
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        container?.setAppearanceMode(mode)
    }

    func setKeepAliveEnabled(_ enabled: Bool) {
        container?.setKeepAliveEnabled(enabled)
    }

    func setGPSFallbackEnabled(_ enabled: Bool) {
        container?.setGPSFallbackEnabled(enabled)
    }

    func setArchiveNotificationEnabled(_ enabled: Bool) {
        container?.setArchiveNotificationEnabled(enabled)
    }

    func setHTTPPreviewEnabled(_ enabled: Bool) {
        container?.setHTTPPreviewEnabled(enabled)
    }

    func setHTTPPreviewPort(_ port: UInt16) {
        container?.setHTTPPreviewPort(port)
    }

    func calibrateIMUZero() {
        container?.calibrateIMUZero()
    }

    func requestAlwaysLocation() {
        container?.requestAlwaysLocation()
    }

    func setDashboardTabSelected(_ selected: Bool) {
        container?.setDashboardTabSelected(selected)
    }

    func setFullscreenPreviewVisible(_ visible: Bool) {
        container?.setFullscreenPreviewVisible(visible)
    }

    func renderAllThumbnailsAsync(completion: @escaping @MainActor (String, CGImage) -> Void) {
        container?.renderAllThumbnailsAsync(completion: completion)
    }
}
