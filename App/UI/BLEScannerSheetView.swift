import ERideDomain
import SwiftUI

/// 按槽位复用的蓝牙扫描与手动绑定页：
/// - 顶部「推荐匹配设备」（按对应插件 `matchConfidence > 0` 置顶）
/// - 底部折叠区「其他附近蓝牙设备（手动绑定）」允许白牌/改名 `FFF0` 等设备手动绑定并记住 UUID
struct BLEScannerSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject private var scannerStore: BLEScannerStore
    let telemetryVM: TelemetryViewModel
    let slot: BLESlotID
    let isPushed: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var showOtherNearby = false

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        slot: BLESlotID,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.scannerStore = garageVM.scannerStore
        self.telemetryVM = telemetryVM
        self.slot = slot
        self.isPushed = isPushed
    }

    private var isScanning: Bool {
        scannerStore.scanningSlots.contains(slot)
    }

    private var partitioned: (recommended: [BLEDiscoveredPeripheral], other: [BLEDiscoveredPeripheral]) {
        _ = scannerStore.allDiscoveredPeripherals
        return garageVM.partitionedPeripherals(for: slot)
    }

    private var boundUUID: UUID? {
        garageVM.boundPeripheralID(for: slot)
    }

    private var boundName: String {
        garageVM.boundPeripheralName(for: slot)
    }

    var body: some View {
        if isPushed {
            listContent
        } else {
            NavigationStack {
                listContent
            }
        }
    }

    private var listContent: some View {
        let parts = partitioned
        return List {
            Section {
                HStack {
                    Circle()
                        .fill(slotStatusColor)
                        .frame(width: 10, height: 10)
                    Text(slotStatusText)
                        .font(.subheadline.bold())
                    Spacer()
                    Button(isSlotIdle ? "开始连接" : "断开") {
                        garageVM.toggleSlotConnection(slot: slot)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isSlotIdle ? .cyan : .red)
                    .controlSize(.small)
                }

                if let boundUUID {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已记住绑定设备：\(boundName.isEmpty ? slot.displayName : boundName)")
                                .font(.caption.weight(.semibold))
                            Text(boundUUID.uuidString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("忘记", role: .destructive) {
                            garageVM.forgetBoundPeripheral(slot: slot)
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("\(slot.displayName)槽位状态")
            }

            Section {
                HStack {
                    Button {
                        if isScanning {
                            garageVM.stopScan(for: slot)
                        } else {
                            garageVM.startScan(for: slot)
                        }
                    } label: {
                        Label(isScanning ? "停止扫描" : "扫描附近设备", systemImage: isScanning ? "stop.circle" : "magnifyingglass")
                    }
                    Spacer()
                    Button("查系统已连") {
                        garageVM.refreshSystemConnected(for: slot)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if parts.recommended.isEmpty {
                    Text("暂未发现匹配当前槽位的推荐蓝牙设备；若是改名或白牌模块，请展开下方「其他附近蓝牙设备」手动绑定。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(parts.recommended) { dev in
                        peripheralRow(dev, isRecommended: true)
                    }
                }
            } header: {
                Text("推荐匹配设备")
            }

            if !parts.other.isEmpty {
                Section {
                    DisclosureGroup("其他附近蓝牙设备（\(parts.other.count) 个 · 手动绑定）", isExpanded: $showOtherNearby) {
                        ForEach(parts.other) { dev in
                            peripheralRow(dev, isRecommended: false)
                        }
                    }
                    .font(.subheadline)
                } footer: {
                    Text("未手动绑定前绝不盲连未知设备；手动点击绑定一次后将记住 UUID，下次自动重连。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("\(slot.displayName)蓝牙扫描")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onDisappear {
            garageVM.stopScan(for: slot)
        }
    }

    private func peripheralRow(_ dev: BLEDiscoveredPeripheral, isRecommended: Bool) -> some View {
        Button {
            AppHaptics.selection()
            garageVM.connectAndBindPeripheral(slot: slot, peripheral: dev)
            if !isPushed {
                dismiss()
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(dev.name.isEmpty ? "未知设备" : dev.name)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                        if dev.isSystemConnected {
                            Text("系统已连")
                                .font(.caption2.bold())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.2), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text(dev.id.uuidString)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    if !isRecommended && !dev.advertisedServiceUUIDs.isEmpty {
                        Text("UUID: \(dev.advertisedServiceUUIDs.prefix(2).joined(separator: ", "))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text("\(dev.rssi) dBm")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    private var slotStatusColor: Color {
        switch slot {
        case .vehicleHead:
            if garageVM.vehicleHeadAuthenticated { return .green }
            return bleDotColor(garageVM.vehicleHeadState)
        case .controller:
            return bleDotColor(garageVM.controllerState)
        case .batteryBMS:
            return bleDotColor(garageVM.batteryState)
        }
    }

    private func bleDotColor(_ state: BLELinkSessionState) -> Color {
        switch state {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }

    private var slotStatusText: String {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadStatusText
        case .controller: return garageVM.controllerState.statusText
        case .batteryBMS: return garageVM.batteryState.statusText
        }
    }

    private var isSlotIdle: Bool {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadState == .idle
        case .controller: return garageVM.controllerState == .idle
        case .batteryBMS: return garageVM.batteryState == .idle
        }
    }
}
