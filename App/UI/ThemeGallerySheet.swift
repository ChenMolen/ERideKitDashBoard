import ERideDomain
import ERideRendering
import SwiftUI

/// 11 套仪表主题可视化画廊。
struct ThemeGallerySheet: View {
    @ObservedObject var sessionVM: SessionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var thumbnails: [String: CGImage] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible())], spacing: 14) {
                    ForEach(ThemeRegistry.allDescriptors) { desc in
                        let selected = sessionVM.selectedThemeID == desc.id
                        Button {
                            AppHaptics.selection()
                            sessionVM.selectTheme(desc.id)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .topTrailing) {
                                    if let img = thumbnails[desc.id] {
                                        Image(decorative: img, scale: 1.0)
                                            .resizable()
                                            .aspectRatio(848.0 / 480.0, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    } else {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.black)
                                            .aspectRatio(848.0 / 480.0, contentMode: .fit)
                                            .overlay(ProgressView().tint(.white))
                                    }
                                    if selected {
                                        Text("当前使用")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color.accentColor, in: Capsule())
                                            .foregroundStyle(.white)
                                            .padding(8)
                                    }
                                }

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(desc.displayName)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(desc.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(desc.shortBadge)
                                        .font(.caption.bold().monospaced())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(.tertiarySystemFill), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(selected ? Color.accentColor : Color(.separator).opacity(0.3), lineWidth: selected ? 2 : 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("全部 11 套仪表主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                guard thumbnails.count < ThemeRegistry.allDescriptors.count else { return }
                sessionVM.renderAllThumbnailsAsync { id, img in
                    thumbnails[id] = img
                }
            }
        }
    }
}
