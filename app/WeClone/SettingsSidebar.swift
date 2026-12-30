import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case windows = "微信多开"
    case general = "通用设置"
    case clones = "修复与删除"
    case help = "使用帮助"
    case about = "关于"

    var id: String { rawValue }

    static let primary: [SettingsPage] = [.windows, .general]
    var sidebarPage: SettingsPage { self == .clones ? .windows : self }

    var showsWindows: Bool {
        switch self {
        case .windows, .clones: return true
        case .general, .help, .about: return false
        }
    }

    var symbol: String {
        switch self {
        case .windows: return "bubble.left.and.bubble.right.fill"
        case .general: return "gearshape.fill"
        case .clones: return "square.on.square.fill"
        case .help: return "questionmark.circle"
        case .about: return "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .windows: return .green
        case .general: return .indigo
        case .clones: return .orange
        case .help: return .teal
        case .about: return .gray
        }
    }
}

struct SettingsSidebar: View {
    @Binding var selection: SettingsPage
    let version: String
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hover: SettingsPage?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsPage.primary) { page in
                button(page)
            }

            Spacer(minLength: 12)
            Divider().padding(.horizontal, 8).padding(.bottom, 5)
            button(.help)
            button(.about)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(width: 196)
        .background { SettingsSidebarMaterial().ignoresSafeArea().allowsHitTesting(false) }
    }

    private func button(_ page: SettingsPage) -> some View {
        let selected = selection.sidebarPage == page
        let tint = activeState == .inactive ? Color.secondary : .accentColor
        let fill = selected ? tint.opacity(contrast == .increased ? 0.25 : 0.13)
            : Color.primary.opacity(hover == page ? 0.05 : 0)
        return Button {
            selection = page
        } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 25, height: 25)
                    .background(page.color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                Text(page.rawValue)
                    .font(.body.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if page == .about {
                    Text("v\(version)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 37)
            .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hover = page } else if hover == page { hover = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
