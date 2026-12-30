import SwiftUI
import AppKit

struct AuthorizationGuideView: View {
    let backToWindows: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("登录后先点「刷新」。若仍提示「无法读取账号」，可在「完全磁盘访问权限」中允许 WeClone 读取微信目录。")
            Text("找不到 WeClone 时，点 ＋ 添加。若已授权仍无法识别，可先移除再添加，然后回到「微信多开」刷新。")
            HStack(spacing: 12) {
                Button("打开系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("前往微信多开", action: backToWindows).buttonStyle(.link)
            }
        }
    }
}
