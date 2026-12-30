import Cocoa
import SwiftUI
import Combine
import UserNotifications

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var dashboardWindow: NSWindow?
    var weChatManager = WeChatManager()
    var autoUpdate: AutoUpdateController?
    let directory = AccountDirectory()
    let windowSizer = DashboardWindowSizer()
    private var openingIDs: Set<String> = []
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        let updater = AutoUpdateController()
        autoUpdate = updater
        setupMenuBar()
        setupDashboardWindow(updater: updater)
        showDashboardWindow()
        startSummaryPolling()
        updater.startMonitoring()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboardWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancellables.removeAll()
    }

    /// 运行态轮询统一走 WeChatManager（后台扫描、主线程发布），按钮随发布刷新
    private func startSummaryPolling() {
        weChatManager.startSummaryPolling()
        weChatManager.$runningSummaries
            .removeDuplicates { lhs, rhs in
                lhs.elementsEqual(rhs) { a, b in
                    a.bundleIdentifier == b.bundleIdentifier && a.activeWxid == b.activeWxid
                        && a.expectedWxid == b.expectedWxid && a.displayName == b.displayName
                }
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateStatusButton()
                self.directory.refresh(self.weChatManager)
            }
            .store(in: &cancellables)
    }

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.setAccessibilityLabel("WeClone W+")
        statusMenu = NSMenu()
        statusMenu?.delegate = self
        statusItem?.menu = statusMenu
        updateStatusButton()
        rebuildStatusMenu()
    }

    func setupDashboardWindow(updater: AutoUpdateController) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: DashboardSizing.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.title = "WeClone"
        window.isReleasedWhenClosed = false
        windowSizer.window = window
        window.delegate = windowSizer
        let hosting = NSHostingView(rootView: DashboardView(
            weChatManager: weChatManager, autoUpdate: updater, directory: directory,
            onHeightChange: { [weak self] height in self?.windowSizer.update(height: height) }
        ))
        hosting.sizingOptions = .minSize
        window.contentView = hosting
        window.initialFirstResponder = hosting
        window.contentMinSize = DashboardSizing.minimum
        window.setContentSize(DashboardSizing.defaultContentSize)
        // macOS 26 的 window.center() 会把窗放到屏幕外且缩水，必须显式 setFrameOrigin
        centerDashboardWindow(on: window)
        dashboardWindow = window
    }

    /// 窗口小于内容最小尺寸说明被系统缩水，重新钉回标准尺寸并居中
    private func centerDashboardWindow(on window: NSWindow) {
        if window.frame.width < window.contentMinSize.width {
            window.setContentSize(DashboardSizing.defaultContentSize)
        }
        let size = window.frame.size
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - size.width / 2
        let y = visible.midY - size.height / 2
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func showDashboardWindow() {
        if let window = dashboardWindow, window.frame.width < window.contentMinSize.width {
            centerDashboardWindow(on: window)
        }
        if dashboardWindow?.isMiniaturized == true { dashboardWindow?.deminiaturize(nil) }
        dashboardWindow?.makeKeyAndOrderFront(nil)
        windowSizer.fit()
        NSApp.activate(ignoringOtherApps: true)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // 菜单展开前更新，跟踪期间保留每个菜单项原来的目标。
        guard menu === statusMenu else { return }
        rebuildStatusMenu()
    }

    func updateStatusButton() {
        let summaries = weChatManager.runningSummaries
        let count = summaries.count
        if let button = statusItem?.button {
            button.title = count > 0 ? "W+ \(count)" : "W+"
            button.toolTip = summaries.isEmpty ? "WeClone" : summaries.map {
                $0.displayName + ($0.bindingStatus.contains("账号和绑定不一致") ? " ⚠︎ 账号不一致" : "")
            }.joined(separator: "、")
        }
    }

    func rebuildStatusMenu() {
        guard let menu = statusMenu else { return }
        menu.removeAllItems()

        let snapshot = directory.snapshot
        let summaries = weChatManager.runningSummaries
        let runningIDs = Set(weChatManager.getRunningMainWeChatBundleIds())
        let accounts = QuickAccount.entries(snapshot: snapshot, running: summaries, runningIDs: runningIDs)
        menu.autoenablesItems = false
        for account in accounts {
            let item = account.menuItem(target: self, action: #selector(onSelectAccount(_:)))
            item.isEnabled = !openingIDs.contains(account.id)
            menu.addItem(item)
        }
        if !accounts.isEmpty { menu.addItem(.separator()) }

        func add(_ title: String, _ action: Selector, _ key: String = "", to parent: NSMenu? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            (parent ?? menu).addItem(item)
        }
        let count = runningIDs.count
        let hasFavorites = !snapshot.names.isEmpty
        let activeFavorites = snapshot.rows.filter { $0.expectedWxid != nil && runningIDs.contains($0.bundleIdentifier) }
        if snapshot.names.count > activeFavorites.count {
            add("打开常用账号", #selector(onOpenFavorites))
        }
        if count > 0 || accounts.isEmpty {
            add(count == 0 ? "打开微信" : "再开一个", #selector(onLaunchNewWeChat), "n")
        } else if let first = menu.items.first(where: {
            ($0.representedObject as? QuickAccount)?.id == "com.tencent.xinWeChat"
        }) {
            first.keyEquivalent = "n"
        }
        let launchToItem = NSMenuItem(title: "按数量打开", action: nil, keyEquivalent: "")
        let launchSubmenu = NSMenu()
        let start = max(2, count + 1)
        for number in start...(start + 2) {
            let target = WindowTarget(running: count, total: number)
            let item = NSMenuItem(title: target.menuTitle, action: #selector(onLaunchToCount(_:)), keyEquivalent: "")
            item.tag = number
            item.target = self
            launchSubmenu.addItem(item)
        }
        launchToItem.submenu = launchSubmenu
        menu.addItem(launchToItem)
        if count > 0 { add("退出所有微信…", #selector(onCloseAllWeChat), "k") }

        menu.addItem(.separator())
        add("打开主窗口", #selector(onOpenDashboard), "d")
        let more = NSMenuItem(title: "更多操作", action: nil, keyEquivalent: "")
        let options = NSMenu()
        options.autoenablesItems = false
        if count > 0 {
            add("批量设为常用…", #selector(onRememberRunning), "b", to: options)
            if hasFavorites {
                add("退出所有微信，再打开常用账号…", #selector(onRelaunchByBindings), to: options)
            }
            options.addItem(.separator())
        }
        if weChatManager.canUndoLastAction {
            add("撤销上次操作", #selector(onUndoLastAction), "z", to: options)
        }
        add("复制诊断信息", #selector(onCopyDiagnostics), "c", to: options)
        add("清空备注和常用账号…", #selector(onResetMappings), "r", to: options)
        more.submenu = options
        menu.addItem(more)
        menu.addItem(.separator())
        add("退出 WeClone", #selector(onQuitApp), "q")
        updateStatusButton()
    }

    /// 耗时的打开和克隆操作串行执行，避免连续点击时同时创建同一个副本。
    private let launchQueue = DispatchQueue(label: "com.weclone.menu.launch", qos: .userInitiated)

    private func launchInBackground(_ action: @escaping (WeChatManager) -> Void) {
        let manager = weChatManager
        launchQueue.async(execute: DispatchWorkItem {
            action(manager)
            manager.refreshSummariesNow()
        })
    }

    @objc func onSelectAccount(_ sender: NSMenuItem) {
        guard let account = sender.representedObject as? QuickAccount else { return }
        let id = account.id
        let running = weChatManager.getRunningMainWeChatBundleIds().contains(id)
        switch account.action(isRunningNow: running) {
        case .activate:
            if !weChatManager.activateInstance(bundleId: id) {
                weChatManager.refreshSummariesNow()
                showDashboardWindow()
            }
            return
        case .refresh:
            weChatManager.refreshSummariesNow()
            showDashboardWindow()
            return
        case .open:
            break
        }
        guard openingIDs.insert(id).inserted else { return }
        launchInBackground { [weak self] manager in
            let result = manager.openInstance(bundleId: id)
            DispatchQueue.main.async { [weak self] in
                self?.openingIDs.remove(id)
                if result.hasPrefix("无法") { self?.showDashboardWindow() }
            }
        }
    }

    @objc func onLaunchNewWeChat() {
        let reserved = weChatManager.restorableIDs
        launchInBackground { _ = $0.launchNewWeChat(reserving: reserved) }
    }

    @objc func onLaunchToCount(_ sender: NSMenuItem) {
        let number = sender.tag
        let reserved = weChatManager.restorableIDs
        launchInBackground { $0.launchWeChatUpTo(number, reserving: reserved) }
    }

    @objc func onOpenDashboard() {
        showDashboardWindow()
    }

    @objc func onOpenFavorites() {
        guard !weChatManager.rememberedWindowNames.isEmpty else {
            showDashboardWindow()
            return
        }
        launchInBackground { _ = $0.openFavorites() }
    }

    @objc func onRememberRunning() {
        guard confirm("将已登录的账号设为常用？", detail: "最多添加前 4 个识别到的账号。换过账号的微信会改用当前账号。", action: "设为常用") else { return }
        _ = weChatManager.autoBindRunningInstances(limit: 4)
        weChatManager.refreshSummariesNow()
        updateStatusButton()
    }

    @objc func onRelaunchByBindings() {
        let names = weChatManager.rememberedWindowNames
        guard !names.isEmpty else {
            showDashboardWindow()
            return
        }
        let running = weChatManager.getRunningWeChatCount() > 0
        if running && !confirm("退出所有微信，再打开常用账号？",
                               detail: "只会重新打开 \(names.joined(separator: "、"))。", action: "退出并重开") { return }
        launchInBackground { _ = $0.relaunchByBindings(allowClosing: running) }
    }

    @objc func onCloseAllWeChat() {
        guard confirm("退出所有微信？", detail: "所有正在运行的微信都会退出。", action: "全部退出") else { return }
        weChatManager.closeAllWeChat()
        updateStatusButton()
    }

    private func confirm(_ title: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc func onResetMappings() {
        guard confirm("清空全部备注和常用账号？", detail: "不会删除聊天数据，也不会退出微信。", action: "清除") else { return }
        _ = weChatManager.resetLocalMappingsForExport()
        directory.refresh(weChatManager)
        weChatManager.refreshSummariesNow()
        updateStatusButton()
    }

    @objc func onUndoLastAction() {
        _ = weChatManager.undoLastOperation()
        directory.refresh(weChatManager)
        weChatManager.refreshSummariesNow()
        updateStatusButton()
    }

    @objc func onCopyDiagnostics() {
        _ = weChatManager.copyDiagnosticsToPasteboard()
    }

    @objc func onQuitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// 应用在前台时也以横幅形式展示串号提醒
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
