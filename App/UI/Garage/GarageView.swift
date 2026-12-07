import ERideDomain
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot
import SwiftUI

/// 车库 Tab：多车切换、空白冷启动状态、4 张活跃硬件槽位卡、实时「数据来源瀑布图」与高级数据路由入口。
struct GarageView: View {
    @ObservedObject var garageVM: GarageViewModel
    let telemetryVM: TelemetryViewModel
    let calibrationVM: CalibrationViewModel
    @Binding var openBuilderTrigger: Bool

    @State private var activeRoute: GarageSheetRoute?
    @State private var showDeleteConfirm = false

    private enum GarageSheetRoute: Identifiable {
        case vehicleBuilder(editing: VehicleProfile?)
        case ninebotVehicle
        case ninebotDisplay
        case lingboController
        case batterySlot
        case genericPlugin(pluginID: String, slotKind: PluginSlotKind)
        case bleScanner(slot: BLESlotID)
        case advancedRouting

        var id: String {
            switch self {
            case .vehicleBuilder(let editing):
                return "builder-\(editing?.id.uuidString ?? "new")"
            case .ninebotVehicle:
                return "ninebot-vehicle"
            case .ninebotDisplay:
                return "ninebot-display"
            case .lingboController:
                return "lingbo-controller"
            case .batterySlot:
                return "battery-slot"
            case .genericPlugin(let pluginID, let slotKind):
                return "generic-\(slotKind.rawValue)-\(pluginID)"
            case .bleScanner(let slot):
                return "ble-scanner-\(slot.rawValue)"
            case .advancedRouting:
                return "advanced-routing"
            }
        }
    }

