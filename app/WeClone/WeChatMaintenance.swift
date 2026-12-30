import Foundation

/// 新增始终排在现有微信之后。未运行、已改名和可撤销移除的微信也占用自己的编号。
enum NewWeChat {
    /// 菜单栏先复用已安装的微信。正在启动或仍可撤销删除的编号也不能选。
    static func idleID(installedClones: [Int], excluding unavailable: Set<String>) -> String? {
        let original = "com.tencent.xinWeChat"
        if !unavailable.contains(original) { return original }
        let next = installedClones.filter { !unavailable.contains("\(original).multi\($0)") }.min()
        return next.map { "\(original).multi\($0)" }
    }

    static func nextNumber(knownIDs: Set<String>, occupied: (Int) -> Bool) -> Int? {
        var number = knownIDs.compactMap(WeChatMaintenance.cloneNumber).max() ?? 1
        while number < Int.max {
            number += 1
            if !occupied(number) { return number }
        }
        return nil
    }
}

/// 请求只携带点名选中的微信。弹窗打开后列表刷新，确认范围也不会跟着变。
struct WeChatMaintenance: Identifiable {
    enum Action { case repair, remove }
    let id = UUID()
    let action: Action
    let targets: [WeChatManager.InstanceStoragePath]

    // 只有在单项确认框明确提示退出时，才允许请求退出这一项。
    let quitBeforeRemoval: String?

    init?(action: Action, rows: [WeChatManager.InstanceStoragePath], selection: Set<String>,
          running: Set<String>, allowSingleQuit: Bool = false) {
        let chosen = rows.filter { selection.contains($0.bundleIdentifier) }
        let ids = Set(chosen.map(\.bundleIdentifier))
        guard !chosen.isEmpty, ids == selection, ids.count == chosen.count,
              ids.allSatisfy({ Self.cloneNumber($0) != nil }) else { return nil }
        if ids.isDisjoint(with: running) {
            quitBeforeRemoval = nil
        } else {
            guard action == .remove, allowSingleQuit, chosen.count == 1 else { return nil }
            quitBeforeRemoval = chosen[0].bundleIdentifier
        }
        self.action = action
        self.targets = chosen
    }

    static func cloneNumber(_ id: String) -> Int? {
        let prefix = "com.tencent.xinWeChat.multi"
        guard id.hasPrefix(prefix), let number = Int(id.dropFirst(prefix.count)),
              number > 0, id == "\(prefix)\(number)" else { return nil }
        return number
    }

    var names: String { targets.map { "「\($0.appName)」" }.joined(separator: "、") }
    var title: String {
        action == .repair ? "修复\(names)？" : "删除\(names)和本机聊天数据？"
    }
    var removalButton: String {
        quitBeforeRemoval == nil ? "移到废纸篓" : "退出并移到废纸篓"
    }
    var message: String {
        if action == .repair { return "用这台 Mac 上的微信重新创建程序，保留账号和聊天记录。" }
        let prefix = quitBeforeRemoval == nil ? "" : "将先退出\(names)。"
        return prefix + "所选微信和它的本机聊天数据会移到废纸篓，其他微信不受影响。"
    }
}
