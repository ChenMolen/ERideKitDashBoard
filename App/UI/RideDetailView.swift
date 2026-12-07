import Charts
import ERideDomain
import ERideNavigation
import MapKit
import SwiftUI

/// 单次骑行明细页：GPS 速度着色轨迹图（GCJ-02 纠偏）+ 核心汇总 + 车速 / 功率 / 电压 / 电量 / 电耗五曲线图-表联动 + CSV/GPX 导出。
struct RideDetailView: View {
    let record: RideSessionRecord
    let preloadedDetail: RideDetailLog?
    @ObservedObject var historyVM: HistoryViewModel
    let isLivePreview: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var detail: RideDetailLog?
    @State private var prepared = PreparedChartData()
    @State private var selectedElapsedSec: Double?
    @State private var lastHapticElapsedSec: Double?
    @State private var useSatelliteMap: Bool = false
    @State private var recenterToken: Int = 0

    private struct PreparedChartData {
        var chartSamples: [RideSamplePoint] = []
        var gpsSamples: [RideSamplePoint] = []
        var validVoltages: [RideSamplePoint] = []
        var validBat: [RideSamplePoint] = []
        var validWh: [RideSamplePoint] = []

        var maxSpd: Double = 10
        var minP: Double = 0
        var maxP: Double = 300
        var minV: Double = 40
        var maxV: Double = 56
        var vPad: Double = 2
        var minB: Double = 0
        var batDomainHi: Double = 100
        var startB: Double = 0
        var endB: Double = 0
        var minE: Double = 10
        var maxE: Double = 40

        static func build(from detail: RideDetailLog?, record: RideSessionRecord) -> PreparedChartData {
            guard let detail else { return PreparedChartData() }
            let chart = detail.downsampled(maxPoints: 260)
            let gps = detail.gpsSamples
            let voltages = chart.filter { $0.voltageV > 1.0 }
            let bats = chart.filter { $0.batteryPercent > 0.1 }
            let whs = chart.filter { $0.whPerKm > 1.0 }

            let maxSpd = max(10.0, (chart.map(\.speedKmh).max() ?? record.maxSpeedKmh) * 1.12)
            let maxP = max(300.0, (chart.map(\.powerWatts).max() ?? record.peakPowerWatts) * 1.12)
            let minP = min(0.0, (chart.map(\.powerWatts).min() ?? -record.peakRegenWatts) * 1.15)

            let minV = voltages.map(\.voltageV).min() ?? 40.0
            let maxV = voltages.map(\.voltageV).max() ?? 56.0
            let vPad = max(1.0, (maxV - minV) * 0.18)

            let startB = bats.first?.batteryPercent ?? record.startBatteryPercent ?? 0
            let endB = bats.last?.batteryPercent ?? record.endBatteryPercent ?? 0
            let minB = max(0, (bats.map(\.batteryPercent).min() ?? 0) - 5)
            let maxB = min(100, (bats.map(\.batteryPercent).max() ?? 100) + 5)
            let batDomainHi = max(minB + 10, maxB)

            let minE = max(0, (whs.map(\.whPerKm).min() ?? 10) - 4)
            let maxE = (whs.map(\.whPerKm).max() ?? 40) + 4

            return PreparedChartData(
                chartSamples: chart,
                gpsSamples: gps,
                validVoltages: voltages,
                validBat: bats,
                validWh: whs,
                maxSpd: maxSpd,
                minP: minP,
                maxP: maxP,
                minV: minV,
                maxV: maxV,
                vPad: vPad,
                minB: minB,
                batDomainHi: batDomainHi,
                startB: startB,
                endB: endB,
                minE: minE,
                maxE: maxE
            )
        }
    }

    private static let gpxDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    private static let clockTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var allSamples: [RideSamplePoint] { detail?.samples ?? [] }
    private var chartSamples: [RideSamplePoint] { prepared.chartSamples }
    private var gpsSamples: [RideSamplePoint] { prepared.gpsSamples }

    private var selectedSample: RideSamplePoint? {
        guard let target = selectedElapsedSec, !allSamples.isEmpty else { return nil }
        return nearestSample(to: target, in: allSamples)
    }

