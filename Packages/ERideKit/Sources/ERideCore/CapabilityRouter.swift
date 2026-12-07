import Foundation
import ERideDomain

/// Unified plugin capability router dispatching display wake/sleep, native overlay appearance,
/// field ownership yield notifications, and auto-discovered vehicle geometry parameters.
public final class CapabilityRouter: @unchecked Sendable {
    public let wakeCoordinator: DisplayWakeCoordinator

    public var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)? {
        get { lock.withLock { _onDisplayWakeStateChanged } }
        set { lock.withLock { _onDisplayWakeStateChanged = newValue } }
    }

    public var onVehicleExitedDisplay: (@Sendable () -> Void)? {
        get { lock.withLock { _onVehicleExitedDisplay } }
        set { lock.withLock { _onVehicleExitedDisplay = newValue } }
    }

    public var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? {
        get { lock.withLock { _onAutoParamsDiscovered } }
        set { lock.withLock { _onAutoParamsDiscovered = newValue } }
    }

    private let lock = NSLock()
    private var displayWake: (any DisplayWakeCapability)?
    private var nativeOverlayAppearances: [any NativeOverlayAppearanceCapability] = []
    private var fieldYieldSubscribers: [any FieldYieldSubscriber] = []
    private var autoParamSyncSources: [any AutoParamSyncCapability] = []
    private var lastNotifiedOwnership: FieldOwnershipMap?
    private var lastOverlayLight: Bool?

    private var _onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)?
    private var _onVehicleExitedDisplay: (@Sendable () -> Void)?
    private var _onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    public init(wakeCoordinator: DisplayWakeCoordinator = DisplayWakeCoordinator()) {
        self.wakeCoordinator = wakeCoordinator
    }

    public func register(plugins: [Any]) {
        unregisterAll()

        var newDisplayWake: (any DisplayWakeCapability)?
        var newAppearances: [any NativeOverlayAppearanceCapability] = []
        var newYieldSubscribers: [any FieldYieldSubscriber] = []
        var newAutoParamSources: [any AutoParamSyncCapability] = []

        for plugin in plugins {
            if let wake = plugin as? any DisplayWakeCapability, newDisplayWake == nil {
                newDisplayWake = wake
            }
            if let appearance = plugin as? any NativeOverlayAppearanceCapability {
                newAppearances.append(appearance)
            }
            if let yieldSub = plugin as? any FieldYieldSubscriber {
                newYieldSubscribers.append(yieldSub)
            }
            if let paramSource = plugin as? any AutoParamSyncCapability {
                newAutoParamSources.append(paramSource)
            }
        }

        lock.withLock {
            displayWake = newDisplayWake
            nativeOverlayAppearances = newAppearances
            fieldYieldSubscribers = newYieldSubscribers
            autoParamSyncSources = newAutoParamSources
            lastNotifiedOwnership = nil
            lastOverlayLight = nil
        }

        if let newDisplayWake {
            newDisplayWake.onDisplayWakeStateChanged = { [weak self] state in
                guard let self else { return }
                if case .exitedByVehicle = state {
                    self.wakeCoordinator.noteVehicleExitedDisplay()
                }
                let callback = self.lock.withLock { self._onDisplayWakeStateChanged }
                callback?(state)
            }
            newDisplayWake.onVehicleExitedDisplay = { [weak self] in
                guard let self else { return }
                self.wakeCoordinator.noteVehicleExitedDisplay()
                let callback = self.lock.withLock { self._onVehicleExitedDisplay }
                callback?()
            }
        }

        for source in newAutoParamSources {
            source.onAutoParamsDiscovered = { [weak self] params in
                guard let self else { return }
                let callback = self.lock.withLock { self._onAutoParamsDiscovered }
                callback?(params)
            }
        }
    }

    public func unregisterAll() {
        let (oldWake, oldParamSources) = lock.withLock {
            let wake = displayWake
            let params = autoParamSyncSources
            displayWake = nil
            nativeOverlayAppearances.removeAll()
            fieldYieldSubscribers.removeAll()
            autoParamSyncSources.removeAll()
            lastNotifiedOwnership = nil
            lastOverlayLight = nil
            return (wake, params)
        }
        oldWake?.onDisplayWakeStateChanged = nil
        oldWake?.onVehicleExitedDisplay = nil
        for source in oldParamSources {
            source.onAutoParamsDiscovered = nil
        }
    }

    public var isDisplayWakeEnabled: Bool {
        let cap = lock.withLock { displayWake }
        return cap?.isDisplayWakeEnabled ?? false
    }

    public var currentDisplayWakeState: DisplayWakeState {
        let cap = lock.withLock { displayWake }
        return cap?.displayWakeState ?? .disabled
    }

    @discardableResult
    public func requestDisplayWake(
        modeID: String?,
        reason: DisplayWakeTriggerReason,
        nowUptime: TimeInterval,
        forceIfAuthenticated: Bool = false
    ) -> Bool {
        let cap = lock.withLock { displayWake }
        return wakeCoordinator.requestWakeIfEligible(
            capability: cap,
            modeID: modeID,
            reason: reason,
            nowUptime: nowUptime,
            forceIfAuthenticated: forceIfAuthenticated
        )
    }

    public func requestDisplaySleep() {
        let cap = lock.withLock { displayWake }
        wakeCoordinator.requestSleep(capability: cap)
    }

    public func syncOverlayAppearance(isLight: Bool) {
        let targets: [any NativeOverlayAppearanceCapability] = lock.withLock {
            guard lastOverlayLight != isLight else { return [] }
            lastOverlayLight = isLight
            return nativeOverlayAppearances
        }
        for target in targets {
            target.setNativeOverlayLightAppearance(isLight)
        }
    }

    public func notifyFieldOwnership(_ ownership: FieldOwnershipMap) {
        let subscribers: [any FieldYieldSubscriber] = lock.withLock {
            guard lastNotifiedOwnership != ownership else { return [] }
            lastNotifiedOwnership = ownership
            return fieldYieldSubscribers
        }
        for sub in subscribers {
            sub.fieldOwnershipDidChange(ownership)
        }
    }
}
