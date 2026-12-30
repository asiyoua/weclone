import AppKit
import SwiftUI

struct AboutView: View {
    @ObservedObject var updater: AutoUpdateController
    let version: String
    let isBusy: Bool
    let copyDiagnostics: () -> Void
    @State private var showingSupport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            overview
            updateGroup
            projectGroup
        }
        .sheet(isPresented: $showingSupport) {
            SupportAuthorSheet()
        }
    }

    private var overview: some View {
        HStack(spacing: 14) {
            BrandLogoView(size: 96)
                .accessibilityHidden(true)
            Text("WeClone")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                showingSupport = true
            } label: {
                Label("支持作者", systemImage: "heart")
            }
            .fixedSize()
        }
        .padding(.trailing, 16)
        .padding(.vertical, 8)
    }

    private var updateGroup: some View {
        SettingsGroup(title: "软件更新") {
            SettingsRow(label: updateStatus.map { "版本 \(version) · \($0)" } ?? "版本 \(version)") {
                Button(updater.isChecking ? "正在检查…" : "检查更新") {
                    updater.checkManually()
                }
            }
        }
        .disabled(updater.isBusy)
    }

    private var updateStatus: String? {
        updater.hasStatus && !updater.isChecking ? updater.statusText : nil
    }

    private var projectGroup: some View {
        SettingsGroup(title: "项目与支持") {
            SettingsRow(label: "项目仓库（MIT）") {
                link("github.com/asiyoua/weclone", to: "https://github.com/asiyoua/weclone")
            }
            SettingsDivider()
            SettingsRow(label: "反馈问题") {
                link("GitHub Issues", to: "https://github.com/asiyoua/weclone/issues")
            }
            SettingsDivider()
            SettingsRow(label: "诊断信息") {
                Button("复制", action: copyDiagnostics)
                    .accessibilityLabel("复制诊断信息")
                    .disabled(isBusy)
            }
        }
    }

    @ViewBuilder
    private func link(_ title: String, to address: String) -> some View {
        if let url = URL(string: address) {
            Link(destination: url) {
                HStack(spacing: 5) {
                    Text(verbatim: title)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

enum SupportCode {
    static var imageURL: URL? {
        #if SWIFT_PACKAGE
        let resources = Bundle.module
        #else
        let resources = Bundle.main
        #endif
        return resources.url(forResource: "WeChatPayQR", withExtension: "png")
    }
}

private struct SupportAuthorSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text("支持作者").font(.headline)
            if let url = SupportCode.imageURL, let image = NSImage(contentsOf: url) {
                VStack(spacing: 10) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .accessibilityLabel("支持作者的微信收款码")
                    Text("微信扫一扫")
                        .font(.caption)
                        .foregroundStyle(Color(nsColor: .darkGray))
                }
                .padding(14)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08))
                }
            } else {
                Text("未能加载二维码，请在「关于」页反馈问题。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(width: 336)
    }
}
