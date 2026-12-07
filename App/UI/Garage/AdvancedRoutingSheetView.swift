import ERideDomain
import SwiftUI

/// 折叠式「高级数据路由」与自动启停/量程配置页：
/// 支持逐字段优先级调整、电量 % 与电压 V 拆离配置、五态自动骑行参数与量程刻度。
struct AdvancedRoutingSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var authority = FieldAuthorityPolicy()
    @State private var autoRide = AutoRidePolicy()
    @State private var scale = ScaleSpec()

    private let candidateDomains: [TelemetryDomain] = [.controller, .vehicleHead, .batteryBMS, .phoneSensor]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    domainOrderEditor(title: "车速优先链", list: $authority.speedPriority)
                    domainOrderEditor(title: "功率优先链", list: $authority.powerPriority)
                    domainOrderEditor(title: "电量 (%) 优先链", list: $authority.batteryPercentPriority)
                    domainOrderEditor(title: "电压 (V) 优先链", list: $authority.batteryVoltagePriority)
                    domainOrderEditor(title: "续航优先链", list: $authority.rangePriority)
                    domainOrderEditor(title: "温度优先链", list: $authority.tempPriority)
                    domainOrderEditor(title: "胎压优先链", list: $authority.tirePressurePriority)
                    Toggle("电压估算 SOC 兜底", isOn: $authority.allowVoltageEstimatedSOCFallback)
                } header: {
                    Text("逐字段来源仲裁优先级")
                } footer: {
                    Text("电量 % 与电压 V 独立路由；系统会按优先级顺序选取首个新鲜数据源，断连时自动顺延至下一顺位。")
                }

                Section {
                    Toggle("启用五态自动骑行与防误触", isOn: $autoRide.enabled)
                    Toggle("上电自动唤醒并拉起投屏", isOn: $autoRide.autoStartProjectionOnPowerOn)
                        .disabled(!autoRide.enabled)
                    Toggle("熄火自动归档有效行程", isOn: $autoRide.autoArchiveOnPowerOff)
                        .disabled(!autoRide.enabled)
                    if autoRide.enabled && autoRide.autoArchiveOnPowerOff {
                        Stepper("离车归档宽限：\(autoRide.gracePeriodSeconds) 秒", value: $autoRide.gracePeriodSeconds, in: 10...300, step: 5)
                    }
                    Toggle("投屏链路可作为辅助上电证据", isOn: $autoRide.allowDisplayLinkPowerEvidence)
                    Toggle("常电控制器转速/功率可作上电证据", isOn: $autoRide.allowMotionDerivedPowerEvidence)
                } header: {
                    Text("五态自动骑行策略")
                } footer: {
                    Text("仅受电门控制器、车机明确解锁状态或白名单链路可进入 armed 预备态；原地擦车与过短碎片静默丢弃且 0 通知。")
                }

                Section("量程与功率刻度") {
                    Picker("最高速度刻度", selection: $scale.maxSpeedScale) {
                        ForEach(ScaleSpec.speedScaleOptions, id: \.self) { v in
                            Text("\(v) km/h").tag(v)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading) {
                        HStack {
                            Text("满载参考功率")
                            Spacer()
                            Text("\(Int(scale.maxPowerWatts)) W")
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(.orange)
                        }
                        Slider(value: $scale.maxPowerWatts, in: 1000...10000, step: 250)
                    }
                }
            }
            .navigationTitle("高级数据路由")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        garageVM.updateActiveProfile { profile in
                            profile.fieldAuthority = authority
                            profile.autoRide = autoRide
                            profile.scale = scale
                        }
                        AppHaptics.notify(.success)
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear {
                if let profile = garageVM.activeProfile {
                    authority = profile.fieldAuthority
                    autoRide = profile.autoRide
                    scale = profile.scale
                }
            }
        }
    }

    private func domainOrderEditor(title: String, list: Binding<[TelemetryDomain]>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Menu {
                    ForEach(candidateDomains, id: \.self) { domain in
                        let included = list.wrappedValue.contains(domain)
                        Button {
                            if included {
                                list.wrappedValue.removeAll { $0 == domain }
                            } else {
                                list.wrappedValue.append(domain)
                            }
                        } label: {
                            Label(domain.displayName, systemImage: included ? "checkmark" : "plus")
                        }
                    }
                } label: {
                    Label("增减", systemImage: "slider.horizontal.3")
                        .font(.caption)
                }
            }

            if list.wrappedValue.isEmpty {
                Text("未配置来源（将显示 --）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(list.wrappedValue.enumerated()), id: \.offset) { idx, domain in
                            HStack(spacing: 4) {
                                Text("\(idx + 1). \(domain.displayName)")
                                    .font(.caption2.weight(.semibold))
                                if idx > 0 {
                                    Button {
                                        list.wrappedValue.swapAt(idx, idx - 1)
                                    } label: {
                                        Image(systemName: "chevron.left")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}
