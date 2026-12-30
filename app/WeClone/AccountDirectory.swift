import AppKit

/// 主窗口与菜单栏共享一次后台读取的结果，打开菜单时不访问微信目录。
struct AccountSnapshot {
    var rows: [WeChatManager.InstanceStoragePath] = []
    var names: [String] = []
    var avatars: [String: CGImage] = [:]
    var pendingSync: Set<String> = []
    var legacyNames: [String] = []

    static func load(_ manager: WeChatManager, running: Set<String>) -> Self {
        let rows = manager.getInstanceStoragePaths()
        var result = Self(rows: rows, names: manager.rememberedWindowNames)
        for item in rows {
            let id = item.bundleIdentifier
            result.avatars[id] = WindowAvatar.thumbnail(
                in: URL(fileURLWithPath: item.wechatFilesPath, isDirectory: true),
                active: item.activeWxid, expected: item.expectedWxid,
                accountCount: item.wxidCount, unreadable: item.unreadable
            )
            if manager.cloneNeedsSync(bundleId: id) { result.pendingSync.insert(id) }
            if running.contains(id) && manager.cloneNeedsSparkleFix(bundleId: id) {
                result.legacyNames.append(item.appName)
            }
        }
        return result
    }
}

@MainActor
final class AccountDirectory: ObservableObject {
    @Published private(set) var snapshot = AccountSnapshot()
    @Published private(set) var isLoading = true
    private var requestID = UUID()

    func refresh(_ manager: WeChatManager) {
        let request = UUID()
        requestID = request
        isLoading = true
        let running = Set(manager.getRunningMainWeChatBundleIds())
        DispatchQueue.global(qos: .userInitiated).async(execute: DispatchWorkItem { [weak self] in
            let result = AccountSnapshot.load(manager, running: running)
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.requestID else { return }
                self.snapshot = result
                self.isLoading = false
            }
        })
    }
}
