import ERideCore
import ERideDomain
import SwiftUI
import UIKit

/// 速度与等效周长校准向导（归属于当前活跃车辆的 `CalibrationSpec`）：
/// - 模式 1（推荐）：手机 GPS 多普勒测速 + 轨迹里程交叉校准
/// - 模式 2（物理标定）：100m 直线滚动周长标定（R = Σ(rpm/60·dt), C = D / R）
struct CalibrationSheetView: View {
    @ObservedObject var calibrationVM: CalibrationViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @ObservedObject var garageVM: GarageViewModel
    @Environment(\.dismiss) private var dismiss
    let isPushed: Bool

    @State private var selectedMode: Int = 0
    @State private var distanceText: String = "100"
    @State private var manualErrorHint: String?
    @State private var gpsErrorHint: String?
    @State private var copiedCSVNotice = false

    init(
        calibrationVM: CalibrationViewModel,
        telemetryVM: TelemetryViewModel,
        garageVM: GarageViewModel,
        isPushed: Bool = false
    ) {
        self.calibrationVM = calibrationVM
        self.telemetryVM = telemetryVM
        self.garageVM = garageVM
        self.isPushed = isPushed
    }

    private var activeCalibration: CalibrationSpec {
        garageVM.activeProfile?.calibration ?? CalibrationSpec()
    }

    var body: some View {
        if isPushed {
            formContent
        } else {
            NavigationStack {
                formContent
            }
        }
    }

