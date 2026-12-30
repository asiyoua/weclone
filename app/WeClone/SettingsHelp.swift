import SwiftUI

enum HelpTopic: String, CaseIterable {
    case switching = "怎么添加、切换或批量打开微信？"
    case permissions = "登录后识别不到账号怎么办？"
    case launch = "怎么一起打开常用账号？"
    case account = "怎么改备注、设置登录提醒？"
    case avatar = "为什么没显示微信头像？"
    case storage = "怎么清理聊天记录和文件？"
    case clones = "怎么删除加错的微信？能撤销吗？"
    case update = "如何设置更新和反馈问题？"
}

struct SettingsHelp: View {
    @Binding var selection: SettingsPage
    @Binding var topic: HelpTopic?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingView { selection = .windows }
            SettingsGroup(title: "常见问题") {
                ForEach(HelpTopic.allCases, id: \.self) { item in
                    if item != HelpTopic.allCases.first { SettingsDivider() }
                    question(item)
                }
            }
        }
    }

    private func question(_ item: HelpTopic) -> some View {
        let expanded = topic == item
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                topic = expanded ? nil : item
            } label: {
                HStack {
                    Text(item.rawValue)
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    answer(item)
                }
                .lineSpacing(3)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
                .id(item.rawValue)
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func answer(_ item: HelpTopic) -> some View {
        switch item {
        case .switching:
            Text("「添加微信」会新建一个独立的微信。已有的微信点「打开」或「切换」，也可以从菜单栏的 W+ 选择。")
            Text("有两个以上微信未打开时，点「批量打开」，勾选后点「打开所选」。要按数量打开，可在菜单栏 W+ 里选「按数量打开」。")
            jump(.windows)
        case .permissions:
            AuthorizationGuideView { selection = .windows }
        case .launch:
            Text("在「微信多开」里，登录后点「设为常用」。要一次添加多个账号，点「批量设为常用」，最多添加 4 个。")
            Text("点「打开常用账号」会打开尚未运行的常用微信。点星标可移出常用。")
            jump(.windows)
        case .account:
            Text("点账号旁的「…」→「修改备注」。备注只在 WeClone 里显示，留空可恢复默认名称。")
            Text("在「通用设置」开启「登录其他账号时提醒我」。如果有意换号，在「微信多开」点「改用当前账号」。")
            HStack(spacing: 14) {
                jump(.windows)
                jump(.general)
            }
        case .avatar:
            Text("头像来自本机微信缓存。没有缓存或无法确定对应账号时，会显示首字母或微信图标。")
            jump(.windows)
        case .storage:
            Text("首页只统计每个微信数据文件夹里的文件。微信程序和文件夹外的日志、缓存不计入用量。")
            Text("圆点颜色对应下方用量条。点击账号下方的路径，可在访达中打开数据文件夹。")
            Text("打开要清理的微信，进入「设置」→「存储空间」。清理完成后回到 WeClone 点刷新。")
            jump(.windows)
        case .clones:
            Text("在「微信多开」点该行右侧的废纸篓，核对名称后确认。WeClone 会先退出这个微信，再把它和本机聊天数据移到废纸篓。原版微信无法删除。")
            Text("误删时，在退出 WeClone 前点「撤销删除」，可恢复最近一次删除。")
            Text("只想修复打不开的微信时，先退出它，再到「修复与删除」点「修复」。聊天记录会保留。")
            jump(.clones)
        case .update:
            Text("在「通用设置」开启「自动检查更新」后，启动时和之后每 24 小时检查一次。开启「自动下载并安装」后，手动检查到新版本也会自动安装。")
            Text("在「关于」里点「GitHub Issues」反馈问题。帖子公开可见，发布前请删去诊断信息和截图里的账号、备注和文件路径。")
            HStack(spacing: 14) {
                jump(.general)
                jump(.about)
            }
        }
    }

    private func jump(_ page: SettingsPage) -> some View {
        Button("前往\(page.rawValue)") { selection = page }
            .buttonStyle(.link)
            .foregroundStyle(Color.accentColor)
    }
}