    private func routeForPlugin(pluginID: String, slotKind: PluginSlotKind) -> GarageSheetRoute {
        switch pluginID {
        case NinebotTelemetrySession.pluginID:
            return .ninebotVehicle
        case NinebotDisplayPlugin.pluginID:
            return .ninebotDisplay
        case LingboControllerDriver.pluginID:
            return .lingboController
        default:
            return .genericPlugin(pluginID: pluginID, slotKind: slotKind)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let warning = garageVM.lastProfileStoreWarning {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("车库配置曾发生恢复：\(warning)")
                                .font(.caption)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if garageVM.profiles.isEmpty {
                        emptyGarageState
                    } else {
                        vehicleSwitcherBar
                        if let active = garageVM.activeProfile {
                            activeVehicleActionHeader(active)
                            slotCardsSection(active)
                            DataSourceWaterfallView(
                                waterfall: garageVM.liveWaterfall,
                                title: "数据来源瀑布图（实时）"
                            )
                            advancedRoutingButton
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("车库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.selection()
                        activeRoute = .vehicleBuilder(editing: nil)
                    } label: {
                        Label("新建车辆", systemImage: "plus")
                    }
                }
            }
            .onAppear {
                if openBuilderTrigger {
                    openBuilderTrigger = false
                    activeRoute = .vehicleBuilder(editing: nil)
                }
            }
            .onChange(of: openBuilderTrigger) { trigger in
                if trigger {
                    openBuilderTrigger = false
                    activeRoute = .vehicleBuilder(editing: nil)
                }
            }
            .sheet(item: $activeRoute) { route in
                switch route {
                case .vehicleBuilder(let editing):
                    VehicleBuilderSheetView(garageVM: garageVM, editingProfile: editing)
                case .ninebotVehicle:
                    NinebotVehicleSheetView(garageVM: garageVM, telemetryVM: telemetryVM, isPushed: false)
                case .ninebotDisplay:
                    NinebotDisplaySheetView(garageVM: garageVM, telemetryVM: telemetryVM, isPushed: false)
                case .lingboController:
                    LingboControllerSheetView(
                        garageVM: garageVM,
                        telemetryVM: telemetryVM,
                        calibrationVM: calibrationVM,
                        isPushed: false
                    )
                case .batterySlot:
                    BatterySlotSheetView(garageVM: garageVM, telemetryVM: telemetryVM)
                case .genericPlugin(let pluginID, let slotKind):
                    GenericPluginConfigSheetView(
                        garageVM: garageVM,
                        telemetryVM: telemetryVM,
                        pluginID: pluginID,
                        slotKind: slotKind,
                        isPushed: false
                    )
                case .bleScanner(let slot):
                    BLEScannerSheetView(garageVM: garageVM, telemetryVM: telemetryVM, slot: slot, isPushed: false)
                case .advancedRouting:
                    AdvancedRoutingSheetView(garageVM: garageVM)
                }
            }
            .confirmationDialog(
                "删除当前车辆配置？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                if let active = garageVM.activeProfile {
                    Button("删除「\(active.name)」", role: .destructive) {
                        AppHaptics.notify(.warning)
                        garageVM.deleteProfile(id: active.id)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除车辆仅移除车辆配置，该车的历史骑行记录与车名快照将永久保留在「行程」Tab。")
            }
        }
    }

    // MARK: - Empty State

    private var emptyGarageState: some View {
        VStack(spacing: 18) {
            Image(systemName: "bicycle.circle")
                .font(.system(size: 56))
                .foregroundStyle(Color.accentColor)

            Text("暂无车辆")
                .font(.title3.bold())

            Text("点击下方按钮自由拼装车机、外接仪表投屏、电机控制器与电池方案，在家就能预先配置完成。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                AppHaptics.impact(.medium)
                activeRoute = .vehicleBuilder(editing: nil)
            } label: {
                Label("+ 新建车辆", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Switcher & Header

    private var vehicleSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(garageVM.profiles) { profile in
                    let isSelected = profile.id == garageVM.activeProfileID
                    Button {
                        AppHaptics.selection()
                        garageVM.setActiveProfile(id: profile.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "bicycle")
                                .font(.caption)
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                        .foregroundStyle(isSelected ? .white : .primary)
                        .overlay(
                            Capsule().stroke(isSelected ? Color.clear : Color(.separator).opacity(0.35), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    AppHaptics.selection()
                    activeRoute = .vehicleBuilder(editing: nil)
                } label: {
                    Label("新建车辆", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func activeVehicleActionHeader(_ profile: VehicleProfile) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.headline)
                Text("活跃 4 槽位装配")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                AppHaptics.selection()
                activeRoute = .vehicleBuilder(editing: profile)
            } label: {
                Label("编辑", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 4 Active Slot Cards

    private func slotCardsSection(_ profile: VehicleProfile) -> some View {
        VStack(spacing: 12) {
            // Slot 1: Vehicle Head
            slotCard(
                slotNumber: "1",
                title: "车机",
                pluginName: PluginRegistry.descriptor(for: profile.vehiclePluginID)?.displayName ?? "未装配",
                statusText: profile.vehiclePluginID == nil ? "未配置" : garageVM.vehicleHeadStatusText,
                statusColor: profile.vehiclePluginID == nil
                    ? .secondary
                    : (garageVM.vehicleHeadAuthenticated ? .green : bleSlotStatusColor(garageVM.vehicleHeadState)),
                icon: "key.radiowaves.forward.fill",
                primaryActionTitle: profile.vehiclePluginID == nil
                    ? "在编辑中装配"
                    : (profile.vehiclePluginID == NinebotTelemetrySession.pluginID ? "配对与设置" : "参数与设置"),
                secondaryActionTitle: profile.vehiclePluginID == nil ? nil : "扫描/绑定",
                onPrimary: {
                    if let vehicleID = profile.vehiclePluginID {
                        activeRoute = routeForPlugin(pluginID: vehicleID, slotKind: .vehicleHead)
                    } else {
                        activeRoute = .vehicleBuilder(editing: profile)
                    }
                },
                onSecondary: profile.vehiclePluginID == nil ? nil : {
                    activeRoute = .bleScanner(slot: .vehicleHead)
                }
            )

            // Slot 2: Display Output
            let displayStatusText: String = {
                guard profile.displayPluginID != nil else { return "未配置（手机独立仪表）" }
                if !garageVM.activeDisplayModelName.isEmpty {
                    return "\(garageVM.activeDisplayModelName) · \(garageVM.displayStatusMessage)"
                }
                return garageVM.displayStatusMessage
            }()
            let displayStatusColor: Color = telemetryVM.displayStats.portConflictDetected
                ? .red
                : (garageVM.displayConnected ? .green : (garageVM.displayRunning ? .orange : .secondary))
            slotCard(
                slotNumber: "2",
                title: "仪表投屏",
                pluginName: PluginRegistry.descriptor(for: profile.displayPluginID)?.displayName ?? "未装配",
                statusText: displayStatusText,
                statusColor: displayStatusColor,
                icon: "display",
                primaryActionTitle: profile.displayPluginID == nil ? "在编辑中装配" : "投屏配置",
                secondaryActionTitle: nil,
                onPrimary: {
                    if let displayID = profile.displayPluginID {
                        activeRoute = routeForPlugin(pluginID: displayID, slotKind: .displayOutput)
                    } else {
                        activeRoute = .vehicleBuilder(editing: profile)
                    }
                },
                onSecondary: nil
            )

            // Slot 3: Motor Controller
            slotCard(
                slotNumber: "3",
                title: "电机控制器",
                pluginName: PluginRegistry.descriptor(for: profile.controllerPluginID)?.displayName ?? "未装配",
                statusText: profile.controllerPluginID == nil ? "未配置" : garageVM.controllerState.statusText,
                statusColor: profile.controllerPluginID == nil ? .secondary : bleSlotStatusColor(garageVM.controllerState),
                icon: "cpu",
                primaryActionTitle: profile.controllerPluginID == nil ? "在编辑中装配" : "控制器设置",
                secondaryActionTitle: profile.controllerPluginID == nil ? nil : "扫描/绑定",
                onPrimary: {
                    if let controllerID = profile.controllerPluginID {
                        activeRoute = routeForPlugin(pluginID: controllerID, slotKind: .motorController)
                    } else {
                        activeRoute = .vehicleBuilder(editing: profile)
                    }
                },
                onSecondary: profile.controllerPluginID == nil ? nil : {
                    activeRoute = .bleScanner(slot: .controller)
                }
            )

            // Slot 4: Battery & Range + Optional Smart BMS
            let bmsDescriptor = PluginRegistry.descriptor(for: profile.batteryPluginID)
            let slot4PluginName: String = {
                let packSummary = "\(profile.batteryPack.platform.displayName) · \(profile.batteryPack.chemistry.displayName) · \(Int(profile.batteryPack.capacityAh))Ah"
                if let bmsDescriptor {
                    return "\(bmsDescriptor.displayName) · \(packSummary)"
                }
                if let bmsID = profile.batteryPluginID {
                    return "\(bmsID) · \(packSummary)"
                }
                return packSummary
            }()
            let slot4StatusText: String = {
                let rangeSummary = "\(profile.rangePolicy.mode.shortName) · 参考 \(String(format: "%.1f", profile.batteryPack.baseWhPerKm)) Wh/km"
                if profile.batteryPluginID != nil {
                    return "\(garageVM.batteryState.statusText) · \(rangeSummary)"
                }
                return rangeSummary
            }()
            slotCard(
                slotNumber: "4",
                title: "电池与续航",
                pluginName: slot4PluginName,
                statusText: slot4StatusText,
                statusColor: profile.batteryPluginID != nil ? bleSlotStatusColor(garageVM.batteryState) : .green,
                icon: "battery.100.bolt",
                primaryActionTitle: "电池与算法配置",
                secondaryActionTitle: profile.batteryPluginID != nil ? "扫描/绑定" : nil,
                tertiaryActionTitle: profile.batteryPluginID != nil ? "BMS 参数" : nil,
                onPrimary: {
                    activeRoute = .batterySlot
                },
                onSecondary: profile.batteryPluginID != nil ? {
                    activeRoute = .bleScanner(slot: .batteryBMS)
                } : nil,
                onTertiary: profile.batteryPluginID.map { bmsID in
                    {
                        activeRoute = routeForPlugin(pluginID: bmsID, slotKind: .batteryAndRange)
                    }
                }
            )
        }
    }

    private func bleSlotStatusColor(_ state: BLELinkSessionState) -> Color {
        switch state {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }

    private func slotCard(
        slotNumber: String,
        title: String,
        pluginName: String,
        statusText: String,
        statusColor: Color,
        icon: String,
        primaryActionTitle: String,
        secondaryActionTitle: String?,
        tertiaryActionTitle: String? = nil,
        onPrimary: @escaping () -> Void,
        onSecondary: (() -> Void)?,
        onTertiary: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(statusColor)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("槽位 \(slotNumber) · \(title)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(pluginName)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button(primaryActionTitle) {
                    AppHaptics.selection()
                    onPrimary()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let secondaryActionTitle, let onSecondary {
                    Button(secondaryActionTitle) {
                        AppHaptics.selection()
                        onSecondary()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let tertiaryActionTitle, let onTertiary {
                    Button(tertiaryActionTitle) {
                        AppHaptics.selection()
                        onTertiary()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
        )
    }

    private var advancedRoutingButton: some View {
        Button {
            AppHaptics.selection()
            activeRoute = .advancedRouting
        } label: {
            HStack {
                Label("高级数据路由与自动启停策略", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}