    private var maxElapsedSec: Double {
        max(1.0, allSamples.last?.elapsedSec ?? record.durationSec)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerDateBar

                if gpsSamples.count >= 2 {
                    routeMapCard
                } else if detail != nil {
                    noGPSCard
                }

                summaryMetricsCard

                if allSamples.count >= 2 {
                    speedChartCard
                    powerChartCard
                    voltageChartCard
                    batteryChartCard
                    consumptionChartCard
                } else {
                    legacyNoDetailCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if allSamples.count >= 2 {
                timelineScrubberBar
            }
        }
        .navigationTitle(isLivePreview ? "当前行程明细" : "单次骑行明细")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let detail, !detail.samples.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(
                            item: detail.exportDetailCSV(startedAt: record.startedAt),
                            subject: Text("ERideDash 骑行明细 CSV")
                        ) {
                            Label("导出逐秒明细 CSV", systemImage: "tablecells")
                        }
                        if gpsSamples.count >= 2 {
                            ShareLink(
                                item: detail.exportGPX(
                                    startedAt: record.startedAt,
                                    name: gpxTrackName,
                                    creator: "ERideDash"
                                ),
                                subject: Text("ERideDash 骑行轨迹 GPX")
                            ) {
                                Label("导出 GPX 轨迹", systemImage: "map")
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("导出明细与轨迹")
                }
            }
        }
        .onAppear {
            if detail == nil {
                let loaded = preloadedDetail ?? historyVM.loadDetail(for: record.id)
                detail = loaded
                prepared = PreparedChartData.build(from: loaded, record: record)
            }
        }
    }

    // MARK: - Top Header

    private var headerDateBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(historyVM.displayVehicleName(for: record))
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    Text(record.startedAt, style: .date)
                    Text(record.startedAt, style: .time)
                    if isLivePreview {
                        Text("进行中")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                .font(.subheadline.bold())
                .foregroundStyle(.primary)

                Text("采样 \(allSamples.count) 点 · GPS 轨迹 \(gpsSamples.count) 点 · C=\(String(format: "%.4fm", record.circumferenceMeters))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(record.primaryDomain?.displayName ?? (record.primarySourceRaw ?? "综合"))
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .foregroundStyle(Color.accentColor)
        }
    }

    // MARK: - GPS Route Map

    private var routeMapCard: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                RideRouteMapView(
                    samples: gpsSamples,
                    selectedSample: selectedSample,
                    useSatellite: useSatelliteMap,
                    recenterToken: recenterToken,
                    isDarkMode: colorScheme == .dark
                )
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 2) {
                    Button {
                        AppHaptics.selection()
                        useSatelliteMap.toggle()
                    } label: {
                        Text(useSatelliteMap ? "标准" : "卫星")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(useSatelliteMap ? "切换到标准地图" : "切换到卫星地图")

                    Button {
                        AppHaptics.selection()
                        recenterToken += 1
                    } label: {
                        Image(systemName: "scope")
                            .font(.caption.bold())
                            .frame(width: 32, height: 32)
                            .background(.regularMaterial, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("路线重新居中")
                }
                .padding(4)
            }

            HStack(spacing: 10) {
                legendDot(.green, "<20")
                legendDot(.blue, "20-35")
                legendDot(.orange, "35-50")
                legendDot(.red, "50+ km/h")
                Spacer()
                Text("已启用国内道路纠偏")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
    }

    private var noGPSCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "location.slash")
                .foregroundStyle(.secondary)
            Text("本次骑行未采集到足够的 GPS 定位点，仅展示车速、功率与电池曲线。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Summary Metrics

    private var summaryMetricsCard: some View {
        let energyText: String = {
            if let wh = record.netEnergyWh, wh > 0 { return String(format: "%.1f Wh", wh) }
            if let lastWh = allSamples.last?.cumulativeEnergyWh, lastWh > 0 { return String(format: "%.1f Wh", lastWh) }
            return "--"
        }()

        let avgWhPerKmText = (record.avgWhPerKm.map { $0 > 0 ? String(format: "%.1f Wh/km", $0) : "--" }) ?? "--"
        let batteryDeltaText: String = {
            if let s = record.startBatteryPercent, let e = record.endBatteryPercent {
                return String(format: "%.0f%% → %.0f%%", s, e)
            }
            return "--"
        }()
        let voltageRangeText: String = {
            if let lo = record.minVoltageV, let hi = record.maxVoltageV, hi > 1 {
                return String(format: "%.1f–%.1fV", lo, hi)
            }
            return "--"
        }()

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            metricBox("里程", String(format: "%.2f km", record.distanceKm), Color.accentColor)
            metricBox("用时", formatDuration(record.durationSec), .primary)
            metricBox("均速", String(format: "%.1f", record.avgSpeedKmh), .primary)
            metricBox("极速", String(format: "%.1f", record.maxSpeedKmh), .orange)
            metricBox("峰值输出", String(format: "%.0f W", record.peakPowerWatts), .orange)
            metricBox("峰值回收", String(format: "%.0f W", record.peakRegenWatts), .green)
            metricBox("平均电耗", avgWhPerKmText, .primary)
            metricBox("净耗电", energyText, .primary)
            metricBox("电量变化", batteryDeltaText, .green)
            metricBox("电压区间", voltageRangeText, .purple)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
    }

    // MARK: - Timeline Scrubber

    private var timelineScrubberBar: some View {
        let sliderBinding = Binding<Double>(
            get: { selectedElapsedSec ?? 0 },
            set: { newVal in
                selectedElapsedSec = newVal
                if let prev = lastHapticElapsedSec {
                    if abs(newVal - prev) >= max(3.0, maxElapsedSec / 32.0) {
                        AppHaptics.selection()
                        lastHapticElapsedSec = newVal
                    }
                } else {
                    AppHaptics.selection()
                    lastHapticElapsedSec = newVal
                }
            }
        )

        return VStack(spacing: 6) {
            if let sel = selectedSample {
                HStack(spacing: 6) {
                    Text("\(formatDuration(sel.elapsedSec)) (\(Self.clockTimeFormatter.string(from: record.startedAt.addingTimeInterval(sel.elapsedSec))))")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button {
                        AppHaptics.selection()
                        selectedElapsedSec = nil
                        lastHapticElapsedSec = nil
                    } label: {
                        Text("清除游标")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    inspectorChip("车速", String(format: "%.1f", sel.speedKmh), Color.accentColor)
                    inspectorChip("功率", String(format: "%+.0fW", sel.powerWatts), sel.powerWatts < -10 ? .green : .orange)
                    inspectorChip("电压", sel.voltageV > 1 ? String(format: "%.1fV", sel.voltageV) : "--", .purple)
                    inspectorChip("电量", String(format: "%.0f%%", sel.batteryPercent), .green)
                    inspectorChip("电耗", String(format: "%.1f", sel.whPerKm), .primary)
                }
            } else {
                HStack {
                    Label("拖动时间轴联动查看曲线与地图位置", systemImage: "slider.horizontal.3")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            HStack(spacing: 10) {
                Text("00:00")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Slider(value: sliderBinding, in: 0...maxElapsedSec)
                    .tint(Color.accentColor)
                    .frame(minHeight: 36)
                Text(formatDuration(maxElapsedSec))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - 5 Charts

    private var speedChartCard: some View {
        let maxSpd = prepared.maxSpd
        return chartCard(
            title: "车速曲线",
            subtitle: String(format: "极速 %.1f · 均速 %.1f km/h", record.maxSpeedKmh, record.avgSpeedKmh),
            accent: Color.accentColor
        ) {
            Chart {
                ForEach(chartSamples) { s in
                    AreaMark(x: .value("时间", s.elapsedSec), y: .value("车速", s.speedKmh))
                        .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("时间", s.elapsedSec), y: .value("车速", s.speedKmh))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let sel = selectedSample {
                    RuleMark(x: .value("时间", sel.elapsedSec))
                        .foregroundStyle(Color(.separator))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    PointMark(x: .value("时间", sel.elapsedSec), y: .value("车速", sel.speedKmh))
                        .foregroundStyle(Color.accentColor)
                        .symbolSize(48)
                }
            }
            .chartYScale(domain: 0...maxSpd)
            .chartXScale(domain: 0...maxElapsedSec)
            .chartXAxis { timeAxisMarks }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
            .frame(height: 150)
        }
    }

    private var powerChartCard: some View {
        let maxP = prepared.maxP
        let minP = prepared.minP
        return chartCard(
            title: "功率与动能回收曲线",
            subtitle: String(format: "峰值 %.0f W · 回收 %.0f W", record.peakPowerWatts, record.peakRegenWatts),
            accent: .orange
        ) {
            Chart {
                RuleMark(y: .value("零功率", 0))
                    .foregroundStyle(Color(.separator))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                ForEach(chartSamples) { s in
                    AreaMark(x: .value("时间", s.elapsedSec), yStart: .value("基准", 0), yEnd: .value("正功", max(0, s.powerWatts)))
                        .foregroundStyle(Color.orange.opacity(0.24))
                    if s.powerWatts < 0 {
                        AreaMark(x: .value("时间", s.elapsedSec), yStart: .value("基准", 0), yEnd: .value("回收", s.powerWatts))
                            .foregroundStyle(Color.green.opacity(0.32))
                    }
                    LineMark(x: .value("时间", s.elapsedSec), y: .value("功率", s.powerWatts))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.8))
                }
                if let sel = selectedSample {
                    RuleMark(x: .value("时间", sel.elapsedSec))
                        .foregroundStyle(Color(.separator))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    PointMark(x: .value("时间", sel.elapsedSec), y: .value("功率", sel.powerWatts))
                        .foregroundStyle(sel.powerWatts < -10 ? .green : .orange)
                        .symbolSize(48)
                }
            }
            .chartYScale(domain: minP...maxP)
            .chartXScale(domain: 0...maxElapsedSec)
            .chartXAxis { timeAxisMarks }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
            .frame(height: 150)
        }
    }

    private var voltageChartCard: some View {
        let validVoltages = prepared.validVoltages
        let minV = prepared.minV
        let maxV = prepared.maxV
        let pad = prepared.vPad
        let sag = max(0, maxV - minV)
        let sub = validVoltages.isEmpty ? "无电压数据" : String(format: "%.1f–%.1f V（最大压降 %.1f V）", minV, maxV, sag)

        return chartCard(title: "母线电压变化", subtitle: sub, accent: .purple) {
            if validVoltages.isEmpty {
                Text("本次骑行未记录到有效电压读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart {
                    ForEach(validVoltages) { s in
                        LineMark(x: .value("时间", s.elapsedSec), y: .value("电压", s.voltageV))
                            .foregroundStyle(.purple)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    if let sel = selectedSample, sel.voltageV > 1.0 {
                        RuleMark(x: .value("时间", sel.elapsedSec))
                            .foregroundStyle(Color(.separator))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(x: .value("时间", sel.elapsedSec), y: .value("电压", sel.voltageV))
                            .foregroundStyle(.purple)
                            .symbolSize(48)
                    }
                }
                .chartYScale(domain: max(0, minV - pad)...(maxV + pad))
                .chartXScale(domain: 0...maxElapsedSec)
                .chartXAxis { timeAxisMarks }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
                .frame(height: 140)
            }
        }
    }

    private var batteryChartCard: some View {
        let validBat = prepared.validBat
        let startB = prepared.startB
        let endB = prepared.endB
        let minB = prepared.minB
        let domainHi = prepared.batDomainHi
        let sub = validBat.isEmpty ? "无电量数据" : String(format: "%.0f%% → %.0f%%（消耗 %.0f%%）", startB, endB, max(0, startB - endB))

        return chartCard(title: "电量变化曲线", subtitle: sub, accent: .green) {
            if validBat.isEmpty {
                Text("本次骑行未记录到有效电量读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart {
                    ForEach(validBat) { s in
                        AreaMark(x: .value("时间", s.elapsedSec), yStart: .value("底", minB), yEnd: .value("电量", s.batteryPercent))
                            .foregroundStyle(LinearGradient(colors: [Color.green.opacity(0.24), Color.green.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("时间", s.elapsedSec), y: .value("电量", s.batteryPercent))
                            .foregroundStyle(.green)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    if let sel = selectedSample, sel.batteryPercent > 0.1 {
                        RuleMark(x: .value("时间", sel.elapsedSec))
                            .foregroundStyle(Color(.separator))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(x: .value("时间", sel.elapsedSec), y: .value("电量", sel.batteryPercent))
                            .foregroundStyle(.green)
                            .symbolSize(48)
                    }
                }
                .chartYScale(domain: minB...domainHi)
                .chartXScale(domain: 0...maxElapsedSec)
                .chartXAxis { timeAxisMarks }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
                .frame(height: 140)
            }
        }
    }

    private var consumptionChartCard: some View {
        let validWh = prepared.validWh
        let minE = prepared.minE
        let maxE = prepared.maxE
        let totalWh = allSamples.last?.cumulativeEnergyWh ?? record.netEnergyWh ?? 0
        let avgE = record.avgWhPerKm ?? validWh.last?.whPerKm ?? 0
        let sub = validWh.isEmpty ? "无电耗数据" : String(format: "综合 %.1f Wh/km · 净耗电 %.1f Wh", avgE, totalWh)

        return chartCard(title: "电耗变化曲线 (Wh/km)", subtitle: sub, accent: .orange) {
            if validWh.isEmpty {
                Text("本次骑行未记录到有效电耗读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart {
                    ForEach(validWh) { s in
                        AreaMark(x: .value("时间", s.elapsedSec), yStart: .value("底", minE), yEnd: .value("电耗", s.whPerKm))
                            .foregroundStyle(LinearGradient(colors: [Color.orange.opacity(0.22), Color.orange.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("时间", s.elapsedSec), y: .value("电耗", s.whPerKm))
                            .foregroundStyle(.orange)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    if let sel = selectedSample, sel.whPerKm > 1.0 {
                        RuleMark(x: .value("时间", sel.elapsedSec))
                            .foregroundStyle(Color(.separator))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(x: .value("时间", sel.elapsedSec), y: .value("电耗", sel.whPerKm))
                            .foregroundStyle(.orange)
                            .symbolSize(48)
                    }
                }
                .chartYScale(domain: minE...max(minE + 8, maxE))
                .chartXScale(domain: 0...maxElapsedSec)
                .chartXAxis { timeAxisMarks }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
                .frame(height: 140)
            }
        }
    }

    private var legacyNoDetailCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("该行程暂无逐秒曲线明细")
                .font(.subheadline.bold())
            Text("旧版本归档或采样点数不足的记录仅保留上方汇总数据；新骑行将自动记录车速、功率、电压、电量、电耗与 GPS 轨迹。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Helpers

    private var timeAxisMarks: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator).opacity(0.45))
            AxisValueLabel {
                if let sec = value.as(Double.self) {
                    Text(formatDuration(sec))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func chartCard<Content: View>(
        title: String,
        subtitle: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(accent).frame(width: 7, height: 7)
                    Text(title).font(.subheadline.weight(.semibold))
                }
                Spacer()
                Text(subtitle)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            content()
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
    }

    private func metricBox(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.bold().monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func inspectorChip(_ label: String, _ val: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(val).font(.caption2.bold().monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var gpxTrackName: String {
        "ERideDash \(historyVM.displayVehicleName(for: record)) \(Self.gpxDateFormatter.string(from: record.startedAt))"
    }

    private func formatDuration(_ sec: TimeInterval) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private func nearestSample(to targetSec: Double, in list: [RideSamplePoint]) -> RideSamplePoint? {
        guard !list.isEmpty else { return nil }
        var lo = 0
        var hi = list.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if list[mid].elapsedSec < targetSec {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo > 0 && abs(list[lo - 1].elapsedSec - targetSec) < abs(list[lo].elapsedSec - targetSec) {
            return list[lo - 1]
        }
        return list[lo]
    }
}

// MARK: - Speed-Colored Route Map (MKMapView + China GCJ-02 Alignment)

private final class SpeedBandPolyline: MKPolyline {
    var speedBand: Int = 0
}

private final class RouteMarkerAnnotation: NSObject, MKAnnotation {
    enum Kind { case start, end, cursor }
    let kind: Kind
    dynamic var coordinate: CLLocationCoordinate2D
    var title: String?

    init(kind: Kind, coordinate: CLLocationCoordinate2D, title: String) {
        self.kind = kind
        self.coordinate = coordinate
        self.title = title
    }
}

private struct RideRouteMapView: UIViewRepresentable {
    let samples: [RideSamplePoint]
    let selectedSample: RideSamplePoint?
    let useSatellite: Bool
    let recenterToken: Int
    let isDarkMode: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsCompass = true
        map.showsScale = true
        map.overrideUserInterfaceStyle = isDarkMode ? .dark : .light
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let desiredStyle: UIUserInterfaceStyle = isDarkMode ? .dark : .light
        if map.overrideUserInterfaceStyle != desiredStyle {
            map.overrideUserInterfaceStyle = desiredStyle
        }

        let targetType: MKMapType = useSatellite ? .hybrid : .mutedStandard
        if map.mapType != targetType {
            map.mapType = targetType
        }

        let routeKey = "\(samples.count)-\(samples.first?.elapsedSec ?? 0)-\(samples.last?.elapsedSec ?? 0)"
        if context.coordinator.lastRouteKey != routeKey {
            context.coordinator.lastRouteKey = routeKey
            rebuildRouteOverlays(on: map, coordinator: context.coordinator)
            fitRoute(on: map, coordinator: context.coordinator, animated: false)
        }

        if context.coordinator.lastRecenterToken != recenterToken {
            context.coordinator.lastRecenterToken = recenterToken
            fitRoute(on: map, coordinator: context.coordinator, animated: true)
        }

        updateCursorAnnotation(on: map, coordinator: context.coordinator)
    }

    private func rebuildRouteOverlays(on map: MKMapView, coordinator: Coordinator) {
        map.removeOverlays(map.overlays)
        let existingNonCursor = map.annotations.filter { ($0 as? RouteMarkerAnnotation)?.kind != .cursor }
        map.removeAnnotations(existingNonCursor)

        let coords: [(coord: CLLocationCoordinate2D, speed: Double)] = samples.compactMap { s in
            guard let wgs = s.coordinateWGS84 else { return nil }
            let gcj = CoordinateTransform.wgs84ToGCJ02(wgs)
            return (CLLocationCoordinate2D(latitude: gcj.latitude, longitude: gcj.longitude), s.speedKmh)
        }
        guard coords.count >= 2 else { return }

        var overlays: [SpeedBandPolyline] = []
        var currentBand = speedBand(for: coords[0].speed)
        var currentPoints: [CLLocationCoordinate2D] = [coords[0].coord]

        for i in 1..<coords.count {
            let band = speedBand(for: coords[i].speed)
            currentPoints.append(coords[i].coord)
            if band != currentBand {
                let poly = SpeedBandPolyline(coordinates: currentPoints, count: currentPoints.count)
                poly.speedBand = currentBand
                overlays.append(poly)
                currentBand = band
                currentPoints = [coords[i].coord]
            }
        }
        if currentPoints.count >= 2 {
            let poly = SpeedBandPolyline(coordinates: currentPoints, count: currentPoints.count)
            poly.speedBand = currentBand
            overlays.append(poly)
        }

        map.addOverlays(overlays)

        var unionRect = MKMapRect.null
        for overlay in overlays {
            unionRect = unionRect.union(overlay.boundingMapRect)
        }
        coordinator.routeBoundingRect = unionRect

        if let first = coords.first?.coord, let last = coords.last?.coord {
            map.addAnnotations([
                RouteMarkerAnnotation(kind: .start, coordinate: first, title: "起点"),
                RouteMarkerAnnotation(kind: .end, coordinate: last, title: "终点")
            ])
        }
    }

    private func fitRoute(on map: MKMapView, coordinator: Coordinator, animated: Bool) {
        guard !coordinator.routeBoundingRect.isNull else { return }
        let padding = UIEdgeInsets(top: 34, left: 34, bottom: 34, right: 34)
        map.setVisibleMapRect(coordinator.routeBoundingRect, edgePadding: padding, animated: animated)
    }

    private func updateCursorAnnotation(on map: MKMapView, coordinator: Coordinator) {
        guard let sel = selectedSample, let wgs = sel.coordinateWGS84 else {
            if let existing = coordinator.cursorAnnotation {
                map.removeAnnotation(existing)
                coordinator.cursorAnnotation = nil
            }
            return
        }
        let gcj = CoordinateTransform.wgs84ToGCJ02(wgs)
        let coord = CLLocationCoordinate2D(latitude: gcj.latitude, longitude: gcj.longitude)
        if let existing = coordinator.cursorAnnotation {
            existing.coordinate = coord
        } else {
            let ann = RouteMarkerAnnotation(kind: .cursor, coordinate: coord, title: "当前选中")
            coordinator.cursorAnnotation = ann
            map.addAnnotation(ann)
        }
    }

    private func speedBand(for kmh: Double) -> Int {
        if kmh < 20 { return 0 }
        if kmh < 35 { return 1 }
        if kmh < 50 { return 2 }
        return 3
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastRouteKey: String = ""
        var lastRecenterToken: Int = 0
        var routeBoundingRect: MKMapRect = .null
        var cursorAnnotation: RouteMarkerAnnotation?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let poly = overlay as? SpeedBandPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: poly)
            renderer.lineWidth = 4.5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            switch poly.speedBand {
            case 0: renderer.strokeColor = UIColor.systemGreen
            case 1: renderer.strokeColor = UIColor.systemBlue
            case 2: renderer.strokeColor = UIColor.systemOrange
            default: renderer.strokeColor = UIColor.systemRed
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let marker = annotation as? RouteMarkerAnnotation else { return nil }
            let reuseId = "route_marker_\(marker.kind)"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            view.annotation = annotation
            view.canShowCallout = false

            switch marker.kind {
            case .start:
                view.image = badgeImage(text: "起", fill: .systemGreen, size: 24)
            case .end:
                view.image = badgeImage(text: "终", fill: .systemRed, size: 24)
            case .cursor:
                view.image = cursorDotImage()
            }
            return view
        }

        private func badgeImage(text: String, fill: UIColor, size: CGFloat) -> UIImage {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            return renderer.image { ctx in
                let rect = CGRect(x: 1, y: 1, width: size - 2, height: size - 2)
                ctx.cgContext.setFillColor(fill.cgColor)
                ctx.cgContext.fillEllipse(in: rect)
                ctx.cgContext.setStrokeColor(UIColor.white.cgColor)
                ctx.cgContext.setLineWidth(2)
                ctx.cgContext.strokeEllipse(in: rect)

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 11),
                    .foregroundColor: UIColor.white
                ]
                let ns = text as NSString
                let sz = ns.size(withAttributes: attrs)
                ns.draw(at: CGPoint(x: (size - sz.width) / 2, y: (size - sz.height) / 2), withAttributes: attrs)
            }
        }

        private func cursorDotImage() -> UIImage {
            let size: CGFloat = 18
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            return renderer.image { ctx in
                let outer = CGRect(x: 1, y: 1, width: size - 2, height: size - 2)
                ctx.cgContext.setFillColor(UIColor.systemBlue.withAlphaComponent(0.32).cgColor)
                ctx.cgContext.fillEllipse(in: outer)
                let inner = CGRect(x: 4, y: 4, width: size - 8, height: size - 8)
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fillEllipse(in: inner)
                ctx.cgContext.setStrokeColor(UIColor.systemBlue.cgColor)
                ctx.cgContext.setLineWidth(2)
                ctx.cgContext.strokeEllipse(in: inner)
            }
        }
    }
}
