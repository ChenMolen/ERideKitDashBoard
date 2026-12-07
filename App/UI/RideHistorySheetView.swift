import ERideDomain
import SwiftUI
import UniformTypeIdentifiers

/// 全局时间线行程页：
/// - 展示全部车辆记录（每条带车辆名称徽章 + 顶部按车筛选胶囊）
/// - 删车永久保留历史与车名快照
/// - 支持导入旧版 `lingbo_ride_history.json`、导出 CSV 与点击查看五曲线/轨迹详情
struct RideHistorySheetView: View {
    @ObservedObject var historyVM: HistoryViewModel
    let garageVM: GarageViewModel
    @Environment(\.dismiss) private var dismiss

    let isEmbeddedInTab: Bool

    @State private var showFileImporter = false
    @State private var importToast: String?

    init(
        historyVM: HistoryViewModel,
        garageVM: GarageViewModel,
        isEmbeddedInTab: Bool = false
    ) {
        self.historyVM = historyVM
        self.garageVM = garageVM
        self.isEmbeddedInTab = isEmbeddedInTab
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let warning = historyVM.lastLoadWarning {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("历史记录文件曾触发隔离备份：\(warning)")
                            .font(.caption2)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }

                if historyVM.availableVehicleFilters.count > 1 {
                    filterCapsulesBar
                }

                if let importToast {
                    HStack {
                        Text(importToast)
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                        Spacer()
                        Button {
                            self.importToast = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                historyList
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if !historyVM.filteredRecords.isEmpty {
                            ShareLink(item: historyVM.exportCSV(), subject: Text("ERideDash 行程记录 CSV")) {
                                Label("导出筛选行程 CSV", systemImage: "square.and.arrow.up")
                            }
                        }
                        if historyVM.hasLegacyDocumentsFile() {
                            Button {
                                importLegacyDocuments()
                            } label: {
                                Label("导入本机旧版历史 (lingbo_ride_history.json)", systemImage: "tray.and.arrow.down")
                            }
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("从 JSON 文件导入旧版行程", systemImage: "doc.badge.plus")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("行程导入与导出")
                }

                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleImportedFile(result)
            }
        }
    }

    private var filterCapsulesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(historyVM.availableVehicleFilters) { option in
                    let selected = historyVM.selectedProfileFilterID == option.id
                    Button {
                        AppHaptics.selection()
                        historyVM.selectedProfileFilterID = option.id
                    } label: {
                        Text(option.name)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(selected ? .white : .primary)
                            .overlay(
                                Capsule().stroke(selected ? Color.clear : Color(.separator).opacity(0.3), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var historyList: some View {
        let livePreview = historyVM.currentLiveTripPreview()
        let records = historyVM.filteredRecords

        return List {
            if let live = livePreview {
                Section("正在进行") {
                    NavigationLink {
                        RideDetailView(
                            record: live.record,
                            preloadedDetail: live.detail,
                            historyVM: historyVM,
                            isLivePreview: true
                        )
                    } label: {
                        rideSummaryRow(live.record, isLive: true)
                    }
                }
            }

            if records.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "bicycle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("暂无归档行程")
                            .font(.subheadline.bold())
                        Text("有效骑行（距离 ≥0.10 km 或时长 ≥30 秒）在熄火或手动点击「结束行程」后自动归档至此；也可点击左上角菜单导入旧版 JSON 历史。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                }
            } else {
                Section(livePreview == nil ? "全局时间线（\(records.count)）" : "历史归档（\(records.count)）") {
                    ForEach(records) { rec in
                        NavigationLink {
                            RideDetailView(
                                record: rec,
                                preloadedDetail: nil,
                                historyVM: historyVM,
                                isLivePreview: false
                            )
                        } label: {
                            rideSummaryRow(rec, isLive: false)
                        }
                    }
                    .onDelete { offsets in
                        AppHaptics.impact(.light)
                        historyVM.deleteFiltered(at: offsets)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func rideSummaryRow(_ rec: RideSessionRecord, isLive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isLive {
                    Text("进行中")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                }
                Text(historyVM.displayVehicleName(for: rec))
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)

                Text(rec.startedAt, style: .date)
                Text(rec.startedAt, style: .time)
                Spacer()
                if rec.hasGPSRoute == true {
                    Image(systemName: "map.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                if (rec.sampleCount ?? 0) >= 2 {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                statMini("里程", String(format: "%.2f km", rec.distanceKm))
                statMini("极速", String(format: "%.1f", rec.maxSpeedKmh))
                statMini("均速", String(format: "%.1f", rec.avgSpeedKmh))
                statMini("峰值", String(format: "%.0fW", rec.peakPowerWatts))
                if let avgE = rec.avgWhPerKm, avgE > 0 {
                    statMini("电耗", String(format: "%.0f", avgE))
                }
            }

            HStack(spacing: 8) {
                if let s = rec.startBatteryPercent, let e = rec.endBatteryPercent {
                    Text(String(format: "电量 %.0f%% → %.0f%%", s, e))
                }
                if let lo = rec.minVoltageV, let hi = rec.maxVoltageV, hi > 1 {
                    Text(String(format: "· 电压 %.1f–%.1fV", lo, hi))
                }
                Spacer()
                Text(rec.primaryDomain?.displayName ?? (rec.primarySourceRaw ?? "综合"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func statMini(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(.primary)
        }
    }

    private func importLegacyDocuments() {
        do {
            let count = try historyVM.importLegacyDocumentsFile(assignProfileID: garageVM.activeProfileID)
            importToast = count > 0 ? "✅ 已导入 \(count) 条旧版行程记录" : "旧版记录均已存在或文件为空"
            AppHaptics.notify(.success)
        } catch {
            importToast = "导入失败：\(error.localizedDescription)"
        }
    }

    private func handleImportedFile(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            importToast = "文件选择失败：\(err.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let count = try historyVM.importLegacyJSON(data: data, assignProfileID: garageVM.activeProfileID)
                importToast = count > 0 ? "✅ 成功导入 \(count) 条历史记录" : "未新增有效记录（可能已存在）"
                AppHaptics.notify(.success)
            } catch {
                importToast = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}