    private var formContent: some View {
        Form {
            Section {
                Picker("校准方式", selection: $selectedMode) {
                    Text("GPS 骑行校准 (推荐)").tag(0)
                    Text("100m 直线标定").tag(1)
                }
                .pickerStyle(.segmented)
            }

            if selectedMode == 0 {
                gpsCalibrationSections
            } else {
                manual100mSections
            }
        }
        .navigationTitle("车速与周长校准")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: - Mode 0: GPS 骑行校准

    @ViewBuilder
    private var gpsCalibrationSections: some View {
        Section {
            liveComparisonPanel

            LabeledContent("当前生效系数 C", value: String(format: "%.4f m", activeCalibration.circumferenceMeters))
            LabeledContent("最近校准溯源") {
                Text(activeCalibration.lastCalibrationSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("控制器连接状态", value: garageVM.controllerState.statusText)

            if abs(activeCalibration.previousCircumferenceMeters - activeCalibration.circumferenceMeters) > 0.0005 {
                Button {
                    AppHaptics.selection()
                    calibrationVM.restorePreviousCircumference()
                } label: {
                    Label(
                        String(format: "一键恢复上次系数 (%.4f m)", activeCalibration.previousCircumferenceMeters),
                        systemImage: "arrow.uturn.backward.circle"
                    )
                }
            }
        } header: {
            Text("实时对比（控制器 vs 手机 GPS）")
        } footer: {
            Text("无论是「胎压/轮径滚动周长误差」还是「控制器极对数比例差」，都会在线性公式 v = rpm × C_eff × 60 / 1000 中收敛为唯一等效系数 C_eff。")
        }

        Section {
            Text("操作建议：找一段开阔路面，点击开始后可锁屏放车把/兜里，在 15~50 km/h 至少两个不同速度段各匀速骑行 10 秒，骑满 300m 以上再点结束。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if calibrationVM.isGPSRecording {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("稳态有效样本进度")
                            .font(.caption.bold())
                        Spacer()
                        Text("\(calibrationVM.gpsSteadySampleCount) / 20 点（建议）")
                            .font(.caption.monospacedDigit().bold())
                            .foregroundStyle(calibrationVM.gpsSteadySampleCount >= 20 ? .green : .cyan)
                    }
                    ProgressView(value: Double(min(20, calibrationVM.gpsSteadySampleCount)), total: 20.0)
                        .tint(calibrationVM.gpsSteadySampleCount >= 20 ? .green : .cyan)
                }
                .padding(.vertical, 2)

                LabeledContent("采集时长", value: String(format: "%.1f 秒", calibrationVM.gpsElapsedSeconds))
                LabeledContent("稳态有效 / 总配对", value: "\(calibrationVM.gpsSteadySampleCount) / \(calibrationVM.gpsTotalPairedAttempts) 次")
                LabeledContent(
                    "同步 GPS 轨迹",
                    value: String(
                        format: "%.0f m%@",
                        calibrationVM.gpsTrackDistanceMeters,
                        calibrationVM.gpsTrackDistanceMeters >= 200 ? "（已达交叉校验门槛）" : "（≥200m 开启里程校验）"
                    )
                )
                LabeledContent("累计电机转数", value: String(format: "%.1f 转", calibrationVM.gpsTotalMotorRevolutions))

                if let estC = calibrationVM.gpsLiveEstimatedC {
                    LabeledContent("实时等效 C 估计") {
                        Text(String(format: "%.4f m", estC))
                            .font(.headline.bold().monospacedDigit())
                            .foregroundStyle(.green)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.cyan)
                    Text(calibrationVM.gpsLastRejectHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button(role: .destructive) {
                    if calibrationVM.stopGPSCalibration() != nil {
                        gpsErrorHint = nil
                    } else {
                        gpsErrorHint = "稳态有效样本不足 5 个（需车速 ≥12 km/h、GPS 精度 ≤15m、保持 1.5 秒以上匀速且连接控制器蓝牙）。可导出 CSV 排查剔除原因。"
                    }
                } label: {
                    Label("结束骑行 · 统计诊断并计算 C", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                if !garageVM.controllerState.isConnected {
                    Text("提示：当前未连接电机控制器蓝牙，点击开始后将自动发起扫描连接。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Button {
                    gpsErrorHint = nil
                    copiedCSVNotice = false
                    calibrationVM.startGPSCalibration()
                } label: {
                    Label("开始 GPS 骑行校准（支持锁屏采集）", systemImage: "location.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
            }

            if let gpsErrorHint {
                Text(gpsErrorHint)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if !calibrationVM.isGPSRecording && calibrationVM.lastGPSResult == nil && calibrationVM.gpsHasExportableSamples {
                Button {
                    UIPasteboard.general.string = calibrationVM.exportGPSSamplesCSV()
                    copiedCSVNotice = true
                } label: {
                    Label(copiedCSVNotice ? "已复制原始采样 CSV" : "复制原始对账样本 CSV（查看剔除原因）", systemImage: "doc.on.doc")
                }
            }
        } header: {
            Text("步骤 1：稳态巡航采集（自动剔除加减速与漂移）")
        }

        if let res = calibrationVM.lastGPSResult {
            gpsResultSection(res)
        }
    }

    private var liveComparisonPanel: some View {
        let ctrlRPM = telemetryVM.snapshot.motorRPM ?? calibrationVM.gpsLiveRPM
        let ctrlSpeed = telemetryVM.snapshot.motorRPM.map {
            Double(max(0, $0)) * activeCalibration.circumferenceMeters * 60.0 / 1000.0
        } ?? calibrationVM.gpsLiveControllerSpeedKmh
        let gps = telemetryVM.latestGPS
        let gpsValid = gps?.hasValidFix ?? false
        let gpsSpeed = gpsValid ? (gps?.speedKmh ?? 0) : 0
        let gpsAcc = gps?.horizontalAccuracy ?? -1

        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("控制器当前算速")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(garageVM.controllerState.isConnected ? String(format: "%.1f km/h", ctrlSpeed) : "--")
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(.cyan)
                    Text("\(ctrlRPM) rpm")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    Text("手机 GPS 速度")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(gpsValid ? String(format: "%.1f km/h", gpsSpeed) : "等待定位")
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(gpsValid ? .green : .orange)
                    Text(gpsAcc > 0 ? String(format: "精度 ±%.0f m", gpsAcc) : "请移至室外")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            if garageVM.controllerState.isConnected && gpsValid && gpsSpeed >= 8.0 && ctrlRPM >= 100 {
                let diffKmh = ctrlSpeed - gpsSpeed
                let diffPct = (ctrlSpeed / max(0.1, gpsSpeed) - 1.0) * 100.0
                let instantC = gpsSpeed * 1000.0 / (60.0 * Double(ctrlRPM))
                HStack {
                    Text(String(format: "实时偏差：%+.1f km/h (%+.1f%%)", diffKmh, diffPct))
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(abs(diffPct) > 6.0 ? .orange : .green)
                    Spacer()
                    Text(String(format: "瞬时反推 C≈%.3fm", instantC))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func gpsResultSection(_ res: GPSSpeedCalibrator.Result) -> some View {
        let badgeColor: Color = switch res.confidence {
        case .high: .green
        case .medium: .orange
        case .low: .red
        }

        Section("步骤 2：根因诊断与三重交叉验证") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(res.confidence.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(badgeColor.opacity(0.22), in: Capsule())
                        .foregroundStyle(badgeColor)
                    Text(res.diagnosisTitle)
                        .font(.subheadline.bold())
                }
                Text(res.diagnosisDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)

            LabeledContent("推荐等效系数 C_eff") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.4f m", res.recommendedCircumferenceM))
                        .font(.headline.bold().monospacedDigit())
                        .foregroundStyle(badgeColor)
                    Text(String(format: "相对当前 %.4fm (%+.1f%%)", res.previousCircumferenceM, res.changePercent))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("① IQR 去极值中位数", value: String(format: "%.4f m（离散 %.1f%%）", res.medianCircumferenceM, res.relativeSpreadPercent))
            LabeledContent("② 线性拟合 C_ols / R²", value: String(format: "%.4f m · R²=%.3f（截距 %+.1f）", res.olsCircumferenceM, res.rSquared, res.interceptKmh))

            if let distC = res.distanceCircumferenceM, let agree = res.distanceAgreementPercent {
                LabeledContent("③ 轨迹里程积分 C_dist", value: String(format: "%.4f m（偏差 %.1f%%）", distC, agree))
            } else {
                LabeledContent("③ 轨迹里程积分 C_dist", value: String(format: "同步轨迹 %.0fm（需 ≥200m）", res.gpsTrackDistanceMeters))
            }

            LabeledContent("样本统计", value: String(format: "稳态 %d / 原始 %d 点 · %.0f 秒", res.steadySampleCount, res.totalRawSampleCount, res.durationSeconds))

            if !res.speedBands.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("分速段对账明细（验证全速域是否恒定比例）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    ForEach(res.speedBands) { band in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(band.label) (\(band.sampleCount)点)")
                                    .font(.caption.bold())
                                Text(String(format: "均转 %.0f rpm · 原算速 %.1f → GPS %.1f", band.meanRPM, band.meanOldControllerSpeed, band.meanGPSSpeed))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(String(format: "C=%.4f", band.medianCircumferenceM))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.vertical, 2)
            }

            Button {
                AppHaptics.notify(.success)
                calibrationVM.applyGPSResult(res)
                dismiss()
            } label: {
                Label(
                    res.confidence == .low
                        ? String(format: "仍要应用 C = %.4f m（低置信不推荐）", res.recommendedCircumferenceM)
                        : String(format: "一键应用等效系数 C = %.4f m", res.recommendedCircumferenceM),
                    systemImage: "checkmark.circle.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(res.confidence == .low ? .orange : .green)

            if calibrationVM.gpsHasExportableSamples {
                ShareLink(
                    item: calibrationVM.exportGPSSamplesCSV(),
                    preview: SharePreview("eridedash_gps_calibration.csv")
                ) {
                    Label("导出原始对账样本 CSV（分享/存文件）", systemImage: "square.and.arrow.up")
                }

                Button {
                    UIPasteboard.general.string = calibrationVM.exportGPSSamplesCSV()
                    copiedCSVNotice = true
                } label: {
                    Label(copiedCSVNotice ? "已复制原始 CSV 到剪贴板" : "复制原始对账样本 CSV", systemImage: "doc.on.doc")
                }
            }
        }
    }

    // MARK: - Mode 1: 100m 直线标定

    @ViewBuilder
    private var manual100mSections: some View {
        Section("标定原理（第一性物理真值）") {
            Text("在地面量一段已知直线距离 D（例如 100m 跑道或卷尺标定段），骑行通过并积分电机总转数 R，即可算出本车在真实胎压与载重下的等效滚动周长 C = D ÷ R。")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("当前生效系数 C", value: String(format: "%.4f m", activeCalibration.circumferenceMeters))
            LabeledContent("100/90-10 几何理论值", value: String(format: "%.4f m", CircumferenceCalibrator.geometricCircumference100_90_10))
            LabeledContent("控制器连接状态", value: garageVM.controllerState.statusText)
        }

        Section("步骤 1：设定已知距离并骑行采集") {
            HStack {
                Text("已知直线距离 D (米)")
                Spacer()
                TextField("100", text: $distanceText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
            }

            if calibrationVM.isManualRecording {
                LabeledContent("实时转速", value: "\(calibrationVM.manualLastRPM) rpm")
                LabeledContent("采样帧数", value: "\(calibrationVM.manualSampleCount) 帧")
                LabeledContent("已记录时长", value: String(format: "%.1f 秒", calibrationVM.manualElapsedSeconds))
                LabeledContent("累计电机转数 R", value: String(format: "%.2f 转", calibrationVM.manualAccumulatedRevolutions))

                Button(role: .destructive) {
                    let d = Double(distanceText) ?? 100.0
                    if calibrationVM.stopManual100m(knownDistanceMeters: d) != nil {
                        manualErrorHint = nil
                    } else {
                        manualErrorHint = "有效转数不足（需连接控制器蓝牙并在负载下骑行通过距离 D）"
                    }
                } label: {
                    Label("到达终点 · 停止并计算 C", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    manualErrorHint = nil
                    calibrationVM.startManual100m()
                } label: {
                    Label("在起点就绪 · 开始积分记录", systemImage: "record.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
            }

            if let manualErrorHint {
                Text(manualErrorHint)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }

        if let res = calibrationVM.manualResult {
            Section("步骤 2：标定结果") {
                LabeledContent("已知距离 D", value: String(format: "%.2f m", res.knownDistanceMeters))
                LabeledContent("累计转数 R", value: String(format: "%.2f 转", res.totalRevolutions))
                LabeledContent("采样帧 / 时长", value: String(format: "%d 帧 / %.1fs", res.sampleCount, res.durationSeconds))
                LabeledContent("实测等效周长 C") {
                    Text(String(format: "%.4f m", res.computedCircumferenceMeters))
                        .font(.headline.bold().monospacedDigit())
                        .foregroundStyle(.green)
                }
                LabeledContent("相对几何理论偏差", value: String(format: "%+.1f%%", res.diffVsGeometricPercent))

                Button {
                    AppHaptics.notify(.success)
                    calibrationVM.applyManualResult(res)
                    dismiss()
                } label: {
                    Label("一键应用此等效周长 C", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
    }
}
