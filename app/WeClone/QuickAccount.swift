import AppKit
import SwiftUI

/// 菜单标题只用于显示。即使两个备注相同，也按应用标识符定位微信。
struct QuickAccount {
    let id: String
    let name: String
    let avatar: CGImage?
    let info: WindowPresentation

    static func entries(snapshot: AccountSnapshot, running: [WeChatManager.RunningInstanceSummary],
                        runningIDs: Set<String>) -> [Self] {
        let active = running.filter { runningIDs.contains($0.bundleIdentifier) }
        var recent = Dictionary(active.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { _, last in last })
        var result = snapshot.rows.map { item -> Self in
            let id = item.bundleIdentifier
            let live = recent.removeValue(forKey: id)
            let sameAccount = live.map { $0.activeWxid == item.activeWxid && $0.expectedWxid == item.expectedWxid } ?? true
            let info = WindowPresentation(
                running: runningIDs.contains(id), active: live == nil ? item.activeWxid : live?.activeWxid,
                expected: live == nil ? item.expectedWxid : live?.expectedWxid,
                unreadable: item.unreadable, needsSync: false
            )
            return Self(id: id, name: live?.displayName ?? item.appName,
                        avatar: sameAccount && info.state != .mismatch && !item.unreadable ? snapshot.avatars[id] : nil,
                        info: info)
        }
        // 新进程可能先于头像和目录到达，先给出切换入口。
        for app in active where recent.removeValue(forKey: app.bundleIdentifier) != nil {
            let info = WindowPresentation(running: true, active: app.activeWxid, expected: app.expectedWxid,
                                          unreadable: false, needsSync: false)
            result.append(Self(id: app.bundleIdentifier, name: app.displayName, avatar: nil, info: info))
        }
        return result
    }

    // 从显示菜单到点击之间，进程可能刚启动或刚退出。
    enum Action { case activate, open, refresh }
    func action(isRunningNow: Bool) -> Action {
        if isRunningNow { return .activate }
        return info.running ? .refresh : .open
    }

    var status: String {
        if info.state == .mismatch { return info.running ? "账号不一致" : "上次账号不一致" }
        return info.statusLabel
    }

    @MainActor
    func menuItem(target: AnyObject, action: Selector) -> NSMenuItem {
        let clean = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let label = clean.count > 11 ? String(clean.prefix(6)) + "…" + String(clean.suffix(4)) : clean
        let item = NSMenuItem(title: "\(label)　\(status)", action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = self
        item.toolTip = "\(info.actionLabel)「\(name)」"
        item.setAccessibilityLabel("\(name)，\(status)，\(info.actionLabel)")
        let renderer = ImageRenderer(content: WindowIcon(name: name, isOriginal: id == "com.tencent.xinWeChat",
                                                         avatar: avatar, size: 24))
        renderer.scale = 2
        item.image = renderer.nsImage
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            item.preferredImageVisibility = .visible
        }
        #endif
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 218)]
        let title = NSMutableAttributedString(string: "\(label)\t", attributes: [
            .font: NSFont.menuFont(ofSize: 13), .paragraphStyle: paragraph
        ])
        let green = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? .systemGreen : NSColor(srgbRed: 0.02, green: 0.48, blue: 0.29, alpha: 1)
        }
        let tint: NSColor = info.state == .mismatch ? .systemOrange : (info.running ? green : .secondaryLabelColor)
        title.append(NSAttributedString(string: status, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: tint, .paragraphStyle: paragraph
        ]))
        item.attributedTitle = title
        return item
    }
}
