import AppKit
import SwiftUI

/// 和 Pico 一样让系统处理桌面透色、非活跃窗口及「降低透明度」。
struct SettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var title: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.body.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                shape.fill(Color.primary.opacity(scheme == .dark ? 0.065 : 0.035))
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(Color.primary.opacity(0.38))
                        }
                    }
                    .allowsHitTesting(false)
            }
        }
    }
}

struct SettingsDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Divider()
            .opacity(contrast == .increased ? 1 : 0.52)
            .padding(.horizontal, 16)
    }
}

struct SettingsRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
            Spacer(minLength: 0)
            control().fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 26)
        .padding(.vertical, 10)
    }
}

struct WindowIcon: View {
    let name: String
    let isOriginal: Bool
    let avatar: CGImage?
    var size: CGFloat = 36

    var body: some View {
        let tint: Color = isOriginal ? Color(red: 0.11, green: 0.60, blue: 0.46) : .indigo
        ZStack {
            if let avatar {
                Image(decorative: avatar, scale: 3)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else if name.hasPrefix("微信") || name.isEmpty {
                Image(systemName: isOriginal ? "message.fill" : "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 17))
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.47, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .foregroundStyle(tint)
        .frame(width: size, height: size)
        .background(tint.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .accessibilityHidden(true)
    }
}
