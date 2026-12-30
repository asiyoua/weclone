import SwiftUI

/// 首次使用和日后查阅共用「使用帮助」里的三个步骤。
struct OnboardingView: View {
    let openWindows: () -> Void

    var body: some View {
        SettingsGroup(title: "如何同时使用两个微信？") {
            step(1, "在「微信多开」点第一行的「打开」，再点右上角的「添加微信」。")
            SettingsDivider()
            step(2, "在两个窗口分别扫码登录不同的微信账号。")
            SettingsDivider()
            step(3, "想下次一起打开，就把两个账号都设为常用。")
            HStack {
                Spacer()
                Button("前往微信多开", action: openWindows)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.11), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}
