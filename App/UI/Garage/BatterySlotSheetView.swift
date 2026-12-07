import ERideDomain
import SwiftUI

/// 第 4 槽位「电池与续航」完整配置页：
/// 电压平台（48V–96V / 自动）、电芯体系、容量 Ah、电量来源策略、续航算法与按车隔离的自学习电耗摘要。
struct BatterySlotSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var packSpec = BatteryPackSpec()
    @State private var rangePolicy = RangePolicy()
    @State private var allowVoltageFallback = true

    var body: some View {
        NavigationStack {
            Form {
                if let bmsID = garageVM.activeProfile?.batteryPluginID {
                    let desc = PluginRegistry.descriptor(for: bmsID)
                    let boundName = garageVM.boundPeripheralName(for: .batteryBMS)
                    Section("智能 BMS 插件") {
                        LabeledContent("BMS 协议", value: desc?.displayName ?? bmsID)
                        HStack {
                            Text("连接状态")
                            Spacer()
                            Text(garageVM.batteryState.statusText)
                                .foregroundStyle(garageVM.batteryState.isConnected ? .green : .secondary)
                        }
                        LabeledContent("已绑定设备", value: boundName.isEmpty ? "未绑定" : boundName)

                        NavigationLink {
                            BLEScannerSheetView(
                                garageVM: garageVM,
                                telemetryVM: telemetryVM,
                                slot: .batteryBMS,
                                isPushed: true
                            )
                        } label: {
                            Label("扫描与绑定 BMS 蓝牙", systemImage: "dot.radiowaves.left.and.right")
                        }

                        NavigationLink {
                            GenericPluginConfigSheetView(
                                garageVM: garageVM,
                                telemetryVM: telemetryVM,
                                pluginID: bmsID,
                                slotKind: .batteryAndRange,
                                isPushed: true
                            )
                        } label: {
                            Label("BMS 参数配置", systemImage: "slider.horizontal.3")
                        }
                    }
                }

                Section("电池组物理参数") {
                    Picker("电压平台", selection: $packSpec.platform) {
                        ForEach(BatteryVoltagePlatform.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }

                    Picker("电芯体系", selection: $packSpec.chemistry) {
                        ForEach(BatteryChemistry.allCases) { c in
                            Text(c.displayName).tag(c)
                        }
                    }

                    Stepper(
                        "电池容量：\(Int(packSpec.capacityAh)) Ah",
                        value: $packSpec.capacityAh,
                        in: 10...200,
                        step: 2
                    )
                }

                Section {
                    formMenuRow(
                        title: "电量 (%) 来源",
                        valueText: shortBatterySourceLabel(packSpec.batteryPercentSourcePreference)
                    ) {
                        Picker("电量 (%) 来源", selection: $packSpec.batteryPercentSourcePreference) {
                            ForEach(BatteryPercentSourcePreference.allCases) { pref in
                                Text(pref.displayName).tag(pref)
                            }
                        }
                    }

                    Toggle("无原厂电量时允许电压估算兜底", isOn: $allowVoltageFallback)
                } header: {
                    Text("电量与续航来源策略")
                } footer: {
                    Text("电压 V 与电量 % 已完全解耦：可组合原厂车机 % + 凌博母线电压 V，断连时按本车电池平台压降曲线自动估算。")
                }

                Section {
                    formMenuRow(
                        title: "续航计算方式",
                        valueText: shortRangeModeLabel(rangePolicy.mode)
                    ) {
                        Picker("续航计算方式", selection: $rangePolicy.mode) {
                            ForEach(RangeCalculationMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }

                    Toggle("按本车历史骑行自动学习电耗", isOn: $packSpec.autoLearnWhPerKm)

                    if packSpec.autoLearnWhPerKm {
                        LabeledContent("学习参考电耗", value: String(format: "%.1f Wh/km", packSpec.baseWhPerKm))
                        Text(packSpec.learnedWhPerKmSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Stepper(
                            "固定参考电耗：\(Int(packSpec.baseWhPerKm)) Wh/km",
                            value: $packSpec.baseWhPerKm,
                            in: 10...80,
                            step: 2
                        )
                    }

                    Toggle("原厂续航缺失时回退估算", isOn: $rangePolicy.fallbackToCalculatedWhenVehicleUnavailable)
                } header: {
                    Text("电耗自学习与续航")
                }

                Section("当前实时解析状态") {
                    let snap = telemetryVM.snapshot
                    LabeledContent("当前电量") {
                        if let pct = snap.batteryPercent {
                            Text(String(format: "%.0f%%%@", pct, snap.batteryIsEstimated ? " (电压估算)" : ""))
                                .font(.subheadline.bold().monospacedDigit())
                        } else {
                            Text("--").foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("当前电压") {
                        Text(snap.batteryVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--")
                            .font(.subheadline.monospacedDigit())
                    }
                    LabeledContent("实时电耗 / 续航") {
                        let rangeStr = snap.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "--"
                        Text(String(format: "%.1f Wh/km · %@", snap.effectiveWhPerKm, rangeStr))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .navigationTitle("电池与续航（槽位 4）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAndDismiss()
                    }
                    .bold()
                }
            }
            .onAppear {
                if let profile = garageVM.activeProfile {
                    packSpec = profile.batteryPack
                    rangePolicy = profile.rangePolicy
                    allowVoltageFallback = profile.fieldAuthority.allowVoltageEstimatedSOCFallback
                }
            }
        }
    }

    private func formMenuRow<MenuContent: View>(
        title: String,
        valueText: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.body)
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Menu {
                menuContent()
            } label: {
                HStack(spacing: 4) {
                    Text(valueText)
                        .font(.body)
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

    private func saveAndDismiss() {
        garageVM.updateActiveProfile { profile in
            profile.batteryPack = packSpec
            profile.rangePolicy = rangePolicy
            profile.fieldAuthority.allowVoltageEstimatedSOCFallback = allowVoltageFallback
        }
        AppHaptics.notify(.success)
        dismiss()
    }
}
