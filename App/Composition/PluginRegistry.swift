import ERideCore
import ERideDomain
import ERideRendering
import Foundation
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import PluginBatteryJKBMS
import PluginControllerFarDriver
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginDisplayOpenCast
import PluginDisplayZeeho
import PluginVehicleM365
import PluginVehicleNinebot
import PluginVehicleOpenCAN

/// Central plugin registry, preset builder, and dynamic 4D hardware factory.
enum PluginRegistry {
    struct DisplayRuntimeSettings: Equatable, Sendable {
        var pluginID: String
        var screenProfile: DashScreenProfile
        var configuredScreenProfile: DashScreenProfile?
        var targetFPS: Int
        var idleFrameGateEnabled: Bool
        var allowReusePort: Bool
        var targetIPOverride: String?
        var pluginConfigData: Data?
    }
    enum QuickPreset: String, CaseIterable, Identifiable {
        case ninebotLingbo = "ninebot_lingbo"
        case ninebotStock = "ninebot_stock"
        case phoneOnly = "phone_only"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ninebotLingbo: return "九号 + 凌博"
            case .ninebotStock: return "九号原厂整车"
            case .phoneOnly: return "纯手机传感"
            }
        }

        var subtitle: String {
            switch self {
            case .ninebotLingbo: return "九号车机 + 九号仪表投屏 + 凌博 FOC 控制器"
            case .ninebotStock: return "九号车机 + 九号仪表投屏（原厂电控）"
            case .phoneOnly: return "无外接蓝牙硬件，纯 GPS + 手机惯导记录"
            }
        }
    }

    static let allDescriptors: [PluginSettingsDescriptor] = [
        NinebotTelemetrySession.settingsDescriptor,
        M365VehicleHeadPlugin.settingsDescriptor,
        OpenCANVehicleHeadPlugin.settingsDescriptor,
        NinebotDisplayPlugin.settingsDescriptor,
        ZeehoDisplayPlugin.settingsDescriptor,
        OpenCastDisplayPlugin.settingsDescriptor,
        LingboControllerDriver.settingsDescriptor,
        FarDriverControllerDriver.settingsDescriptor,
        JKBMSDriver.settingsDescriptor,
        ANTBMSDriver.settingsDescriptor,
        DalyBMSDriver.settingsDescriptor
    ]

    static func descriptors(for slot: PluginSlotKind) -> [PluginSettingsDescriptor] {
        let filtered = allDescriptors.filter { $0.slotKind == slot }
        guard slot == .vehicleHead else { return filtered }
        return filtered.sorted { lhs, rhs in
            let rank: (String) -> Int = { pluginID in
                switch pluginID {
                case NinebotTelemetrySession.pluginID: return 0
                case M365VehicleHeadPlugin.pluginID: return 1
                case OpenCANVehicleHeadPlugin.pluginID: return 2
                default: return 1
                }
            }
            return rank(lhs.pluginID) < rank(rhs.pluginID)
        }
    }

    static func descriptor(for pluginID: String?) -> PluginSettingsDescriptor? {
        guard let pluginID else { return nil }
        return allDescriptors.first { $0.pluginID == pluginID }
    }

    static func makePresetProfile(_ preset: QuickPreset, customName: String? = nil) -> VehicleProfile {
        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch preset {
        case .ninebotLingbo:
            var configs: [String: Data] = [:]
            if let d = NinebotVehicleConfig().encodedData() {
                configs[NinebotTelemetrySession.pluginID] = d
            }
            if let d = NinebotDisplayConfig().encodedData() {
                configs[NinebotDisplayPlugin.pluginID] = d
            }
            if let d = LingboVehicleConfig().encodedData() {
                configs[LingboControllerDriver.pluginID] = d
            }
            return VehicleProfile.template(
                name: trimmedName.isEmpty ? "九号 + 凌博改装车" : trimmedName,
                vehiclePluginID: NinebotTelemetrySession.pluginID,
                displayPluginID: NinebotDisplayPlugin.pluginID,
                controllerPluginID: LingboControllerDriver.pluginID,
                batteryPluginID: nil,
                batteryPack: BatteryPackSpec(
                    platform: .auto,
                    chemistry: .ncm,
                    capacityAh: 30,
                    baseWhPerKm: 28,
                    autoLearnWhPerKm: true,
                    batteryPercentSourcePreference: .automatic
                ),
                fieldAuthority: FieldAuthorityPolicy(
                    speedPriority: [.controller, .vehicleHead, .phoneSensor],
                    powerPriority: [.controller, .vehicleHead, .batteryBMS],
                    batteryPercentPriority: [.batteryBMS, .vehicleHead, .controller],
                    batteryVoltagePriority: [.batteryBMS, .controller, .vehicleHead],
                    rangePriority: [.controller, .vehicleHead, .batteryBMS],
                    tempPriority: [.controller, .batteryBMS, .vehicleHead],
                    tirePressurePriority: [.vehicleHead, .controller],
                    allowVoltageEstimatedSOCFallback: true
                ),
                autoRide: AutoRidePolicy(
                    enabled: true,
                    autoStartProjectionOnPowerOn: true,
                    autoArchiveOnPowerOff: true
                ),
                pluginConfigs: configs
            )

        case .ninebotStock:
            var configs: [String: Data] = [:]
            if let d = NinebotVehicleConfig().encodedData() {
                configs[NinebotTelemetrySession.pluginID] = d
            }
            if let d = NinebotDisplayConfig().encodedData() {
                configs[NinebotDisplayPlugin.pluginID] = d
            }
            return VehicleProfile.template(
                name: trimmedName.isEmpty ? "九号原厂车" : trimmedName,
                vehiclePluginID: NinebotTelemetrySession.pluginID,
                displayPluginID: NinebotDisplayPlugin.pluginID,
                controllerPluginID: nil,
                batteryPluginID: nil,
                batteryPack: BatteryPackSpec(
                    platform: .auto,
                    chemistry: .ncm,
                    capacityAh: 30,
                    baseWhPerKm: 28,
                    autoLearnWhPerKm: true,
                    batteryPercentSourcePreference: .preferVehicleOrBMS
                ),
                fieldAuthority: FieldAuthorityPolicy(
                    speedPriority: [.vehicleHead, .phoneSensor],
                    powerPriority: [.vehicleHead, .batteryBMS],
                    batteryPercentPriority: [.vehicleHead, .batteryBMS],
                    batteryVoltagePriority: [.vehicleHead, .batteryBMS],
                    rangePriority: [.vehicleHead, .batteryBMS],
                    tempPriority: [.vehicleHead, .batteryBMS],
                    tirePressurePriority: [.vehicleHead],
                    allowVoltageEstimatedSOCFallback: true
                ),
                autoRide: AutoRidePolicy(
                    enabled: true,
                    autoStartProjectionOnPowerOn: true,
                    autoArchiveOnPowerOff: true
                ),
                pluginConfigs: configs
            )

        case .phoneOnly:
            return VehicleProfile.phoneOnlyPreset(
                name: trimmedName.isEmpty ? "纯手机传感骑行" : trimmedName
            )
        }
    }

    static func makeVehicleHead(for profile: VehicleProfile) -> (any VehicleHeadPlugin)? {
        switch profile.vehiclePluginID {
        case NinebotTelemetrySession.pluginID:
            let config = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
            return NinebotTelemetrySession(config: config)
        case M365VehicleHeadPlugin.pluginID:
            let config = M365VehicleConfig.decode(from: profile, pluginID: M365VehicleHeadPlugin.pluginID)
            return M365VehicleHeadPlugin(config: config)
        case OpenCANVehicleHeadPlugin.pluginID:
            let config = OpenCANVehicleConfig.decode(from: profile, pluginID: OpenCANVehicleHeadPlugin.pluginID)
            return OpenCANVehicleHeadPlugin(config: config)
        default:
            return nil
        }
    }

    static func makeDisplayOutput(for profile: VehicleProfile) -> (any DisplayOutputPort)? {
        switch profile.displayPluginID {
        case NinebotDisplayPlugin.pluginID:
            let config = NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
            return NinebotDisplayPlugin(config: config)
        case ZeehoDisplayPlugin.pluginID:
            let config = ZeehoDisplayConfig.decode(from: profile, pluginID: ZeehoDisplayPlugin.pluginID)
            return ZeehoDisplayPlugin(
                config: config,
                profileID: profile.id,
                secretStore: ScopedKeychainStore(),
                logger: AppLogger.shared
            )
        case OpenCastDisplayPlugin.pluginID:
            let config = OpenCastDisplayConfig.decode(from: profile, pluginID: OpenCastDisplayPlugin.pluginID)
            return OpenCastDisplayPlugin(config: config)
        default:
            return nil
        }
    }

    static func makeControllerDriver(for profile: VehicleProfile) -> (any MotorControllerDriver)? {
        switch profile.controllerPluginID {
        case LingboControllerDriver.pluginID:
            let config = LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
            return LingboControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters
            )
        case FarDriverControllerDriver.pluginID:
            let config = FarDriverVehicleConfig.decode(from: profile, pluginID: FarDriverControllerDriver.pluginID)
            return FarDriverControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters
            )
        default:
            return nil
        }
    }

    static func makeBatteryDriver(for profile: VehicleProfile) -> (any SmartBMSDriver)? {
        switch profile.batteryPluginID {
        case JKBMSDriver.pluginID:
            let config = JKBMSConfig.decode(from: profile, pluginID: JKBMSDriver.pluginID)
            return JKBMSDriver(config: config)
        case ANTBMSDriver.pluginID:
            let config = ANTBMSConfig.decode(from: profile, pluginID: ANTBMSDriver.pluginID)
            return ANTBMSDriver(config: config)
        case DalyBMSDriver.pluginID:
            let config = DalyBMSConfig.decode(from: profile, pluginID: DalyBMSDriver.pluginID)
            return DalyBMSDriver(config: config)
        case nil:
            return nil
        default:
            return nil
        }
    }

    static func isBatteryAutoConnectEnabled(for profile: VehicleProfile) -> Bool {
        switch profile.batteryPluginID {
        case JKBMSDriver.pluginID:
            return JKBMSConfig.decode(from: profile, pluginID: JKBMSDriver.pluginID).autoConnect
        case ANTBMSDriver.pluginID:
            return ANTBMSConfig.decode(from: profile, pluginID: ANTBMSDriver.pluginID).autoConnect
        case DalyBMSDriver.pluginID:
            return DalyBMSConfig.decode(from: profile, pluginID: DalyBMSDriver.pluginID).autoConnect
        default:
            return true
        }
    }

    static func defaultLinkProfile(for slot: BLESlotID, profile: VehicleProfile?) -> BLELinkProfile? {
        switch slot {
        case .vehicleHead:
            if let profile, let head = makeVehicleHead(for: profile) {
                return head.linkProfile
            }
            return NinebotTelemetrySession().linkProfile
        case .controller:
            if let profile, let driver = makeControllerDriver(for: profile) {
                return driver.linkProfile
            }
            return LingboControllerDriver().linkProfile
        case .batteryBMS:
            if let profile, let driver = makeBatteryDriver(for: profile) {
                return driver.linkProfile
            }
            return nil
        }
    }

    static func makeSlotMatcher(
        for slot: BLESlotID,
        profile: VehicleProfile?
    ) -> (BLEDiscoveredPeripheral, UUID?) -> Int {
        switch slot {
        case .vehicleHead:
            let head = profile.flatMap { makeVehicleHead(for: $0) } ?? NinebotTelemetrySession()
            return { peripheral, boundID in
                if let boundID, peripheral.id == boundID {
                    return 100
                }
                return head.matchConfidence(for: peripheral)
            }
        case .controller:
            let driver = profile.flatMap { makeControllerDriver(for: $0) } ?? LingboControllerDriver()
            return { peripheral, boundID in
                driver.matchConfidence(for: peripheral, boundPeripheralID: boundID)
            }
        case .batteryBMS:
            guard let profile, let driver = makeBatteryDriver(for: profile) else {
                return { peripheral, boundID in
                    if let boundID, peripheral.id == boundID {
                        return 100
                    }
                    return 0
                }
            }
            return { peripheral, boundID in
                driver.matchConfidence(for: peripheral, boundPeripheralID: boundID)
            }
        }
    }

    static func defaultConfigData(for pluginID: String) -> Data? {
        switch pluginID {
        case NinebotTelemetrySession.pluginID:
            return NinebotVehicleConfig().encodedData()
        case M365VehicleHeadPlugin.pluginID:
            return M365VehicleConfig().encodedData()
        case OpenCANVehicleHeadPlugin.pluginID:
            return OpenCANVehicleConfig().encodedData()
        case NinebotDisplayPlugin.pluginID:
            return NinebotDisplayConfig().encodedData()
        case ZeehoDisplayPlugin.pluginID:
            return ZeehoDisplayConfig().encodedData()
        case OpenCastDisplayPlugin.pluginID:
            return OpenCastDisplayConfig().encodedData()
        case LingboControllerDriver.pluginID:
            return LingboVehicleConfig().encodedData()
        case FarDriverControllerDriver.pluginID:
            return FarDriverVehicleConfig().encodedData()
        case JKBMSDriver.pluginID:
            return JKBMSConfig().encodedData()
        case ANTBMSDriver.pluginID:
            return ANTBMSConfig().encodedData()
        case DalyBMSDriver.pluginID:
            return DalyBMSConfig().encodedData()
        default:
            return nil
        }
    }

    static func resolveDisplaySettings(
        for profile: VehicleProfile,
        display: (any DisplayOutputPort)?,
        previousSettings: DisplayRuntimeSettings? = nil
    ) -> DisplayRuntimeSettings? {
        guard let pluginID = profile.displayPluginID else { return nil }
        if pluginID == NinebotDisplayPlugin.pluginID {
            let cfg = NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: cfg.model.screenProfile,
                configuredScreenProfile: cfg.model.screenProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }
        if pluginID == ZeehoDisplayPlugin.pluginID {
            let decodedCfg = profile.pluginConfigs[pluginID].flatMap {
                try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: $0)
            }
            let cfg = decodedCfg ?? ZeehoDisplayConfig()
            let configuredProfile = cfg.resolvedScreenProfile
            let effectiveScreenProfile: DashScreenProfile = {
                if let zeeho = display as? ZeehoDisplayPlugin,
                   zeeho.hasNegotiatedScreenProfile,
                   zeeho.configuredScreenProfile == configuredProfile {
                    return zeeho.currentScreenProfile
                }
                if let previousSettings,
                   previousSettings.pluginID == pluginID,
                   previousSettings.configuredScreenProfile == configuredProfile,
                   let activeDisplay = display,
                   activeDisplay.currentStats.isRunning {
                    return activeDisplay.currentScreenProfile
                }
                return configuredProfile
            }()
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: effectiveScreenProfile,
                configuredScreenProfile: configuredProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }
        if pluginID == OpenCastDisplayPlugin.pluginID {
            let cfg = OpenCastDisplayConfig.decode(from: profile, pluginID: OpenCastDisplayPlugin.pluginID)
            let resolved = cfg.resolvedScreenProfile
            let screenProfile = (cfg.customScreenProfile == nil && cfg.customWidth == nil && cfg.customHeight == nil)
                ? (DashScreenProfiles.preset(forID: resolved.id) ?? resolved)
                : resolved
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: screenProfile,
                configuredScreenProfile: screenProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }

        let rawData = profile.pluginConfigs[pluginID] ?? defaultConfigData(for: pluginID)
        let dict: [String: Any] = {
            guard let rawData,
                  let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
                return [:]
            }
            return obj
        }()

        let screenProfile: DashScreenProfile = {
            if let profileObj = dict["screenProfile"] as? [String: Any],
               let profileData = try? JSONSerialization.data(withJSONObject: profileObj),
               let decoded = try? JSONDecoder().decode(DashScreenProfile.self, from: profileData) {
                return decoded
            }
            if let profileID = dict["screenProfileID"] as? String,
               let preset = DashScreenProfiles.preset(forID: profileID) {
                return preset
            }
            return display?.currentScreenProfile ?? .standard848x480
        }()

        let fallbackFPS: Int = {
            if case .pushDriven(let fps) = display?.deliveryMode {
                return max(1, min(60, fps))
            }
            return max(1, min(30, screenProfile.maxFps))
        }()

        let targetFPS: Int = {
            if let num = dict["targetFPS"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) != CFBooleanGetTypeID() {
                return max(1, min(60, num.intValue))
            }
            return fallbackFPS
        }()

        let idleFrameGateEnabled: Bool = {
            if let num = dict["idleFrameGateEnabled"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            return true
        }()

        let allowReusePort: Bool = {
            if let num = dict["allowReusePort"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            return false
        }()

        let targetIPOverride: String? = {
            let candidate = (dict["targetIPOverride"] as? String) ?? (dict["targetIP"] as? String)
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  LocalNetworkContext.isValidIPv4(trimmed) else {
                return nil
            }
            return trimmed
        }()

        return DisplayRuntimeSettings(
            pluginID: pluginID,
            screenProfile: screenProfile,
            configuredScreenProfile: screenProfile,
            targetFPS: targetFPS,
            idleFrameGateEnabled: idleFrameGateEnabled,
            allowReusePort: allowReusePort,
            targetIPOverride: targetIPOverride,
            pluginConfigData: rawData
        )
    }

    static func didNonRuntimeDisplayConfigChange(
        from prevSettings: DisplayRuntimeSettings?,
        to nextSettings: DisplayRuntimeSettings
    ) -> Bool {
        guard prevSettings?.pluginConfigData != nextSettings.pluginConfigData else {
            return false
        }
        guard let prevSettings else { return true }
        if nextSettings.pluginID == NinebotDisplayPlugin.pluginID {
            return prevSettings.screenProfile != nextSettings.screenProfile
                || prevSettings.allowReusePort != nextSettings.allowReusePort
                || prevSettings.targetIPOverride != nextSettings.targetIPOverride
        }
        if nextSettings.pluginID == ZeehoDisplayPlugin.pluginID {
            guard let prevData = prevSettings.pluginConfigData,
                  let nextData = nextSettings.pluginConfigData,
                  var prevCfg = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: prevData),
                  let nextCfg = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: nextData) else {
                return true
            }
            prevCfg.targetFPS = nextCfg.targetFPS
            prevCfg.idleFrameGateEnabled = nextCfg.idleFrameGateEnabled
            return prevCfg != nextCfg
        }
        if nextSettings.pluginID == OpenCastDisplayPlugin.pluginID {
            guard let prevData = prevSettings.pluginConfigData,
                  let nextData = nextSettings.pluginConfigData,
                  var prevCfg = OpenCastDisplayConfig.decode(from: prevData),
                  let nextCfg = OpenCastDisplayConfig.decode(from: nextData) else {
                return true
            }
            prevCfg.targetFPS = nextCfg.targetFPS
            prevCfg.idleFrameGateEnabled = nextCfg.idleFrameGateEnabled
            return prevCfg != nextCfg
        }
        return true
    }

    static func makeDisplayStartConfig(
        settings: DisplayRuntimeSettings,
        networkContext net: LocalNetworkContext,
        allowReusePortOverride: Bool = false
    ) -> DisplayStartConfig {
        let localIP = net.preferredLocalIP ?? ""
        let targetIP: String
        if settings.pluginID == NinebotDisplayPlugin.pluginID {
            let cfg: NinebotDisplayConfig = {
                if let data = settings.pluginConfigData,
                   let decoded = try? JSONDecoder().decode(NinebotDisplayConfig.self, from: data) {
                    return decoded
                }
                return NinebotDisplayConfig(
                    model: NinebotDashboardModel.matching(screenProfile: settings.screenProfile),
                    targetIPOverride: settings.targetIPOverride,
                    targetFPS: settings.targetFPS,
                    idleFrameGateEnabled: settings.idleFrameGateEnabled,
                    allowReusePort: settings.allowReusePort
                )
            }()
            targetIP = cfg.effectiveTargetIP(for: net)
        } else if settings.pluginID == ZeehoDisplayPlugin.pluginID {
            let decodedCfg = settings.pluginConfigData.flatMap { try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: $0) }
            targetIP = settings.targetIPOverride ?? decodedCfg?.targetIPOverride ?? ZeehoDisplayPlugin.suggestedTargetIP(for: net) ?? ""
        } else {
            targetIP = settings.targetIPOverride ?? localIP
        }

        return DisplayStartConfig(
            localIP: localIP,
            targetIP: targetIP,
            screenProfile: settings.screenProfile,
            targetFPS: settings.targetFPS,
            idleFrameGateEnabled: settings.idleFrameGateEnabled,
            allowReusePort: allowReusePortOverride || settings.allowReusePort,
            pluginConfigData: settings.pluginConfigData
        )
    }
}
