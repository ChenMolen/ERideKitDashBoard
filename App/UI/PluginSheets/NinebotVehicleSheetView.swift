import ERideDomain
import PluginVehicleNinebot
import SwiftUI
import UIKit

/// 九号车机蓝牙配对与管理页（Slot 1）：
/// - 运行期仅只读连接（含 `0x23:0x71` 开屏与 `0.1W` 寄存器适配）
/// - 配对向导物理隔离在短生命周期 `NinebotPairingSession`（Release 可用，含二次确认 + 按 P 键引导 + 旧版凭证 JSON 导入导出）
/// - 原始帧探针 (`sendRawHex`) 严格位于 `#if DEBUG`
struct NinebotVehicleSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject private var scannerStore: BLEScannerStore
    @ObservedObject var telemetryVM: TelemetryViewModel
    @Environment(\.dismiss) private var dismiss
    let isPushed: Bool

    @State private var nameOverride: String = ""
    @State private var useDefaultEmptyKey1: Bool = false
    @State private var pwdInput: String = ""
    @State private var identInput: String = ""
    @State private var showAllLogs: Bool = false
    @State private var showAdvancedDetails: Bool = false
    @State private var showRawRegisters: Bool = false
    @State private var showPairConfirmAlert: Bool = false
    @State private var showClearCredAlert: Bool = false
    @State private var exportedCredential: NinebotCredential?
    @State private var bannerMessage: String?

    #if DEBUG
    @State private var showRawProbe: Bool = false
    @State private var rawHexInput: String = ""
    #endif

    init(garageVM: GarageViewModel, telemetryVM: TelemetryViewModel, isPushed: Bool = false) {
        self.garageVM = garageVM
        self.scannerStore = garageVM.scannerStore
        self.telemetryVM = telemetryVM
        self.isPushed = isPushed
    }

    private var config: NinebotVehicleConfig {
        guard let profile = garageVM.activeProfile else { return NinebotVehicleConfig() }
        return NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
    }

    private var activeKey1: String {
        let trimmed = nameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if useDefaultEmptyKey1 { return "" }
        return garageVM.pairingDeviceName
    }

    private var isPwdValid16Bytes: Bool {
        NinebotHex.decode(pwdInput)?.count == 16
    }

    private var isScanning: Bool {
        scannerStore.scanningSlots.contains(.vehicleHead)
    }

    private var ninebotDevices: [BLEDiscoveredPeripheral] {
        _ = scannerStore.allDiscoveredPeripherals
        return garageVM.partitionedPeripherals(for: .vehicleHead).recommended
    }

    var body: some View {
        if isPushed {
            listBody
        } else {
            NavigationStack {
                listBody
            }
        }
    }

    private var listBody: some View {
        List {
            if let bannerMessage {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.cyan)
                        Text(bannerMessage)
                            .font(.caption)
                        Spacer()
                        Button {
                            self.bannerMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            statusAndCredentialSection
            tftAndConfigSection
            scanSection
            pairingWorkbenchSection
            if let cred = exportedCredential {
                exportedCredentialSection(cred)
            }
            if garageVM.vehicleHeadAuthenticated || telemetryVM.ninebotTelemetry.successfulReads > 0 {
                telemetrySection
            }
            #if DEBUG
            rawProbeDebugSection
            #endif
            pairingLogSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("九号车机蓝牙")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Button(isScanning ? "停扫" : "扫描") {
                        if isScanning {
                            garageVM.stopScan(for: .vehicleHead)
                        } else {
                            garageVM.startScan(for: .vehicleHead)
                        }
                    }
                    if !isPushed {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .onAppear {
            if let saved = garageVM.loadNinebotCredential() {
                exportedCredential = saved
                if nameOverride.isEmpty { nameOverride = saved.btName }
                if pwdInput.isEmpty { pwdInput = saved.pwdHex }
                if identInput.isEmpty { identInput = saved.ident }
            }
        }
        .onDisappear {
            garageVM.stopScan(for: .vehicleHead)
            if garageVM.pairingInProgress || garageVM.pairingBusy {
                garageVM.releasePairingSession()
            }
            #if DEBUG
            garageVM.stopDebugProbeSession()
            #endif
        }
        .alert("确认开始新配对？", isPresented: $showPairConfirmAlert) {
            Button("取消", role: .cancel) {}
            Button("确认配对", role: .destructive) {
                Task { await runPairNewPassword() }
            }
        } message: {
            Text("新配对会发送 0x5C 覆盖车上旧蓝牙密码，官方「九号出行」下次需重新配对。确认继续，并在提示后短按车上 P 键？")
        }
        .alert("清除本地配对凭证？", isPresented: $showClearCredAlert) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                garageVM.clearNinebotCredential()
                exportedCredential = nil
                pwdInput = ""
                bannerMessage = "已清除本地凭证"
            }
        } message: {
            Text("仅删除手机里的保存记录，不影响车辆本身。")
        }
    }

    // MARK: - Section 1: Status & Credential

    private var statusAndCredentialSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(garageVM.vehicleHeadStatusText)
                        .font(.subheadline.bold())
                    Text(garageVM.vehicleHeadCredentialSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if garageVM.vehicleHeadState != .idle {
                    Button("断开", role: .destructive) {
                        garageVM.toggleSlotConnection(slot: .vehicleHead)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if garageVM.vehicleHeadCredentialConfigured {
                    Button("连接") {
                        garageVM.toggleSlotConnection(slot: .vehicleHead)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .controlSize(.small)
                }
            }

            Toggle("打开 App 自动连接", isOn: Binding(
                get: { config.autoConnect },
                set: { val in garageVM.updateNinebotConfig { $0.autoConnect = val } }
            ))
            .disabled(!garageVM.vehicleHeadCredentialConfigured)

            Button {
                importFromClipboard()
            } label: {
                Label("从剪贴板导入凭证或密码", systemImage: "doc.on.clipboard")
            }

            if garageVM.hasLegacyKeychainNinebotCredential() {
                Button {
                    do {
                        let cred = try garageVM.importLegacyKeychainNinebotCredential()
                        exportedCredential = cred
                        pwdInput = cred.pwdHex
                        if !cred.btName.isEmpty { nameOverride = cred.btName }
                        bannerMessage = "✅ 已迁移旧版 LingboDashBoard 保存的九号凭证"
                    } catch {
                        bannerMessage = "迁移失败：\(error.localizedDescription)"
                    }
                } label: {
                    Label("从旧版 LingboDashBoard 导入凭证", systemImage: "tray.and.arrow.down.fill")
                }
            }

            if garageVM.vehicleHeadCredentialConfigured {
                Button(role: .destructive) {
                    showClearCredAlert = true
                } label: {
                    Label("清除本地凭证", systemImage: "trash")
                }
            }
        } header: {
            Text("连接状态")
        } footer: {
            Text("操作顺序：先彻底关闭官方「九号出行」→ 下方扫描并点你的车 → 一键检测并配对（或从剪贴板导入 JSON 凭证）。")
        }
    }

    // MARK: - Section 2: TFT Wake & Bus Config

    private var tftAndConfigSection: some View {
        Section {
            Toggle("自动唤醒仪表开屏 (0x23:0x71)", isOn: Binding(
                get: { config.tftWakeEnabled },
                set: { val in garageVM.updateNinebotConfig { $0.tftWakeEnabled = val } }
            ))

            Picker("开屏模式", selection: Binding(
                get: { config.tftProjectionMode },
                set: { val in garageVM.updateNinebotConfig { $0.tftProjectionMode = val } }
            )) {
                ForEach(NinebotTFTProjectionMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("重新开机自动重投", isOn: Binding(
                get: { config.autoReprojectOnPowerOn },
                set: { val in garageVM.updateNinebotConfig { $0.autoReprojectOnPowerOn = val } }
            ))
            .disabled(!config.tftWakeEnabled)

            Toggle("同步原厂浮层浅/深色主题", isOn: Binding(
                get: { config.nativeOverlaySyncEnabled },
                set: { val in garageVM.updateNinebotConfig { $0.nativeOverlaySyncEnabled = val } }
            ))

            Picker("总线寄存器预设", selection: Binding(
                get: { config.preset },
                set: { preset in
                    garageVM.updateNinebotConfig { cfg in
                        cfg.preset = preset
                        cfg.registerTable = preset.defaultRegisterTable
                        cfg.bleBoardAddr = cfg.registerTable.bleBoard
                    }
                }
            )) {
                ForEach(NinebotVehiclePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("功率寄存器 0x01:0xBD 解码", selection: Binding(
                get: { config.powerDecodingMode },
                set: { mode in garageVM.updateNinebotConfig { $0.powerDecodingMode = mode } }
            )) {
                ForEach(NinebotPowerDecodingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            if telemetryVM.vehicleHeadKeepaliveReplies > 0 {
                LabeledContent("车机心跳应答", value: "\(telemetryVM.vehicleHeadKeepaliveReplies) 次")
            }
        } header: {
            Text("开屏与总线适配")
        } footer: {
            Text("如遇九号车机读取功率偏大 10 倍（SPD 换电/部分车型固件），请将功率解码切为「SPD 兼容 (u16 × 0.1W)」。")
        }
    }

    // MARK: - Section 3: Pairing Scan

    private var scanSection: some View {
        Section {
            HStack {
                Button {
                    if isScanning {
                        garageVM.stopScan(for: .vehicleHead)
                    } else {
                        garageVM.startScan(for: .vehicleHead)
                    }
                } label: {
                    Label(isScanning ? "停止扫描" : "扫描附近车辆", systemImage: isScanning ? "stop.circle" : "magnifyingglass")
                }
                Spacer()
                Button("查系统已连") {
                    garageVM.refreshSystemConnected(for: .vehicleHead)
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if ninebotDevices.isEmpty {
                Text("给车通电后点「扫描附近车辆」；若搜不到，点右侧「查系统已连」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ninebotDevices.prefix(15)) { dev in
                    let adv = dev.manufacturerData.flatMap { NinebotAdvInfo.parse($0, rssi: dev.rssi) }
                    Button {
                        Task { await connectDeviceForPairing(dev) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(dev.name)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.primary)
                                    if adv != nil {
                                        Text("九号")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.cyan.opacity(0.22), in: Capsule())
                                            .foregroundStyle(.cyan)
                                    }
                                    if dev.isSystemConnected {
                                        Text("系统已连")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.22), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                }
                                Text(adv?.summary ?? "信号 \(dev.rssi)dBm")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if garageVM.pairingConnectedID == dev.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .disabled(garageVM.pairingBusy)
                }
            }
        } header: {
            Text("第一步：选择车辆进入配对会话")
        }
    }

    // MARK: - Section 4: Isolated Pairing Workbench

    private var pairingWorkbenchSection: some View {
        let pairingConnected = garageVM.pairingConnectedID != nil
        return Section {
            Button {
                Task { await runAutoProbe() }
            } label: {
                Label("一键检测车机", systemImage: "wand.and.rays")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .disabled(garageVM.pairingBusy || !pairingConnected)

            HStack {
                Text("密码")
                    .font(.caption)
                    .frame(width: 44, alignment: .leading)
                TextField("粘贴密码，或点下方随机生成", text: $pwdInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption.monospaced())
                Button("粘贴") {
                    if let s = UIPasteboard.general.string {
                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let cred = NinebotCredential.parseJSON(trimmed) {
                            applyImportedCredential(cred)
                        } else {
                            pwdInput = trimmed
                        }
                    }
                }
                .font(.caption)
            }

            Button {
                Task { await runVerifyPassword() }
            } label: {
                Label("验证已有密码并保存", systemImage: "checkmark.shield.fill")
            }
            .disabled(garageVM.pairingBusy || !pairingConnected || !isPwdValid16Bytes)

            HStack {
                Button {
                    pwdInput = NinebotPairingSession.generateRandomPasswordHex()
                    bannerMessage = "已生成随机密码，点击右侧「新配对」并按车上 P 键"
                } label: {
                    Label("生成随机密码", systemImage: "dice")
                }
                .font(.caption)
                Spacer()
                Button {
                    showPairConfirmAlert = true
                } label: {
                    Label("新配对（按 P 键）", systemImage: "key.fill")
                        .foregroundStyle(.orange)
                }
                .font(.caption.bold())
                .disabled(garageVM.pairingBusy || !pairingConnected || !isPwdValid16Bytes)
            }

            DisclosureGroup("高级选项（通道与设备名）", isExpanded: $showAdvancedDetails) {
                if !garageVM.pairingAvailableChannels.isEmpty {
                    Picker("通信通道", selection: Binding(
                        get: { garageVM.pairingActiveChannel },
                        set: { garageVM.selectPairingChannel($0) }
                    )) {
                        ForEach(garageVM.pairingAvailableChannels) { ch in
                            Text(ch.shortTag).tag(ch)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Text("车辆蓝牙名")
                        .font(.caption)
                        .frame(width: 72, alignment: .leading)
                    TextField(garageVM.pairingDeviceName.isEmpty ? "自动读取" : garageVM.pairingDeviceName, text: $nameOverride)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                }

                if !garageVM.pairingNameCandidates.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("候选:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            ForEach(garageVM.pairingNameCandidates, id: \.self) { cand in
                                Button(cand) {
                                    nameOverride = cand
                                }
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(activeKey1 == cand ? Color.accentColor.opacity(0.22) : Color(.tertiarySystemFill), in: Capsule())
                            }
                        }
                    }
                }

                if !garageVM.pairingSNHex.isEmpty {
                    LabeledContent("车端 SN") {
                        Text(garageVM.pairingSNHex)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.green)
                    }
                }

                Button {
                    Task { await runPrecomm() }
                } label: {
                    Label("仅测当前通道（\(garageVM.pairingActiveChannel.shortTag)）", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(garageVM.pairingBusy || !pairingConnected)
            }
            .font(.caption)

            if garageVM.pairingBusy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在与车辆通信…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("第二步：独立配对向导（隔离 0x5C 会话）")
        } footer: {
            Text("连接配对会话会临时借用九号蓝牙租约，配对完成或关闭本页后自动释放并恢复只读运行。")
        }
    }

    // MARK: - Exported Credential

    private func exportedCredentialSection(_ cred: NinebotCredential) -> some View {
        Section("已保存凭证（可复制备份）") {
            LabeledContent("车辆蓝牙名", value: cred.btName.isEmpty ? "未命名" : cred.btName)
            LabeledContent("SN", value: cred.snHex.isEmpty ? "--" : cred.snHex)
            LabeledContent("密码", value: cred.pwdMasked)
            HStack {
                Button("复制凭证 JSON") {
                    UIPasteboard.general.string = cred.exportJSON
                    bannerMessage = "已复制凭证 JSON"
                }
                Spacer()
                Button("复制密码") {
                    UIPasteboard.general.string = cred.pwdHex
                    bannerMessage = "已复制密码"
                }
            }
            .font(.caption.bold())
        }
    }

    // MARK: - Live Telemetry

    private var telemetrySection: some View {
        let t = telemetryVM.ninebotTelemetry
        return Section("车机实时遥测") {
            LabeledContent("原厂电池电量") {
                Text(t.originalBatteryPercent.map { String(format: "%.0f%%", $0) } ?? "未读到")
                    .font(.subheadline.bold().monospacedDigit())
                    .foregroundStyle(t.originalBatteryPercent != nil ? .green : .secondary)
            }
            LabeledContent("原车预估续航") {
                Text(t.bestRangeKm.map { String(format: "%.1f km", $0) } ?? "--")
                    .font(.subheadline.monospacedDigit())
            }
            LabeledContent("车辆电源") {
                if let on = t.mainPowerOn {
                    Text(on ? "已开机" : "已熄火")
                        .font(.subheadline.bold())
                        .foregroundStyle(on ? .green : .orange)
                } else {
                    Text("--").foregroundStyle(.secondary)
                }
            }
            LabeledContent("参考电压") {
                Text(t.vehicleVoltageV.map { String(format: "%.2f V", $0) } ?? "--")
                    .font(.caption.monospacedDigit())
            }
            LabeledContent("原厂胎压 / 胎温 (0x04:0x8A)") {
                if t.tirePressure.hasSamples {
                    Text(t.tirePressure.detailedSummary)
                        .font(.caption.monospacedDigit().weight(t.tirePressure.hasAnyAlert ? .bold : .regular))
                        .foregroundStyle(t.tirePressure.hasAnyAlert ? .red : .primary)
                } else {
                    Text("未检测到传感器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("读取成功 / 超时", value: "\(t.successfulReads) / \(t.failedReads)")

            if !t.rawRegistersHex.isEmpty || t.disStatusRaw != nil {
                DisclosureGroup("原始寄存器数据", isExpanded: $showRawRegisters) {
                    if let dis = t.disStatusRaw {
                        LabeledContent("DIS 状态字") {
                            Text(String(format: "0x%04X", dis))
                                .font(.caption2.monospaced())
                        }
                    }
                    ForEach(t.rawRegistersHex.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key).font(.caption2.monospaced()).foregroundStyle(.cyan)
                            Spacer()
                            Text(t.rawRegistersHex[key] ?? "").font(.caption2.monospaced())
                        }
                    }
                }
                .font(.caption)
            }
        }
    }

    // MARK: - #if DEBUG Raw Hex Probe

    #if DEBUG
    private var rawProbeDebugSection: some View {
        Section("调试工具（仅 Debug）") {
            DisclosureGroup("原始帧发送与抓包", isExpanded: $showRawProbe) {
                if !garageVM.debugProbeConnected {
                    Button("启动 DEBUG 探针会话") {
                        Task {
                            do {
                                try await garageVM.startDebugProbeSession()
                                bannerMessage = "DEBUG 探针已连接"
                            } catch {
                                bannerMessage = "探针连接失败：\(error.localizedDescription)"
                            }
                        }
                    }
                    .disabled(garageVM.pairingBusy)
                } else {
                    Toggle("抓包原始接收字节", isOn: $garageVM.debugRawCaptureEnabled)
                    HStack {
                        TextField("输入 Hex，如 5AA5...", text: $rawHexInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption.monospaced())
                        Button("发送") {
                            do {
                                try garageVM.sendDebugRawHex(
                                    rawHexInput,
                                    characteristicUUID: garageVM.vehicleHeadActiveChannel.writeCharacteristicUUID
                                )
                                bannerMessage = "已发送 DEBUG 原始帧"
                            } catch {
                                bannerMessage = "发送失败：\(error.localizedDescription)"
                            }
                        }
                        .disabled(rawHexInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !garageVM.debugRawRXHex.isEmpty {
                        Text(garageVM.debugRawRXHex)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.cyan)
                            .textSelection(.enabled)
                        Button("清空缓冲") {
                            garageVM.clearDebugRawBuffer()
                        }
                        .font(.caption)
                    }
                    Button("断开探针会话", role: .destructive) {
                        garageVM.stopDebugProbeSession()
                    }
                    .font(.caption)
                }
            }
            .font(.caption)
        }
    }
    #endif

    // MARK: - Pairing Logs

    private var pairingLogSection: some View {
        Section {
            if showAllLogs {
                ForEach(Array(garageVM.pairingLogs.suffix(50).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } else if let last = garageVM.pairingLogs.last {
                Text(last)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Text("暂无配对会话日志")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("配对通信日志")
                Spacer()
                Button(showAllLogs ? "收起" : "展开") { showAllLogs.toggle() }
                    .font(.caption2)
                Button("复制") {
                    UIPasteboard.general.string = garageVM.pairingLogs.joined(separator: "\n")
                    bannerMessage = "已复制配对日志"
                }
                .font(.caption2)
            }
        }
    }

    // MARK: - Actions

    private var statusDotColor: Color {
        if garageVM.vehicleHeadAuthenticated { return .green }
        if garageVM.vehicleHeadState.isConnected { return .cyan }
        switch garageVM.vehicleHeadState {
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed, .connected: return .secondary
        }
    }

    private func advSNLength() -> Int? {
        guard let id = garageVM.pairingConnectedID,
              let dev = scannerStore.allDiscoveredPeripherals.first(where: { $0.id == id }),
              let mfr = dev.manufacturerData else {
            return nil
        }
        return NinebotAdvInfo.parse(mfr, rssi: dev.rssi)?.serial?.count
    }

    private func connectDeviceForPairing(_ dev: BLEDiscoveredPeripheral) async {
        do {
            try await garageVM.connectForPairing(dev)
            if nameOverride.isEmpty { nameOverride = dev.name }
            bannerMessage = "已连上 \(dev.name)，请点下方「一键检测车机」"
        } catch {
            bannerMessage = "连接失败：\(error.localizedDescription)"
        }
    }

    private func runPrecomm() async {
        do {
            let res = try await garageVM.runPrecomm(key1: activeKey1, channel: garageVM.pairingActiveChannel, advSNLen: advSNLength())
            bannerMessage = "✅ 检测成功（\(res.channel.shortTag)），可以验证密码或新配对"
        } catch {
            bannerMessage = "检测失败：\(error.localizedDescription)"
        }
    }

    private func runAutoProbe() async {
        bannerMessage = "正在检测车机通道…"
        if let hit = await garageVM.runAutoProbe(extraKey1: nameOverride, advSNLen: advSNLength()) {
            useDefaultEmptyKey1 = hit.key1.isEmpty
            nameOverride = hit.key1
            bannerMessage = "✅ 检测成功！现在可验证密码，或点「生成随机密码 → 新配对」"
        } else {
            bannerMessage = "❌ 未收到车机响应，请确认官方「九号出行」已彻底关闭后重试"
        }
    }

    private func runVerifyPassword() async {
        guard let pwd = NinebotHex.decode(pwdInput), pwd.count == 16 else {
            bannerMessage = "密码格式不对（需要 32 位十六进制）"
            return
        }
        do {
            let res = try await garageVM.verifyPassword(
                key1: activeKey1,
                pwd: pwd,
                channel: garageVM.pairingActiveChannel,
                advSNLen: advSNLength()
            )
            if res.ok {
                exportedCredential = garageVM.loadNinebotCredential()
                bannerMessage = "✅ 验证通过，凭证已加密保存！"
            } else {
                bannerMessage = "❌ 密码不匹配，如需重新绑定请点「新配对（按 P 键）」"
            }
        } catch {
            bannerMessage = "验证失败：\(error.localizedDescription)"
        }
    }

    private func runPairNewPassword() async {
        guard let pwd = NinebotHex.decode(pwdInput), pwd.count == 16 else {
            bannerMessage = "请先点「生成随机密码」或粘贴 32 位密码"
            return
        }
        bannerMessage = "正在等待车机就绪（约 5–8 秒），请先不要按 P 键…"
        do {
            let res = try await garageVM.pairNewPassword(
                key1: activeKey1,
                newPwd: pwd,
                channel: garageVM.pairingActiveChannel,
                advSNLen: advSNLength(),
                userConfirmed: true
            ) {
                Task { @MainActor in
                    AppHaptics.notify(.success)
                    bannerMessage = "⚡ 车机已就绪！请现在短按一下车上 P 键确认配对！"
                }
            }
            if res.ok {
                exportedCredential = garageVM.loadNinebotCredential()
                bannerMessage = "✅ 配对成功！以后开机即可自动联动"
            } else {
                bannerMessage = "配对未完成，请重试或查看底部日志"
            }
        } catch {
            bannerMessage = "配对失败：\(error.localizedDescription)"
        }
    }

    private func importFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            bannerMessage = "剪贴板为空"
            return
        }
        if let cred = NinebotCredential.parseJSON(text) {
            do {
                let imported = try garageVM.importNinebotCredentialJSON(text)
                applyImportedCredentialUI(imported)
            } catch {
                bannerMessage = "导入失败：\(error.localizedDescription)"
            }
            _ = cred
            return
        }
        if let pwdData = NinebotHex.decode(text), pwdData.count == 16 {
            pwdInput = NinebotHex.encode(pwdData)
            bannerMessage = "已填入密码，连车后点「验证已有密码并保存」"
            return
        }
        bannerMessage = "剪贴板内容不是有效的凭证 JSON 或 32 位密码"
    }

    private func applyImportedCredential(_ cred: NinebotCredential) {
        do {
            try garageVM.saveManualNinebotCredential(cred)
            applyImportedCredentialUI(cred)
        } catch {
            bannerMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func applyImportedCredentialUI(_ cred: NinebotCredential) {
        pwdInput = cred.pwdHex
        if !cred.btName.isEmpty { nameOverride = cred.btName }
        if !cred.ident.isEmpty { identInput = cred.ident }
        exportedCredential = cred
        bannerMessage = "✅ 已导入并保存凭证（\(cred.btName.isEmpty ? "已配置" : cred.btName)）"
    }
}
