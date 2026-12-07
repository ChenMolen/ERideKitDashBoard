import ERideDomain
import Foundation

/// Per-profile persisted BLE peripheral UUID & display name bindings for hardware slots.
/// Stored vendor-neutrally in `VehicleProfile.pluginConfigs[SlotPeripheralBindings.configKey]`.
struct SlotPeripheralBindings: Codable, Equatable, Sendable {
    static let configKey = "app.slot_bindings"

    var vehicleHeadPeripheralID: UUID?
    var vehicleHeadPeripheralName: String?
    var controllerPeripheralID: UUID?
    var controllerPeripheralName: String?
    var batteryBMSPeripheralID: UUID?
    var batteryBMSPeripheralName: String?

    init(
        vehicleHeadPeripheralID: UUID? = nil,
        vehicleHeadPeripheralName: String? = nil,
        controllerPeripheralID: UUID? = nil,
        controllerPeripheralName: String? = nil,
        batteryBMSPeripheralID: UUID? = nil,
        batteryBMSPeripheralName: String? = nil
    ) {
        self.vehicleHeadPeripheralID = vehicleHeadPeripheralID
        self.vehicleHeadPeripheralName = vehicleHeadPeripheralName
        self.controllerPeripheralID = controllerPeripheralID
        self.controllerPeripheralName = controllerPeripheralName
        self.batteryBMSPeripheralID = batteryBMSPeripheralID
        self.batteryBMSPeripheralName = batteryBMSPeripheralName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.vehicleHeadPeripheralID = try? container.decodeIfPresent(UUID.self, forKey: .vehicleHeadPeripheralID)
        self.vehicleHeadPeripheralName = try? container.decodeIfPresent(String.self, forKey: .vehicleHeadPeripheralName)
        self.controllerPeripheralID = try? container.decodeIfPresent(UUID.self, forKey: .controllerPeripheralID)
        self.controllerPeripheralName = try? container.decodeIfPresent(String.self, forKey: .controllerPeripheralName)
        self.batteryBMSPeripheralID = try? container.decodeIfPresent(UUID.self, forKey: .batteryBMSPeripheralID)
        self.batteryBMSPeripheralName = try? container.decodeIfPresent(String.self, forKey: .batteryBMSPeripheralName)
    }

    func peripheralID(for slot: BLESlotID) -> UUID? {
        switch slot {
        case .vehicleHead: return vehicleHeadPeripheralID
        case .controller: return controllerPeripheralID
        case .batteryBMS: return batteryBMSPeripheralID
        }
    }

    func peripheralName(for slot: BLESlotID) -> String? {
        switch slot {
        case .vehicleHead: return vehicleHeadPeripheralName
        case .controller: return controllerPeripheralName
        case .batteryBMS: return batteryBMSPeripheralName
        }
    }

    mutating func setPeripheral(id: UUID?, name: String?, for slot: BLESlotID) {
        switch slot {
        case .vehicleHead:
            vehicleHeadPeripheralID = id
            vehicleHeadPeripheralName = name
        case .controller:
            controllerPeripheralID = id
            controllerPeripheralName = name
        case .batteryBMS:
            batteryBMSPeripheralID = id
            batteryBMSPeripheralName = name
        }
    }

    static func decode(from profile: VehicleProfile) -> SlotPeripheralBindings {
        guard let data = profile.pluginConfigs[configKey],
              let decoded = try? JSONDecoder().decode(SlotPeripheralBindings.self, from: data) else {
            return SlotPeripheralBindings()
        }
        return decoded
    }

    func encode(into profile: inout VehicleProfile) {
        if vehicleHeadPeripheralID == nil,
           vehicleHeadPeripheralName == nil,
           controllerPeripheralID == nil,
           controllerPeripheralName == nil,
           batteryBMSPeripheralID == nil,
           batteryBMSPeripheralName == nil {
            profile.pluginConfigs.removeValue(forKey: Self.configKey)
            return
        }
        if let data = try? JSONEncoder().encode(self) {
            profile.pluginConfigs[Self.configKey] = data
        }
    }
}
