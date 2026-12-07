import ERideDomain
import PluginControllerLingbo
import SwiftUI
import UIKit

/// 凌博控制器蓝牙配置与实时 FOC 遥测页（Slot 3）。
struct LingboControllerSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @ObservedObject var calibrationVM: CalibrationViewModel
    @Environment(\.dismiss) private var dismiss
    let isPushed: Bool

    @State private var showBLEScanner = false
    @State private var showCalibration = false
    @State private var showRawFrame = false
    @State private var ffc0Input: String = ""

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        calibrationVM: CalibrationViewModel,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.calibrationVM = calibrationVM
        self.isPushed = isPushed
    }

    private var config: LingboVehicleConfig {
        guard let profile = garageVM.activeProfile else { return LingboVehicleConfig() }
        return LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
    }

    private var circumferenceMeters: Double {
        garageVM.activeProfile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters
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
                HStack {
                    Circle()
                        .fill(controllerDotColor)
                        .frame(width: 10, height: 10)
                    Text(garageVM.controllerState.statusText)
                        .font(.subheadline.bold())
                    Spacer()
                    Button(garageVM.controllerState == .idle ? "开始连接" : "断开") {
                        garageVM.toggleSlotConnection(slot: .controller)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(garageVM.controllerState == .idle ? .cyan : .red)
                    .controlSize(.small)
                }

                Toggle("打开 App 自动连接", isOn: Binding(
                    get: { config.autoConnect },
                    set: { val in garageVM.updateLingboConfig { $0.autoConnect = val } }
                ))

                if let info = telemetryVM.lingboBasicInfo {
                    LabeledContent("控制器型号", value: info.rawText.isEmpty ? "已响应" : info.rawText)
                }
                LabeledContent("接收频率", value: String(format: "%.1f Hz", telemetryVM.controllerStats.hz))
                LabeledContent("有效 / 异常帧", value: "\(telemetryVM.controllerStats.valid) / \(telemetryVM.controllerStats.badCRC)")

                Button {
                    showBLEScanner = true
                } label: {
                    LabeledContent("扫描与绑定蓝牙设备", value: config.boundPeripheralName ?? "未绑定")
                }
            } header: {
                Text("连接状态")
            } footer: {
                Text("严格只读 AA 55 协议，不修改任何控制器参数。")
            }

            Section {
                Toggle("动态轮询频率（行驶 100ms / 停车 300ms）", isOn: Binding(
                    get: { config.adaptivePollingEnabled },
                    set: { val in garageVM.updateLingboConfig { $0.adaptivePollingEnabled = val } }
                ))

                if !config.adaptivePollingEnabled {
                    Stepper("固定读取间隔：\(config.manualPollIntervalMs) ms", value: Binding(
                        get: { config.manualPollIntervalMs },
                        set: { val in garageVM.updateLingboConfig { $0.manualPollIntervalMs = val } }
                    ), in: 100...1000, step: 50)
                }

                Toggle("常电控制器模式（无熄火断电时启用转速活跃判定）", isOn: Binding(
                    get: { config.isAlwaysPowered },
                    set: { val in garageVM.updateLingboConfig { $0.isAlwaysPowered = val } }
                ))

                HStack {
                    Text("FFC0 密码（可选）")
                    Spacer()
                    TextField("留空表示无密码", text: $ffc0Input)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: ffc0Input) { newVal in
                            let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                            garageVM.updateLingboConfig { $0.ffc0Password = trimmed.isEmpty ? nil : trimmed }
                        }
                }
            } header: {
                Text("轮询与认证参数")
            }

            Section {
                HStack {
                    Text("等效周长 C")
                    Spacer()
                    Text(String(format: "%.4f m", circumferenceMeters))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
                Slider(
                    value: Binding(
                        get: { circumferenceMeters },
                        set: { calibrationVM.updateCircumference($0) }
                    ),
                    in: 0.40...2.00,
                    step: 0.001
                )
                Button {
                    showCalibration = true
                } label: {
                    Label("GPS 骑行校准 / 100m 直线标定", systemImage: "tuningfork")
                }
            } header: {
                Text("真速校准")
            }

            Section("控制器实时数据") {
                if let raw = telemetryVM.lingboTelemetry {
                    fieldRow("电机转速", raw.rpm.map { "\($0) rpm" } ?? "--")
                    fieldRow("当前车速", raw.speedKmh.map { String(format: "%.2f km/h", $0) } ?? "--")
                    fieldRow("母线电压", raw.vdc.map { String(format: "%.2f V", $0) } ?? "--")
                    fieldRow("母线电流", raw.idc.map { String(format: "%+.2f A", $0) } ?? "--")
                    if let phaseA = raw.phaseCurrentA {
                        fieldRow("电机相电流", String(format: "%.1f A", phaseA), note: "iBase=\(raw.motorIBase)")
                    }
                    fieldRow("输入功率", raw.powerW.map { String(format: "%.0f W (%.2f kW)", $0, $0 / 1000.0) } ?? "--")
                    if let g = raw.gear {
                        fieldRow("档位", "\(g) 档")
                    }
                    if let fault = raw.faultFlags, fault != 0 {
                        fieldRow("故障标志", String(format: "0x%08X", fault))
                    }
                    fieldRow("控制器温度", raw.ecuTemp.map { "\($0) °C" } ?? "--")
                    fieldRow("电机温度", raw.motorTemp.map { "\($0) °C" } ?? "--")

                    if !raw.rawFrameHex.isEmpty {
                        DisclosureGroup("原始数据帧 (Hex)", isExpanded: $showRawFrame) {
                            HStack {
                                Spacer()
                                Button("复制") {
                                    UIPasteboard.general.string = raw.rawFrameHex
                                }
                                .font(.caption2)
                            }
                            Text(raw.rawFrameHex)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Color.accentColor)
                                .textSelection(.enabled)
                        }
                        .font(.caption)
                    }
                } else {
                    Text("连接控制器后，将在此显示实时转速、车速、电压、电流与温度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("凌博控制器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            ffc0Input = config.ffc0Password ?? ""
        }
        .sheet(isPresented: $showBLEScanner) {
            BLEScannerSheetView(garageVM: garageVM, telemetryVM: telemetryVM, slot: .controller, isPushed: false)
        }
        .sheet(isPresented: $showCalibration) {
            CalibrationSheetView(calibrationVM: calibrationVM, telemetryVM: telemetryVM, garageVM: garageVM, isPushed: false)
        }
    }

    private var controllerDotColor: Color {
        switch garageVM.controllerState {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }

    private func fieldRow(_ name: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.subheadline.bold().monospacedDigit())
            }
            if let note {
                Text(note).font(.caption2).foregroundStyle(.green)
            }
        }
    }
}
