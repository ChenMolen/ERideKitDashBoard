import ERideDomain
import PluginDisplayNinebot
import SwiftUI

/// 九号仪表投屏插件配置页（Slot 2：5" UDP / 4.3" JPEG / 7" KCP）。
struct NinebotDisplaySheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @Environment(\.dismiss) private var dismiss
    let isPushed: Bool

    @State private var ipText: String = ""

    private var config: NinebotDisplayConfig {
        guard let profile = garageVM.activeProfile else { return NinebotDisplayConfig() }
        return NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
    }

    var body: some View {
        if isPushed {
            formBody
        } else {
            NavigationStack {
                formBody
            }
        }
    }

    private var formBody: some View {
        Form {
            Section {
                Picker("仪表型号", selection: Binding(
                    get: { config.model },
                    set: { model in
                        garageVM.updateNinebotDisplayConfig { cfg in
                            cfg.model = model
                            cfg.targetFPS = model.defaultFPS
                        }
                    }
                )) {
                    ForEach(NinebotDashboardModel.allCases) { model in
                        Text(model.displayName).tag(model)
                    }
                }

                LabeledContent("协议与分辨率", value: config.model.protocolSummary)

                HStack {
                    Text("自定义目标 IP")
                    Spacer()
                    TextField(config.model.defaultIP, text: $ipText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: ipText) { val in
                            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                garageVM.updateNinebotDisplayConfig { $0.targetIPOverride = nil }
                            } else if LocalNetworkContext.isValidIPv4(trimmed) {
                                garageVM.updateNinebotDisplayConfig { $0.targetIPOverride = trimmed }
                            }
                        }
                }

                Picker("目标帧率", selection: Binding(
                    get: { config.targetFPS },
                    set: { fps in garageVM.updateNinebotDisplayConfig { $0.targetFPS = fps } }
                )) {
                    ForEach([10, 15, 20, 25, 30], id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }

                Toggle("停车自动降帧（防画面延迟）", isOn: Binding(
                    get: { config.idleFrameGateEnabled },
                    set: { val in garageVM.updateNinebotDisplayConfig { $0.idleFrameGateEnabled = val } }
                ))

                Toggle("允许端口抢占 (SO_REUSEPORT)", isOn: Binding(
                    get: { config.allowReusePort },
                    set: { val in garageVM.updateNinebotDisplayConfig { $0.allowReusePort = val } }
                ))
            } header: {
                Text("投屏屏幕与参数")
            } footer: {
                Text("目标 IP 留空时自动匹配热点网段（192.168.1.1 / 192.168.169.1 / 192.168.49.1）。")
            }

            Section("当前推流状态") {
                let stats = telemetryVM.displayStats
                LabeledContent("状态", value: stats.statusMessage)
                LabeledContent("实测帧率", value: String(format: "%.1f FPS", stats.actualFPS))
                if let rtt = stats.rttMs {
                    LabeledContent("网络 RTT", value: String(format: "%.0f ms", rtt))
                }
                LabeledContent("已发帧 / 拥塞跳帧", value: "\(stats.framesSent) / \(stats.skippedCongestionFrames)")
            }
        }
        .navigationTitle("九号仪表投屏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            ipText = config.targetIPOverride ?? ""
        }
    }
}
