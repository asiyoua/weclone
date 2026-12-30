import SwiftUI

/// 只有全部计数完成后才给出总量和占比。缺失值不当成 0。
struct StorageSummary {
    let sizes: [Int64?]
    let scanning: Bool

    let known: Int
    let total: Int64?

    init(sizes: [Int64?], scanning: Bool) {
        self.sizes = sizes
        self.scanning = scanning
        let measured = sizes.compactMap { $0 }
        known = measured.count
        total = !sizes.isEmpty && !scanning && known == sizes.count ? measured.reduce(0, +) : nil
    }

    // 保留账号原来的顺序和颜色，零用量不占色段或间隙。
    var segments: [(index: Int, bytes: Int64, fraction: Double)] {
        sizes.indices.compactMap { index in
            guard let bytes = sizes[index], bytes > 0, let share = fraction(at: index) else { return nil }
            return (index, bytes, share)
        }
    }

    var title: String {
        if let total { return Self.formattedSize(total) }
        if scanning { return "正在统计…" }
        return "已统计 \(known) / \(sizes.count) 个"
    }

    static func formattedSize(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func fraction(at index: Int) -> Double? {
        guard let total, total > 0, sizes.indices.contains(index), let value = sizes[index] else { return nil }
        return Double(value) / Double(total)
    }
}

struct StorageOverview: View {
    let summary: StorageSummary
    let rows: [WeChatManager.InstanceStoragePath]
    let showHelp: () -> Void

    // 用微信本身的编号配色，改备注、退出、移除其他微信都不改变颜色。
    static func color(for id: String) -> Color {
        let number = WeChatMaintenance.cloneNumber(id) ?? 0
        switch number {
        case 0: return Color(red: 0.10, green: 0.68, blue: 0.59)
        case 1: return .pink
        case 2: return .blue
        case 3: return Color(red: 0.43, green: 0.45, blue: 0.91)
        case 4: return .orange
        case 5: return Color(red: 0.84, green: 0.29, blue: 0.48)
        case 6: return Color(red: 0.45, green: 0.68, blue: 0.16)
        default:
            let hue = (Double(number) * 0.61803398875).truncatingRemainder(dividingBy: 1)
            return Color(hue: hue, saturation: 0.67, brightness: 0.82)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                Text("存储空间").font(.headline)
                Button(action: showHelp) {
                    Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("如何清理聊天记录和文件？")
                .help("如何清理聊天记录和文件？")
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if summary.total != nil {
                        Text("共占用").font(.callout).foregroundStyle(.secondary)
                    }
                    Text(summary.title)
                        .font(.system(size: summary.total == nil ? 13 : 16, weight: .semibold))
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
            let segments = summary.segments
            if !segments.isEmpty {
                GeometryReader { geometry in
                    let gap: CGFloat = 2
                    let width = max(0, geometry.size.width - gap * CGFloat(segments.count - 1))
                    HStack(spacing: gap) {
                        ForEach(segments, id: \.index) { segment in
                            Rectangle()
                                .fill(Self.color(for: rows[segment.index].bundleIdentifier))
                                .frame(width: width * segment.fraction)
                                .help("\(rows[segment.index].appName) · \(StorageSummary.formattedSize(segment.bytes))")
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                .accessibilityHidden(true)
            } else if summary.scanning {
                ProgressView().progressViewStyle(.linear).controlSize(.small).frame(height: 10)
            }
        }
        .padding(16)
    }
}
