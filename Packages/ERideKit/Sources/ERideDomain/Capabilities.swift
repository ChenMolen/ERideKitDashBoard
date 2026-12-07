import Foundation

/// Lifecycle state of an accessory display wake capability.
public enum DisplayWakeState: Equatable, Sendable {
    case disabled
    case standby
    case waking(modeID: String)
    case active(modeID: String, rttMs: Double?)
    case exitedByVehicle
    case failed(String)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var isActiveOrWaking: Bool {
        switch self {
        case .active, .waking:
            return true
        case .disabled, .standby, .exitedByVehicle, .failed:
            return false
        }
    }
}

/// Optional capability exposed by a vehicle head plugin that can wake/sleep an onboard display.
public protocol DisplayWakeCapability: AnyObject, Sendable {
    var isDisplayWakeEnabled: Bool { get }
    var displayWakeState: DisplayWakeState { get }
    var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)? { get set }
    var onVehicleExitedDisplay: (@Sendable () -> Void)? { get set }

    func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool)
    func requestDisplaySleep()
}

/// Optional capability for plugins that can synchronize vehicle native overlay light/dark appearance.
public protocol NativeOverlayAppearanceCapability: AnyObject, Sendable {
    func setNativeOverlayLightAppearance(_ isLight: Bool)
}

/// Optional capability for plugins that adjust internal behavior when field ownership shifts.
public protocol FieldYieldSubscriber: AnyObject, Sendable {
    func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap)
}

/// Hardware parameters automatically discovered from a controller or vehicle head plugin.
public struct AutoSyncedVehicleParams: Equatable, Sendable {
    public var pluginID: String
    public var polePairs: Int?
    public var wheelDiameterInches: Double?
    public var gearRatio: Double?
    public var suggestedCircumferenceMeters: Double?
    public var controllerModelName: String?

    public init(
        pluginID: String,
        polePairs: Int? = nil,
        wheelDiameterInches: Double? = nil,
        gearRatio: Double? = nil,
        suggestedCircumferenceMeters: Double? = nil,
        controllerModelName: String? = nil
    ) {
        self.pluginID = pluginID
        self.polePairs = polePairs
        self.wheelDiameterInches = wheelDiameterInches
        self.gearRatio = gearRatio
        self.suggestedCircumferenceMeters = suggestedCircumferenceMeters
        self.controllerModelName = controllerModelName
    }
}

/// Optional capability for controller plugins that emit discovered hardware geometry parameters.
public protocol AutoParamSyncCapability: AnyObject, Sendable {
    var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? { get set }
}
