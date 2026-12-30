import Foundation

/// 进程是否运行和账号是否记住是两个维度。目录里的 wxid 也可能是上次登录留下的。
struct WindowPresentation {
    enum AccountState: Equatable {
        case unreadable, mismatch, remembered, unremembered, unidentified
    }

    let running: Bool
    let state: AccountState
    let needsSync: Bool

    init(running: Bool, active: String?, expected: String?, unreadable: Bool, needsSync: Bool) {
        self.running = running
        self.needsSync = needsSync
        let hasActive = !(active ?? "").isEmpty
        let hasExpected = !(expected ?? "").isEmpty
        if unreadable {
            state = .unreadable
        } else if hasExpected && hasActive && active != expected {
            state = .mismatch
        } else if hasExpected {
            state = .remembered
        } else if running && !hasActive {
            state = .unidentified
        } else {
            state = .unremembered
        }
    }

    func notice(on page: SettingsPage) -> String? {
        if state == .mismatch { return running ? "账号不一致" : "上次账号不一致" }
        if page == .windows {
            if state == .unreadable { return "无法读取账号" }
            if state == .unidentified { return "尚未识别账号" }
        }
        return page == .clones && needsSync ? "待更新" : nil
    }

    var statusLabel: String { running ? "运行中" : "未运行" }
    var actionLabel: String { running ? "切换" : "打开" }
    var canRemember: Bool { running && (state == .unremembered || state == .mismatch) }
}

/// 用可见微信的顺序命名，内部编号只用于定位程序和数据。手写备注始终优先。
enum WeChatNames {
    static func make(orderedIDs: [String], aliases: [String: String]) -> [String: String] {
        var names: [String: String] = [:]
        var used = Set<String>()
        for id in orderedIDs {
            guard let value = aliases[id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }
            names[id] = value
            used.insert(value.filter { !$0.isWhitespace })
        }
        var next = 2
        for (index, id) in orderedIDs.enumerated() where names[id] == nil {
            if id == "com.tencent.xinWeChat" {
                names[id] = "微信"
            } else {
                next = max(next, index + 1)
                while used.contains("微信\(next)") { next += 1 }
                names[id] = "微信 \(next)"
                next += 1
            }
        }
        return names
    }
}

struct WindowTarget {
    let running: Int
    let total: Int
    var additional: Int { max(0, total - running) }
    var menuTitle: String {
        running == 0 ? "打开 \(total) 个微信" : "再打开 \(additional) 个（共 \(total) 个）"
    }
}
