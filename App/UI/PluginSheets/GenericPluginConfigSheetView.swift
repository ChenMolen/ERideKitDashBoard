import CoreFoundation
import ERideDomain
import Foundation
import SwiftUI

/// 通用插件参数与连接配置页（用于 Phase 2 各槽位插件的动态配置路由与 JSON 参数持久化）。
struct GenericPluginConfigSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject private var scannerStore: BLEScannerStore
    @ObservedObject var telemetryVM: TelemetryViewModel
    let pluginID: String
    let slotKind: PluginSlotKind
    let isPushed: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var jsonText: String = ""
    @State private var showBLEScanner: Bool = false
    @State private var saveFeedbackMessage: String?
    @State private var showKeyValueSummary: Bool = true
    @State private var suppressNextFeedbackClear: Bool = false

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        pluginID: String,
        slotKind: PluginSlotKind,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.scannerStore = garageVM.scannerStore
        self.telemetryVM = telemetryVM
        self.pluginID = pluginID
        self.slotKind = slotKind
        self.isPushed = isPushed
    }

    private var descriptor: PluginSettingsDescriptor? {
        PluginRegistry.descriptor(for: pluginID)
    }

    private var effectiveSlotKind: PluginSlotKind {
        descriptor?.slotKind ?? slotKind
    }

    private var bleSlotID: BLESlotID? {
        switch effectiveSlotKind {
        case .vehicleHead: return .vehicleHead
        case .motorController: return .controller
        case .batteryAndRange: return .batteryBMS
        case .displayOutput: return nil
        }
    }

    private var validationResult: Result<Data, Error> {
        garageVM.validatePluginConfigJSON(jsonText)
    }

    private var isJSONValid: Bool {
        if case .success = validationResult { return true }
        return false
    }

    private var validationErrorText: String? {
        if case .failure(let error) = validationResult {
            return error.localizedDescription
        }
        return nil
    }

    private var parsedEntries: [(key: String, value: String)] {
        guard case .success(let normalizedData) = validationResult,
              let dict = (try? JSONSerialization.jsonObject(with: normalizedData)) as? [String: Any] else {
            return []
        }
        return dict.keys.sorted().map { key in
            (key: key, value: Self.formatJSONValue(dict[key]))
        }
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
            Section("插件信息") {
                LabeledContent("插件名称", value: descriptor?.displayName ?? pluginID)
                LabeledContent("插件 ID") {
                    Text(pluginID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("所属槽位", value: effectiveSlotKind.displayName)
                if let summary = descriptor?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if descriptor?.supportsBLEScanning == true, let bleSlot = bleSlotID {
                bleSection(for: bleSlot)
            }

            if effectiveSlotKind == .displayOutput {
                displayStatsSection
            }

            Section {
                TextEditor(text: $jsonText)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 180)
                    .onChange(of: jsonText) { _ in
                        if suppressNextFeedbackClear {
                            suppressNextFeedbackClear = false
                        } else {
                            saveFeedbackMessage = nil
                        }
                    }

                if let errorText = validationErrorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let saveFeedbackMessage {
                    Label(saveFeedbackMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                HStack(spacing: 10) {
                    Button("保存参数") {
                        saveJSON()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isJSONValid)

                    Button("格式化") {
                        formatJSONInEditor()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!isJSONValid)

                    Spacer()

                    Button("恢复默认", role: .destructive) {
                        resetToDefault()
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            } header: {
                Text("参数配置 (JSON)")
            } footer: {
                Text("参数保存至当前车辆配置的 pluginConfigs[\"\(pluginID)\"]，并立即热重载到对应插件。")
            }

            if !parsedEntries.isEmpty {
                Section {
                    DisclosureGroup("已解析参数预览（\(parsedEntries.count) 项）", isExpanded: $showKeyValueSummary) {
                        ForEach(parsedEntries, id: \.key) { entry in
                            LabeledContent(entry.key) {
                                Text(entry.value)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
        .navigationTitle(descriptor?.displayName ?? pluginID)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            reloadFromProfile()
        }
        .onChange(of: garageVM.activeProfileID) { _ in
            reloadFromProfile()
        }
        .sheet(isPresented: $showBLEScanner) {
            if let bleSlot = bleSlotID {
                BLEScannerSheetView(
                    garageVM: garageVM,
                    telemetryVM: telemetryVM,
                    slot: bleSlot,
                    isPushed: false
                )
            }
        }
    }

    @ViewBuilder
    private func bleSection(for slot: BLESlotID) -> some View {
        let boundID = garageVM.boundPeripheralID(for: slot)
        let boundName = garageVM.boundPeripheralName(for: slot)
        let isScanning = scannerStore.scanningSlots.contains(slot)

        Section("蓝牙连接与绑定") {
            HStack {
                Circle()
                    .fill(bleDotColor(for: slot))
                    .frame(width: 10, height: 10)
                Text(bleStatusText(for: slot))
                    .font(.subheadline.bold())
                Spacer()
                Button(isBLEIdle(for: slot) ? "开始连接" : "断开") {
                    AppHaptics.selection()
                    garageVM.toggleSlotConnection(slot: slot)
                }
                .buttonStyle(.borderedProminent)
                .tint(isBLEIdle(for: slot) ? .cyan : .red)
                .controlSize(.small)
            }

            if let boundID {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已绑定：\(boundName.isEmpty ? slot.displayName : boundName)")
                            .font(.caption.weight(.semibold))
                        Text(boundID.uuidString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("忘记", role: .destructive) {
                        AppHaptics.notify(.warning)
                        garageVM.forgetBoundPeripheral(slot: slot)
                    }
                    .controlSize(.small)
                }
            } else {
                Text("尚未绑定蓝牙设备")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                AppHaptics.selection()
                showBLEScanner = true
            } label: {
                LabeledContent("扫描与绑定蓝牙设备") {
                    Text(isScanning ? "扫描中…" : "打开扫描器")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private var displayStatsSection: some View {
        Section("投屏状态") {
            let stats = telemetryVM.displayStats
            LabeledContent("状态", value: stats.statusMessage)
            LabeledContent("实测帧率", value: String(format: "%.1f FPS", stats.actualFPS))
            if let rtt = stats.rttMs {
                LabeledContent("网络 RTT", value: String(format: "%.0f ms", rtt))
            }
            LabeledContent("已发帧 / 拥塞跳帧", value: "\(stats.framesSent) / \(stats.skippedCongestionFrames)")
            if stats.portConflictDetected {
                Label("检测到端口被占用，请关闭冲突进程或启用端口抢占", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func reloadFromProfile() {
        let loaded = garageVM.pluginConfigJSONText(for: pluginID)
        if loaded != jsonText {
            suppressNextFeedbackClear = false
            jsonText = loaded
        }
        saveFeedbackMessage = nil
    }

    private func saveJSON() {
        do {
            try garageVM.savePluginConfigJSON(jsonText, for: pluginID)
            let formatted = garageVM.pluginConfigJSONText(for: pluginID)
            if formatted != jsonText {
                suppressNextFeedbackClear = true
                jsonText = formatted
            }
            saveFeedbackMessage = "参数已保存"
            AppHaptics.notify(.success)
        } catch {
            saveFeedbackMessage = nil
            AppHaptics.notify(.error)
        }
    }

    private func formatJSONInEditor() {
        guard case .success(let normalized) = validationResult,
              let obj = try? JSONSerialization.jsonObject(with: normalized),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let formatted = String(data: pretty, encoding: .utf8) else {
            return
        }
        if formatted != jsonText {
            suppressNextFeedbackClear = false
            jsonText = formatted
        }
        AppHaptics.selection()
    }

    private func resetToDefault() {
        garageVM.resetPluginConfigToDefault(for: pluginID)
        let formatted = garageVM.pluginConfigJSONText(for: pluginID)
        if formatted != jsonText {
            suppressNextFeedbackClear = true
            jsonText = formatted
        }
        saveFeedbackMessage = "已恢复默认参数"
        AppHaptics.notify(.warning)
    }

    private func bleState(for slot: BLESlotID) -> BLELinkSessionState {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadState
        case .controller: return garageVM.controllerState
        case .batteryBMS: return garageVM.batteryState
        }
    }

    private func bleStatusText(for slot: BLESlotID) -> String {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadStatusText
        case .controller: return garageVM.controllerState.statusText
        case .batteryBMS: return garageVM.batteryState.statusText
        }
    }

    private func bleDotColor(for slot: BLESlotID) -> Color {
        if slot == .vehicleHead && garageVM.vehicleHeadAuthenticated {
            return .green
        }
        switch bleState(for: slot) {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }

    private func isBLEIdle(for slot: BLESlotID) -> Bool {
        bleState(for: slot) == .idle
    }

    private static func formatJSONValue(_ value: Any?) -> String {
        guard let value else { return "null" }
        if value is NSNull {
            return "null"
        }
        if let str = value as? String {
            return "\"\(str)\""
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        if let arr = value as? [Any] {
            return "[\(arr.count) 项]"
        }
        if let dict = value as? [String: Any] {
            return "{\(dict.count) 个字段}"
        }
        return String(describing: value)
    }
}
