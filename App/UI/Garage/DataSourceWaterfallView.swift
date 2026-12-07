import ERideDomain
import SwiftUI

/// 可视化「数据来源瀑布图」卡片（同时服务于新建车辆页实时预览与车库卡片实时在线状态）。
struct DataSourceWaterfallView: View {
    let waterfall: DataSourceWaterfall
    let title: String
    let subtitle: String?

    init(
        waterfall: DataSourceWaterfall,
        title: String = "数据来源瀑布图",
        subtitle: String? = nil
    ) {
        self.waterfall = waterfall
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: "water.waves")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                let liveCount = waterfall.rows.filter(\.isLive).count
                Text(subtitle ?? "\(liveCount)/\(waterfall.rows.count) 项在线")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(liveCount > 0 ? .green : .secondary)
            }

            if waterfall.rows.isEmpty {
                Text("暂无数据路由规则")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(waterfall.rows) { row in
                        HStack(alignment: .top, spacing: 8) {
                            Text(row.field.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(row.isLive ? Color.green : Color.secondary.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(row.activeSourceLabel)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(row.isLive ? .primary : .secondary)
                                }

                                if !row.fallbackChain.isEmpty {
                                    Text("兜底链：\(row.fallbackChain.joined(separator: " → "))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                        if row.id != waterfall.rows.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
        )
    }
}
