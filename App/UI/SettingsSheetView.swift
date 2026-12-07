import ERideCore
import ERideDomain
import SwiftUI
import UIKit

/// 纯全局 App 偏好设置页：
/// 仅管理外观、归档本地通知、后台保活与定位/IMU、HTTP 网页预览与脱敏诊断日志；
/// 所有车辆硬件配置归属于「车库」Tab。
struct SettingsSheetView: View {
    @ObservedObject var sessionVM: SessionViewModel
    let telemetryVM: TelemetryViewModel
    let navigationVM: NavigationViewModel
    let historyVM: HistoryViewModel
    @Environment(\.dismiss) private var dismiss

    let isEmbeddedInTab: Bool

    @State private var portText: String = "8080"

    init(
        sessionVM: SessionViewModel,
        telemetryVM: TelemetryViewModel,
        navigationVM: NavigationViewModel,
        historyVM: HistoryViewModel,
        isEmbeddedInTab: Bool = false
    ) {
        self.sessionVM = sessionVM
        self.telemetryVM = telemetryVM
        self.navigationVM = navigationVM
        self.historyVM = historyVM
        self.isEmbeddedInTab = isEmbeddedInTab
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("显示外观", selection: Binding(
                        get: { sessionVM.appearanceMode },
                        set: { sessionVM.setAppearanceMode($0) }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("有效行程归档通知", isOn: Binding(
                        get: { sessionVM.archiveNotificationEnabled },
                        set: { sessionVM.setArchiveNotificationEnabled($0) }
                    ))
                    Toggle("锁屏与后台保持运行", isOn: Binding(
                        get: { sessionVM.keepAliveEnabled },
                        set: { sessionVM.setKeepAliveEnabled($0) }
                    ))
                    Toggle("硬件断连时启用 GPS 兜底测速", isOn: Binding(
                        get: { sessionVM.gpsFallbackEnabled },
                        set: { sessionVM.setGPSFallbackEnabled($0) }
                    ))
                } header: {
                    Text("行程与后台运行")
                } footer: {
                    Text("仅在真正归档有效行程时发送一条本地通知；被五态防误触丢弃的原地擦车或短碎片严格 0 通知。")
                }

                Section("手机传感器与定位权限") {
                    Button("校准手机水平姿态（IMU 零点）") {
                        AppHaptics.selection()
                        sessionVM.calibrateIMUZero()
                    }
                    Button("申请「始终允许」后台定位权限") {
                        sessionVM.requestAlwaysLocation()
                    }
                }

                SettingsWeatherSection(navigationVM: navigationVM)

                Section {
                    Toggle("开启本地网页预览", isOn: Binding(
                        get: { sessionVM.httpPreviewEnabled },
                        set: { sessionVM.setHTTPPreviewEnabled($0) }
                    ))

                    HStack {
                        Text("监听端口")
                        Spacer()
                        TextField("8080", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .onSubmit { applyPort() }
                        Button("应用") { applyPort() }
                            .font(.caption.bold())
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }

                    if let url = sessionVM.httpPreviewURLString {
                        HStack {
                            Text("访问地址")
                            Spacer()
                            Text(url)
                                .font(.caption.monospaced())
                                .foregroundStyle(Color.accentColor)
                                .textSelection(.enabled)
                        }
                        Button("复制预览地址") {
                            UIPasteboard.general.string = url
                            AppHaptics.notify(.success)
                            sessionVM.bannerNotice = "已复制局域网预览地址：\(url)"
                        }
                    }
                } header: {
                    Text("局域网 HTTP 预览控制台")
                } footer: {
                    Text("默认关闭以节省后台电量；同源控制台自动注入随机会话 Token，所有变更请求强制 POST + X-Ride-Token 鉴权。")
                }

                Section("诊断与脱敏日志") {
                    NavigationLink {
                        DiagnosticLogViewerView(historyVM: historyVM)
                    } label: {
                        LabeledContent("查看与导出脱敏运行日志", value: "已自动屏蔽密钥")
                    }
                }

                Section("安全与开源许可") {
                    Text("• 蓝牙仅以只读或白名单开屏模式通信，不修改控制器动力或限速参数。\n• 配对凭证与导航 Key 仅保存在本机 Keychain，日志自动脱敏绝不上传。\n• 骑行中请专注路况，切勿低头操作手机。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    LabeledContent("版本", value: "ERideDash 1.0.0 (GPL-3.0-or-later)")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .onAppear {
                portText = "\(sessionVM.httpPreviewPort)"
            }
        }
    }

    private func applyPort() {
        guard let raw = UInt16(portText.trimmingCharacters(in: .whitespaces)),
              (1024...65535).contains(Int(raw)) else {
            portText = "\(sessionVM.httpPreviewPort)"
            return
        }
        sessionVM.setHTTPPreviewPort(raw)
        AppHaptics.selection()
    }
}

/// 隔离天气与高德 Key 状态的独立叶子区块，避免导航定位刷新引起整页设置重绘。
private struct SettingsWeatherSection: View {
    @ObservedObject var navigationVM: NavigationViewModel

    var body: some View {
        Section {
            Toggle("高德实时下雨 / 雨具提醒", isOn: Binding(
                get: { navigationVM.weatherAlertEnabled },
                set: { navigationVM.setWeatherAlertEnabled($0) }
            ))
            LabeledContent("当前天气状态") {
                weatherStatusText
            }
        } header: {
            Text("天气提醒")
        } footer: {
            Text("复用「导航」Tab 配置的高德 Web 服务 Key，每 15 分钟自动检查降水。")
        }
    }

    @ViewBuilder
    private var weatherStatusText: some View {
        let w = navigationVM.weatherReading
        if !navigationVM.amapKeyConfigured {
            Text("需先在「导航」配置高德 Key")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if w.hasData {
            let tempStr = w.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
            let alertTag = w.alertLevel >= .rainingNow
                ? "（降雨告警）"
                : (w.alertLevel == .rainLater ? "（雨具提醒）" : "")
            Text("\(w.conditionText)\(tempStr)\(alertTag)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(w.alertLevel > .none ? .orange : .secondary)
        } else {
            Text("等待定位后自动获取")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 独立脱敏诊断日志查看与导出页。
private struct DiagnosticLogViewerView: View {
    @ObservedObject var historyVM: HistoryViewModel
    @State private var copyToast: String?
    @State private var showClearConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            if let copyToast {
                Text(copyToast)
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                    .padding(.vertical, 6)
            }

            HStack {
                Button("复制全部日志") {
                    UIPasteboard.general.string = historyVM.exportLogsText()
                    AppHaptics.notify(.success)
                    copyToast = "已复制脱敏诊断日志到剪贴板"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("刷新") {
                    historyVM.refreshLogs()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text("共 \(historyVM.logEntries.count) 条")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button("清空", role: .destructive) {
                    showClearConfirm = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(historyVM.logEntries.isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            List(historyVM.logEntries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.category)
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Text(entry.timestamp, style: .time)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.message)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                }
            }
            .listStyle(.insetGrouped)
        }
        .navigationTitle("脱敏诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !historyVM.logEntries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: historyVM.exportLogsText(), subject: Text("ERideDash 脱敏诊断日志")) {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .onAppear {
            historyVM.refreshLogs()
        }
        .confirmationDialog("清空全部诊断日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) {
                AppHaptics.notify(.warning)
                historyVM.clearLogs()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除本机缓存的运行日志，不影响骑行记录。")
        }
    }
}
