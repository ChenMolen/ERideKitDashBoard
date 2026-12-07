import ERideDomain
import SwiftUI

/// 单页 4 卡“积木拼装”新建 / 编辑车辆页：
/// - 顶部快捷预设胶囊（九号 + 凌博 / 九号原厂整车 / 纯手机传感）
/// - 单页配置 4 张硬件槽位卡（车机 / 仪表投屏 / 电机控制器 / 电池与续航）
/// - 底部实时联动预览「数据来源瀑布图」
/// - 保存建车后再到车库卡片里按需扫描蓝牙或配对（在家就能配好车）
struct VehicleBuilderSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    let editingProfile: VehicleProfile?
    @Environment(\.dismiss) private var dismiss

    @State private var draft = PluginRegistry.makePresetProfile(.ninebotLingbo)
    @State private var selectedPreset: PluginRegistry.QuickPreset? = .ninebotLingbo

    init(garageVM: GarageViewModel, editingProfile: VehicleProfile? = nil) {
        self.garageVM = garageVM
        self.editingProfile = editingProfile
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if editingProfile == nil {
                        presetCapsulesSection
                    }

                    nameCard
                    slot1VehicleHeadCard
                    slot2DisplayCard
                    slot3ControllerCard
                    slot4BatteryCard

                    DataSourceWaterfallView(
                        waterfall: garageVM.previewWaterfall(for: draft),
                        title: "实时数据来源瀑布图预览",
                        subtitle: "随配置联动"
                    )

                    Text("提示：保存建车后，可在「车库」各槽位卡片中随时扫描蓝牙或配对。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(editingProfile == nil ? "新建车辆" : "编辑车辆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存并启用") {
                        saveAndDismiss()
                    }
                    .bold()
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let editingProfile {
                    draft = editingProfile
                    selectedPreset = nil
                } else {
                    draft = PluginRegistry.makePresetProfile(.ninebotLingbo)
                    selectedPreset = .ninebotLingbo
                }
            }
        }
    }

    // MARK: - Presets

    private var presetCapsulesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("快捷预设（可选）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PluginRegistry.QuickPreset.allCases) { preset in
                        let selected = selectedPreset == preset
                        Button {
                            AppHaptics.selection()
                            selectedPreset = preset
                            let currentName = draft.name
                            var next = PluginRegistry.makePresetProfile(preset)
                            if !currentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               !PluginRegistry.QuickPreset.allCases.contains(where: { PluginRegistry.makePresetProfile($0).name == currentName }) {
                                next.name = currentName
                            }
                            draft = next
                        } label: {
                            Text(preset.title)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                                .foregroundStyle(selected ? .white : .primary)
                                .overlay(
                                    Capsule().stroke(selected ? Color.clear : Color(.separator).opacity(0.35), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("车辆名称")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("例如：我的改装电摩 / 通勤踏板", text: $draft.name)
                .textFieldStyle(.roundedBorder)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 4 Slot Builder Cards

    private var slot1VehicleHeadCard: some View {
        slotPickerCard(
            index: 1,
            title: "槽位 1 · 车机 / 车身通信",
            icon: "key.radiowaves.forward.fill",
            tint: .cyan,
            descriptors: PluginRegistry.descriptors(for: .vehicleHead),
            selection: Binding(
                get: { draft.vehiclePluginID },
                set: {
                    draft.vehiclePluginID = $0
                    recomputeDefaultAuthorityIfNeeded()
                }
            )
        )
    }

    private var slot2DisplayCard: some View {
        slotPickerCard(
            index: 2,
            title: "槽位 2 · 仪表投屏输出",
            icon: "display",
            tint: .blue,
            descriptors: PluginRegistry.descriptors(for: .displayOutput),
            selection: Binding(
                get: { draft.displayPluginID },
                set: { draft.displayPluginID = $0 }
            )
        )
    }

    private var slot3ControllerCard: some View {
        slotPickerCard(
            index: 3,
            title: "槽位 3 · 电机控制器",
            icon: "cpu",
            tint: .orange,
            descriptors: PluginRegistry.descriptors(for: .motorController),
            selection: Binding(
                get: { draft.controllerPluginID },
                set: {
                    draft.controllerPluginID = $0
                    recomputeDefaultAuthorityIfNeeded()
                }
            )
        )
    }

    private var slot4BatteryCard: some View {
        let bmsDescriptors = PluginRegistry.descriptors(for: .batteryAndRange)
        let selectedBMSName: String = {
            guard let bmsID = draft.batteryPluginID else { return "无（仅参数估算）" }
            return bmsDescriptors.first(where: { $0.pluginID == bmsID })?.displayName ?? bmsID
        }()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("槽位 4 · 电池与续航", systemImage: "battery.100.bolt")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(draft.batteryPluginID != nil ? "BMS + 续航" : "内置活跃")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.16), in: Capsule())
                    .foregroundStyle(.green)
                    .fixedSize()
            }

            cardMenuRow(title: "智能 BMS 蓝牙协议", valueText: selectedBMSName) {
                Picker(
                    "智能 BMS 蓝牙协议",
                    selection: Binding(
                        get: { draft.batteryPluginID },
                        set: {
                            draft.batteryPluginID = $0
                            recomputeDefaultAuthorityIfNeeded()
                        }
                    )
                ) {
                    Text("无（仅电池参数估算）").tag(String?.none)
                    ForEach(bmsDescriptors) { desc in
                        Text(desc.displayName).tag(String?.some(desc.pluginID))
                    }
                }
            }

            if let bmsID = draft.batteryPluginID,
               let desc = bmsDescriptors.first(where: { $0.pluginID == bmsID }) {
                Text(desc.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("未接入智能 BMS（仅按电池物理参数与电压曲线估算）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            cardMenuRow(title: "电压平台", valueText: draft.batteryPack.platform.displayName) {
                Picker("电压平台", selection: $draft.batteryPack.platform) {
                    ForEach(BatteryVoltagePlatform.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
            }

            cardMenuRow(title: "电芯类型", valueText: draft.batteryPack.chemistry.displayName) {
                Picker("电芯类型", selection: $draft.batteryPack.chemistry) {
                    ForEach(BatteryChemistry.allCases) { c in
                        Text(c.displayName).tag(c)
                    }
                }
            }

            Stepper("电池容量：\(Int(draft.batteryPack.capacityAh)) Ah", value: $draft.batteryPack.capacityAh, in: 10...200, step: 2)
                .font(.subheadline)

            cardMenuRow(
                title: "电量来源",
                valueText: shortBatterySourceLabel(draft.batteryPack.batteryPercentSourcePreference)
            ) {
                Picker("电量来源", selection: $draft.batteryPack.batteryPercentSourcePreference) {
                    ForEach(BatteryPercentSourcePreference.allCases) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
            }

            cardMenuRow(
                title: "续航算法",
                valueText: shortRangeModeLabel(draft.rangePolicy.mode)
            ) {
                Picker("续航算法", selection: $draft.rangePolicy.mode) {
                    ForEach(RangeCalculationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
        )
    }

    private func cardMenuRow<MenuContent: View>(
        title: String,
        valueText: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Menu {
                menuContent()
            } label: {
                HStack(spacing: 4) {
                    Text(valueText)
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .tint(Color(.secondaryLabel))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 30)
    }

    private func shortBatterySourceLabel(_ pref: BatteryPercentSourcePreference) -> String {
        switch pref {
        case .automatic: return "自动组合（优先车机/BMS）"
        case .preferVehicleOrBMS: return "优先车机 / BMS"
        case .voltageEstimatedOnly: return "仅电压压降估算"
        }
    }

    private func shortRangeModeLabel(_ mode: RangeCalculationMode) -> String {
        switch mode {
        case .dynamicMeasuredWhPerKm: return "实测动态电耗"
        case .fixedWhPerKm: return "固定电耗 (Wh/km)"
        case .vehicleReported: return "车机 / BMS 原生续航"
        }
    }

    private func slotPickerCard(
        index: Int,
        title: String,
        icon: String,
        tint: Color,
        descriptors: [PluginSettingsDescriptor],
        selection: Binding<String?>
    ) -> some View {
        let selectedName: String = {
            guard let id = selection.wrappedValue else { return "无（不使用）" }
            return descriptors.first(where: { $0.pluginID == id })?.displayName ?? id
        }()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                Menu {
                    Picker(title, selection: selection) {
                        Text("无（不使用）").tag(String?.none)
                        ForEach(descriptors) { desc in
                            Text(desc.displayName).tag(String?.some(desc.pluginID))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(selectedName)
                            .font(.subheadline)
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .tint(Color(.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 28)

            if let selectedID = selection.wrappedValue,
               let desc = descriptors.first(where: { $0.pluginID == selectedID }) {
                Text(desc.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("未配置该槽位（相关字段将自动回退或显示 --）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
        )
    }

    private func recomputeDefaultAuthorityIfNeeded() {
        selectedPreset = nil
        if draft.controllerPluginID == nil && draft.vehiclePluginID == nil {
            draft.fieldAuthority.speedPriority = [.phoneSensor]
            if draft.batteryPluginID != nil {
                draft.fieldAuthority.powerPriority = [.batteryBMS, .phoneSensor]
                draft.fieldAuthority.batteryPercentPriority = [.batteryBMS]
                draft.fieldAuthority.batteryVoltagePriority = [.batteryBMS]
                draft.fieldAuthority.rangePriority = [.batteryBMS]
                draft.fieldAuthority.tempPriority = [.batteryBMS]
                draft.fieldAuthority.tirePressurePriority = []
                draft.fieldAuthority.allowVoltageEstimatedSOCFallback = true
            } else {
                draft.fieldAuthority.powerPriority = [.phoneSensor]
                draft.fieldAuthority.batteryPercentPriority = []
                draft.fieldAuthority.batteryVoltagePriority = []
                draft.fieldAuthority.rangePriority = []
                draft.fieldAuthority.tempPriority = []
                draft.fieldAuthority.tirePressurePriority = []
                draft.fieldAuthority.allowVoltageEstimatedSOCFallback = false
            }
            draft.autoRide.enabled = false
        } else if draft.controllerPluginID == nil {
            draft.fieldAuthority.speedPriority = [.vehicleHead, .phoneSensor]
            draft.fieldAuthority.powerPriority = [.vehicleHead, .batteryBMS]
            draft.fieldAuthority.batteryPercentPriority = draft.batteryPluginID != nil ? [.batteryBMS, .vehicleHead] : [.vehicleHead, .batteryBMS]
            draft.fieldAuthority.batteryVoltagePriority = draft.batteryPluginID != nil ? [.batteryBMS, .vehicleHead] : [.vehicleHead, .batteryBMS]
            draft.fieldAuthority.rangePriority = [.vehicleHead, .batteryBMS]
            draft.fieldAuthority.tempPriority = [.vehicleHead, .batteryBMS]
            draft.fieldAuthority.tirePressurePriority = [.vehicleHead]
            draft.fieldAuthority.allowVoltageEstimatedSOCFallback = true
            draft.autoRide.enabled = true
        } else {
            draft.fieldAuthority.speedPriority = [.controller, .vehicleHead, .phoneSensor]
            draft.fieldAuthority.powerPriority = [.controller, .vehicleHead, .batteryBMS]
            draft.fieldAuthority.batteryPercentPriority = [.batteryBMS, .vehicleHead, .controller]
            draft.fieldAuthority.batteryVoltagePriority = [.batteryBMS, .controller, .vehicleHead]
            draft.fieldAuthority.rangePriority = [.controller, .vehicleHead, .batteryBMS]
            draft.fieldAuthority.tempPriority = [.controller, .batteryBMS, .vehicleHead]
            draft.fieldAuthority.tirePressurePriority = [.vehicleHead, .controller]
            draft.fieldAuthority.allowVoltageEstimatedSOCFallback = true
            draft.autoRide.enabled = true
        }
    }

    private func saveAndDismiss() {
        var finalProfile = draft
        let trimmed = finalProfile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        finalProfile.name = trimmed.isEmpty ? "未命名车辆" : trimmed
        finalProfile.updatedAt = Date()
        garageVM.saveProfile(finalProfile, activate: true)
        AppHaptics.notify(.success)
        dismiss()
    }
}
