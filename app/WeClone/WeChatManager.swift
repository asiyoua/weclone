import Foundation
import Cocoa
import UserNotifications

class WeChatManager: ObservableObject {
    struct FirstRunState {
        let isFirstRun: Bool
        let duplicateAppPaths: [String]
    }

    struct LaunchLogEntry: Identifiable {
        let id = UUID()
        let timestamp: Date
        let displayName: String
        let bundleIdentifier: String
        let appPath: String
        let status: String
        let detail: String
    }

    struct RunningInstanceSummary: Identifiable {
        let id = UUID()
        let bundleIdentifier: String
        let displayName: String
        let activeWxid: String?
        let expectedWxid: String?
        let bindingStatus: String
    }

    struct InstanceStoragePath: Identifiable {
        let id = UUID()
        let appName: String
        let bundleIdentifier: String
        let containerPath: String
        let exists: Bool
        let wechatFilesPath: String
        let wechatFilesExists: Bool
        let activeWxid: String?
        let wxidCount: Int
        let expectedWxid: String?
        let bindingStatus: String
        /// 目录在但读不进去：macOS 会保护其他应用的容器数据，需要完全磁盘访问授权
        let unreadable: Bool
    }

    private struct TrashedItem {
        let originalPath: String
        let trashedPath: String
    }

    private enum UndoOperation {
        case restoreMappings(aliases: [String: String], expectedWxids: [String: String])
        case restoreTrashedItems(items: [TrashedItem], ids: Set<String>, aliases: [String: String], expected: [String: String])
    }

    private let cloneRootDirectory: String = {
        let path = "\(NSHomeDirectory())/Applications/WeCloneClones"
        try? FileManager.default.createDirectory(
            atPath: path,
            withIntermediateDirectories: true
        )
        return path
    }()
    private let aliasStoreKey = "weclone.instance.aliases"
    private let expectedWxidStoreKey = "weclone.instance.expected_wxid"
    private let firstRunDoneKey = "weclone.first_run_done"
    @Published private(set) var launchLogs: [LaunchLogEntry] = []
    @Published private(set) var lastOperationMessage: String = ""
    @Published private(set) var canUndoLastAction: Bool = false
    /// 运行中实例摘要，由轮询在后台扫描后于主线程发布，界面与菜单栏共用
    @Published private(set) var runningSummaries: [RunningInstanceSummary] = []
    private var pendingUndoOperation: UndoOperation?
    private var summaryPollingTimer: Timer?
    /// 串号提醒开关（系统通知），持久化到 UserDefaults
    @Published var mismatchAlertEnabled: Bool {
        didSet {
            UserDefaults.standard.set(mismatchAlertEnabled, forKey: mismatchAlertEnabledKey)
        }
    }
    private let mismatchAlertEnabledKey = "weclone.mismatch_alert_enabled"
    /// 上一轮处于「账号对不上」状态的实例，只在状态变化时提醒，避免重复轰炸
    private var lastMismatchBundleIds: Set<String> = []

    init() {
        if UserDefaults.standard.object(forKey: mismatchAlertEnabledKey) == nil {
            mismatchAlertEnabled = true
        } else {
            mismatchAlertEnabled = UserDefaults.standard.bool(forKey: mismatchAlertEnabledKey)
        }
        ensureAliasDefaults()
    }

    /// 获取当前运行的微信数量
    func getRunningWeChatCount() -> Int {
        NSWorkspace.shared.runningApplications.filter(isMainWeChatApp).count
    }

    @MainActor
    var restorableIDs: Set<String> {
        if case let .restoreTrashedItems(_, ids, _, _) = pendingUndoOperation { return ids }
        return []
    }

    /// 「添加微信」专用。与按数量打开不同，不能复用已退出的微信。
    func addWeChat(reserving ids: Set<String>) -> String {
        guard let source = findWeChatApp() else { return "未找到微信，请先安装微信。" }
        guard let (id, path) = createWeChat(source: source, reserving: ids) else {
            return "添加失败，请检查磁盘空间和应用目录权限。"
        }
        let name = getInstanceDisplayName(for: id)
        return launchApp(at: path, bundleIdentifier: id)
            ? "已添加「\(name)」，请在新窗口登录。"
            : "已添加「\(name)」，请在列表中点「打开」重试。"
    }

    /// 所有新建入口共用编号检查。应用移走后，原来的聊天数据可能还在。
    private func createWeChat(source: URL, reserving ids: Set<String>) -> (id: String, path: String)? {
        let known = Set(listKnownBundleIdentifiers()).union(ids)
            .union(loadExpectedWxids().keys).union(loadAliases().keys)
        let number = NewWeChat.nextNumber(knownIDs: known) { index in
            FileManager.default.fileExists(atPath: "\(cloneRootDirectory)/WeChat\(index).app") ||
            FileManager.default.fileExists(atPath: "\(NSHomeDirectory())/Library/Containers/com.tencent.xinWeChat.multi\(index)")
        }
        guard let number, let path = ensureClonedWeChat(sourcePath: source.path, cloneIndex: number, mode: .add)
        else { return nil }
        return ("com.tencent.xinWeChat.multi\(number)", path)
    }

    /// 菜单栏「再开一个」和「按数量打开」优先复用未运行的微信。
    func launchNewWeChat(reserving ids: Set<String>) -> String? {
        let unavailable = Set(getRunningMainWeChatBundleIds()).union(ids)
        let installed = listCloneApps().compactMap { app -> Int? in
            guard let number = WeChatMaintenance.cloneNumber(app.bundleId),
                  app.path == "\(cloneRootDirectory)/WeChat\(number).app" else { return nil }
            return number
        }
        if let id = NewWeChat.idleID(installedClones: installed, excluding: unavailable) {
            return launchInstance(for: id) ? id : nil
        }
        guard let source = findWeChatApp(),
              let (id, path) = createWeChat(source: source, reserving: unavailable) else { return nil }
        return launchApp(at: path, bundleIdentifier: id) ? id : nil
    }

    /// 启动指定路径的应用
    private func launchApp(at path: String, bundleIdentifier: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else {
            appendLaunchLog(
                bundleIdentifier: bundleIdentifier,
                appPath: path,
                status: "失败",
                detail: "应用路径不存在"
            )
            return false
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", "-a", path]
        do {
            try task.run()
            appendLaunchLog(
                bundleIdentifier: bundleIdentifier,
                appPath: path,
                status: "已发起",
                detail: "已请求启动实例"
            )
            return true
        } catch {
            appendLaunchLog(
                bundleIdentifier: bundleIdentifier,
                appPath: path,
                status: "失败",
                detail: "启动命令失败: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// 关闭所有微信实例
    func closeAllWeChat() {
        let weChatApps = NSWorkspace.shared.runningApplications.filter(isMainWeChatApp)

        for app in weChatApps {
            app.terminate()
        }
    }

    /// 只关闭指定实例的微信主进程
    func closeWeChatInstance(bundleId: String) {
        NSWorkspace.shared.runningApplications
            .filter { isMainWeChatApp($0) && $0.bundleIdentifier == bundleId }
            .forEach { $0.terminate() }
    }

    /// 点「打开」时复查进程，避免轮询间隙把刚启动的微信当成重启目标。
    func openInstance(bundleId: String) -> String {
        let name = getInstanceDisplayName(for: bundleId)
        guard !getRunningMainWeChatBundleIds().contains(bundleId) else {
            return "「\(name)」已在运行。"
        }
        return launchInstance(for: bundleId)
            ? "已请求打开「\(name)」。"
            : "无法打开「\(name)」，请检查微信是否已安装。"
    }

    /// 勾选的微信可能已退出列表或被其他入口打开，不能用别的微信代替它。
    func openSelected(_ ids: [String]) -> String {
        var opened = 0
        var failed: [String] = []
        let available = Set(listKnownBundleIdentifiers())
        for id in ids where !getRunningMainWeChatBundleIds().contains(id) {
            if available.contains(id), launchInstance(for: id) {
                opened += 1
            } else {
                failed.append(getInstanceDisplayName(for: id))
            }
        }
        if !failed.isEmpty { return "\(failed.joined(separator: "、")) 打开失败，请刷新后重试。" }
        return opened == 0 ? "所选微信已在运行。" : "已请求打开 \(opened) 个微信。"
    }

    /// 只激活选中的微信主进程。若刚退出，不另开一个微信。
    @MainActor
    func activateInstance(bundleId: String) -> Bool {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        guard let app = apps.first(where: isMainWeChatApp) else { return false }
        if app.isHidden { app.unhide() }
        return app.activate(options: [.activateAllWindows])
    }

    /// 重启单个实例：运行中先退出，进程结束后再按原样开回来
    func relaunchInstance(bundleId: String) -> String {
        let name = getInstanceDisplayName(for: bundleId)
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            isMainWeChatApp($0) && $0.bundleIdentifier == bundleId
        }
        for app in runningApps {
            app.terminate()
        }
        if !runningApps.isEmpty {
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline,
                  NSWorkspace.shared.runningApplications.contains(where: {
                      isMainWeChatApp($0) && $0.bundleIdentifier == bundleId
                  }) {
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        if launchInstance(for: bundleId) {
            return "\(name)：已发起重启。"
        }
        return "\(name)：重启失败，请检查微信是否已安装。"
    }

    /// 仅向当前副本发出一次正常退出请求。取消、超时或有同名的其他程序时保留文件。
    private func quitForRemoval(id: String, program: String) -> Bool {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter(isMainWeChatApp)
        if apps.isEmpty { return true }
        guard apps.count == 1, let app = apps.first,
              app.bundleURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: program).resolvingSymlinksInPath().path,
              app.terminate() else { return false }
        let deadline = Date().addingTimeInterval(8)
        while !app.isTerminated && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.15)
        }
        return app.isTerminated
    }

    /// 退出前后都要核对选择时的程序、备注与登录账号，不能把后来登录的微信一并移除。
    func performMaintenance(_ request: WeChatMaintenance) -> String {
        let source = request.action == .repair ? findWeChatApp() : nil
        var moved: [TrashedItem] = []
        var removed = Set<String>()
        let aliases = loadAliases()
        let expected = loadExpectedWxids()
        var completed: [String] = []
        var failed: [String] = []
        var didNotQuit: String?
        let order = sortedBundleIds(Array(Set(listKnownBundleIdentifiers())))

        for item in request.targets {
            let id = item.bundleIdentifier
            guard let index = WeChatMaintenance.cloneNumber(id) else { continue }
            let program = "\(cloneRootDirectory)/WeChat\(index).app"
            func matchesSelection() -> Bool {
                let account = detectWxidInfo(in: item.wechatFilesPath)
                return readBundleIdentifier(fromAppPath: program) == id &&
                    account.activeWxid == item.activeWxid && account.wxidCount == item.wxidCount &&
                    account.unreadable == item.unreadable &&
                    WeChatNames.make(orderedIDs: order, aliases: loadAliases())[id] == item.appName &&
                    getExpectedWxid(for: id) == item.expectedWxid
            }
            if request.quitBeforeRemoval == id {
                guard matchesSelection() else {
                    failed.append(item.appName)
                    continue
                }
                guard quitForRemoval(id: id, program: program) else {
                    didNotQuit = item.appName
                    continue
                }
            }
            if request.action == .remove { cloneWriteLock.lock() }
            defer { if request.action == .remove { cloneWriteLock.unlock() } }
            guard matchesSelection(), !getRunningMainWeChatBundleIds().contains(id) else {
                failed.append(item.appName)
                continue
            }
            switch request.action {
            case .repair:
                guard let source, ensureClonedWeChat(sourcePath: source.path, cloneIndex: index,
                                                     mode: .repair) != nil else {
                    failed.append(item.appName)
                    continue
                }
            case .remove:
                guard let app = moveToTrash(path: program) else {
                    failed.append(item.appName)
                    continue
                }
                let data = "\(NSHomeDirectory())/Library/Containers/\(id)"
                if FileManager.default.fileExists(atPath: data) {
                    guard let container = moveToTrash(path: data) else {
                        if !restoreFromTrash(trashedPath: app.trashedPath, originalPath: app.originalPath) {
                            moved.append(app)
                            removed.insert(id)
                        }
                        failed.append(item.appName)
                        continue
                    }
                    moved.append(container)
                }
                moved.append(contentsOf: trashCloneSidecars(forBundleId: id))
                moved.append(app)
                removed.insert(id)
            }
            completed.append(item.appName)
        }

        if !moved.isEmpty {
            saveAliases(loadAliases().filter { !removed.contains($0.key) })
            saveExpectedWxids(loadExpectedWxids().filter { !removed.contains($0.key) })
            setUndoOperation(.restoreTrashedItems(items: moved, ids: removed,
                aliases: aliases.filter { removed.contains($0.key) },
                expected: expected.filter { removed.contains($0.key) }))
        }
        var results: [String] = []
        if let name = didNotQuit { results.append("「\(name)」未能退出，未删除。请先退出这个微信再试。") }
        if !completed.isEmpty {
            let names = completed.joined(separator: "、")
            results.append(request.action == .repair ? "已修复 \(names)。" : "已将 \(names) 和本机聊天数据移到废纸篓。")
        }
        if !failed.isEmpty { results.append("\(failed.joined(separator: "、")) 操作失败，请刷新后重试。") }
        return results.joined()
    }

    /// 副本是否需要重建（落后于原版微信，或尚未禁用自带 Sparkle 自动更新）
    func cloneNeedsSync(bundleId: String) -> Bool {
        guard bundleId != "com.tencent.xinWeChat",
              let index = cloneIndex(fromBundleId: bundleId) else {
            return false
        }
        let clonePath = "\(cloneRootDirectory)/WeChat\(index).app"
        guard FileManager.default.fileExists(atPath: clonePath) else {
            return false
        }
        if cloneNeedsSparkleHardening(at: clonePath) {
            return true
        }
        guard let source = findWeChatApp() else {
            return false
        }
        return needsUpdate(clonePath: clonePath, sourcePath: source.path)
    }

    /// 副本是否尚未在 Info.plist 中禁用自带 Sparkle 自动更新
    func cloneNeedsSparkleFix(bundleId: String) -> Bool {
        guard bundleId != "com.tencent.xinWeChat",
              let index = cloneIndex(fromBundleId: bundleId) else {
            return false
        }
        let clonePath = "\(cloneRootDirectory)/WeChat\(index).app"
        guard FileManager.default.fileExists(atPath: clonePath) else {
            return false
        }
        return cloneNeedsSparkleHardening(at: clonePath)
    }

    /// 启动时后台静默加固既有旧副本：关闭 Sparkle 自动更新偏好，未运行的顺手清掉卡住的更新缓存
    func hardenExistingClonesOnLaunch() {
        let running = Set(getRunningMainWeChatBundleIds())
        for clone in listCloneApps() where cloneNeedsSparkleHardening(at: clone.path) {
            let isRunning = running.contains(clone.bundleId)
            disableSparkleAutoUpdate(forBundleId: clone.bundleId, clearCache: !isRunning)
        }
    }

    /// 只计普通文件的分配块。微信常将同一附件硬链接到多个目录，每个账号内只计一次。
    static func directorySize(_ path: String) -> Int64? {
        struct FileID: Hashable {
            let device: dev_t
            let inode: ino_t
        }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        var incomplete = false
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
            errorHandler: { _, error in
                let failure = error as NSError
                if failure.domain == NSCocoaErrorDomain && failure.code == NSFileReadNoSuchFileError { return true }
                incomplete = true
                return false
            }) else { return nil }

        var seen = Set<FileID>()
        var total: Int64 = 0
        for case let file as URL in entries {
            guard lstat(file.path, &info) == 0 else {
                // 微信可能在扫描途中移走临时文件，其他错误不能当成 0 字节。
                if errno == ENOENT { continue }
                return nil
            }
            guard info.st_mode & S_IFMT == S_IFREG else { continue }
            if info.st_nlink > 1, !seen.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted {
                continue
            }
            total += info.st_blocks * 512
        }
        return incomplete ? nil : total
    }

    /// 启动指定数量的微信（总数）
    func launchWeChatUpTo(_ targetCount: Int, reserving ids: Set<String>) {
        // open 返回时进程可能还没出现，已发出请求的微信也要计入本批次。
        var pending = Set<String>()
        let needed = max(0, targetCount - getRunningWeChatCount())
        for _ in 0..<needed {
            let active = Set(getRunningMainWeChatBundleIds()).union(pending)
            guard active.count < targetCount,
                  let id = launchNewWeChat(reserving: ids.union(pending)) else { break }
            pending.insert(id)
            if active.count + 1 < targetCount { Thread.sleep(forTimeInterval: 0.6) }
        }
    }

    private enum CloneMode { case open, add, repair }
    private let cloneWriteLock = NSLock()

    /// 主窗口与菜单栏可能同时请求同一编号，串行处理程序包的写入。
    private func ensureClonedWeChat(sourcePath: String, cloneIndex: Int, mode: CloneMode = .open) -> String? {
        cloneWriteLock.lock()
        defer { cloneWriteLock.unlock() }
        let clonedPath = "\(cloneRootDirectory)/WeChat\(cloneIndex).app"
        let bundleId = "com.tencent.xinWeChat.multi\(cloneIndex)"

        let isRunning = getRunningMainWeChatBundleIds().contains(bundleId)
        let existingExists = FileManager.default.fileExists(atPath: clonedPath)
        var canFallbackToExisting = false

        if mode == .add && (isRunning || existingExists) { return nil }
        if mode == .repair && (isRunning || !existingExists) { return nil }
        if existingExists && mode == .open {
            if isRunning {
                disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: false)
                return clonedPath
            }
            // 副本身份不对（改名失败或来历不明的手工拷贝）不能继续回退使用，必须重建替换
            let existingBundleId = readBundleIdentifier(fromAppPath: clonedPath)
            if existingBundleId != bundleId {
                appendLaunchLog(
                    bundleIdentifier: bundleId,
                    appPath: clonedPath,
                    status: "重建中",
                    detail: "副本身份不对（标成了 \(existingBundleId ?? "未知")），正在重建"
                )
            } else if needsUpdate(clonePath: clonedPath, sourcePath: sourcePath) {
                canFallbackToExisting = true
                appendLaunchLog(
                    bundleIdentifier: bundleId,
                    appPath: clonedPath,
                    status: "同步中",
                    detail: "检测到原版微信已更新，正在重建克隆"
                )
            } else if cloneNeedsSparkleHardening(at: clonedPath) {
                canFallbackToExisting = true
                appendLaunchLog(
                    bundleIdentifier: bundleId,
                    appPath: clonedPath,
                    status: "重建中",
                    detail: "检测到副本未禁用自带自动更新，正在重建"
                )
            } else {
                disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: true)
                return clonedPath
            }
        }

        // 先在同级临时目录完成复制、改元数据与签名，全部成功后再原子替换旧副本，
        // 避免重建中途因磁盘满等原因失败导致旧副本消失
        let pid = ProcessInfo.processInfo.processIdentifier
        let stagingPath = "\(cloneRootDirectory)/.WeChat\(cloneIndex).app.staging.\(pid)"
        let backupPath = "\(cloneRootDirectory)/.WeChat\(cloneIndex).app.old.\(pid)"
        let fm = FileManager.default
        try? fm.removeItem(atPath: stagingPath)
        try? fm.removeItem(atPath: backupPath)

        guard copyBundleWithCloneSupport(from: sourcePath, to: stagingPath) else {
            try? fm.removeItem(atPath: stagingPath)
            appendLaunchLog(
                bundleIdentifier: bundleId,
                appPath: clonedPath,
                status: canFallbackToExisting ? "同步失败" : "失败",
                detail: canFallbackToExisting ? "复制新版微信失败，将保留并使用旧版启动" : "复制微信失败"
            )
            if canFallbackToExisting {
                disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: true)
                return clonedPath
            }
            return nil
        }

        guard updateBundleMetadata(appPath: stagingPath, bundleId: bundleId, displayName: "WeChat\(cloneIndex)"),
              readBundleIdentifier(fromAppPath: stagingPath) == bundleId else {
            try? fm.removeItem(atPath: stagingPath)
            appendLaunchLog(
                bundleIdentifier: bundleId,
                appPath: clonedPath,
                status: canFallbackToExisting ? "同步失败" : "失败",
                detail: canFallbackToExisting ? "更新克隆应用元数据失败，已清理临时残留并将使用旧版启动" : "更新克隆应用元数据失败，已清理残留"
            )
            if canFallbackToExisting {
                disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: true)
                return clonedPath
            }
            return nil
        }

        let signed = signApp(appPath: stagingPath)
        if mode != .open && (!signed || getRunningMainWeChatBundleIds().contains(bundleId)) {
            try? fm.removeItem(atPath: stagingPath)
            return nil
        }

        do {
            if mode != .add && fm.fileExists(atPath: clonedPath) {
                try fm.moveItem(atPath: clonedPath, toPath: backupPath)
            }
            do {
                try fm.moveItem(atPath: stagingPath, toPath: clonedPath)
            } catch {
                if fm.fileExists(atPath: backupPath) {
                    try? fm.moveItem(atPath: backupPath, toPath: clonedPath)
                }
                try? fm.removeItem(atPath: stagingPath)
                throw error
            }
            if fm.fileExists(atPath: backupPath) {
                try? fm.removeItem(atPath: backupPath)
            }
        } catch {
            try? fm.removeItem(atPath: stagingPath)
            appendLaunchLog(
                bundleIdentifier: bundleId,
                appPath: clonedPath,
                status: canFallbackToExisting ? "同步失败" : "失败",
                detail: canFallbackToExisting
                    ? "替换旧版克隆失败，将使用旧版启动: \(error.localizedDescription)"
                    : "写入克隆应用失败: \(error.localizedDescription)"
            )
            if canFallbackToExisting && fm.fileExists(atPath: clonedPath) {
                disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: true)
                return clonedPath
            }
            return nil
        }

        disableSparkleAutoUpdate(forBundleId: bundleId, clearCache: !isRunning)
        return clonedPath
    }

    /// 用 APFS 写时复制克隆应用包：整树瞬时完成，实际新增磁盘占用远小于完整拷贝。
    /// clonefile 失败（非 APFS 卷、跨卷等）时回退逐文件克隆，再回退普通拷贝。
    private func copyBundleWithCloneSupport(from sourcePath: String, to destPath: String) -> Bool {
        let source = sourcePath as NSString
        let dest = destPath as NSString
        if clonefile(source.fileSystemRepresentation, dest.fileSystemRepresentation, 0) == 0 {
            return true
        }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        if copyfile(sourcePath, destPath, state, flags) == 0 {
            return true
        }
        do {
            try FileManager.default.copyItem(atPath: sourcePath, toPath: destPath)
            return true
        } catch {
            return false
        }
    }

    /// 更新克隆应用的 bundle 信息并禁用自带 Sparkle 自动更新，避免实例互斥及重签名后的更新死循环
    private func updateBundleMetadata(appPath: String, bundleId: String, displayName: String) -> Bool {
        let plistPath = "\(appPath)/Contents/Info.plist"
        let plistURL = URL(fileURLWithPath: plistPath)
        guard let data = try? Data(contentsOf: plistURL) else {
            return false
        }
        var format: PropertyListSerialization.PropertyListFormat = .xml
        guard var plist = (try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: &format
        )) as? [String: Any] else {
            return false
        }

        plist["CFBundleIdentifier"] = bundleId
        plist["CFBundleName"] = displayName
        plist["CFBundleDisplayName"] = displayName

        // 副本改了 Bundle ID 且为临时签名，Sparkle 自更新无法通过校验，
        // 还会反复拉起 Updater 触发 lsd 重写 LaunchServices 缓存导致磁盘泄漏
        plist["SUEnableAutomaticChecks"] = false
        plist["SUAutomaticallyUpdate"] = false
        plist["SUAllowsAutomaticUpdates"] = false
        plist["SUEnableInstallerLauncherService"] = false
        plist["SUEnableDownloaderService"] = false
        plist["SUScheduledCheckInterval"] = 0
        plist.removeValue(forKey: "SUFeedURL")

        guard let updatedData = try? PropertyListSerialization.data(
            fromPropertyList: plist,
            format: format,
            options: 0
        ) else {
            return false
        }
        do {
            try updatedData.write(to: plistURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 检查既有副本是否尚未在 Info.plist 中禁用 Sparkle 自动更新
    private func cloneNeedsSparkleHardening(at appPath: String) -> Bool {
        let plistPath = "\(appPath)/Contents/Info.plist"
        guard let data = FileManager.default.contents(atPath: plistPath),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = raw as? [String: Any] else {
            return false
        }
        let autoChecksDisabled = (plist["SUEnableAutomaticChecks"] as? Bool) == false
        let installerDisabled = (plist["SUEnableInstallerLauncherService"] as? Bool) == false
        return !(autoChecksDisabled && installerDisabled)
    }

    /// 在用户偏好与沙盒容器中关闭副本的 Sparkle 自动更新，并按需清理残余更新缓存
    private func disableSparkleAutoUpdate(forBundleId bundleId: String, clearCache: Bool) {
        let home = NSHomeDirectory()
        var domains = [bundleId]
        let containerPrefsDir = "\(home)/Library/Containers/\(bundleId)/Data/Library/Preferences"
        if FileManager.default.fileExists(atPath: containerPrefsDir) {
            domains.append("\(containerPrefsDir)/\(bundleId)")
        }

        for domain in domains {
            runDefaultsWrite(domain: domain, key: "SUEnableAutomaticChecks", flag: "-bool", value: "false")
            runDefaultsWrite(domain: domain, key: "SUAutomaticallyUpdate", flag: "-bool", value: "false")
            runDefaultsWrite(domain: domain, key: "SUScheduledCheckInterval", flag: "-int", value: "0")
        }

        guard clearCache else { return }
        let cachePaths = [
            "\(home)/Library/Caches/\(bundleId)/org.sparkle-project.Sparkle",
            "\(home)/Library/Containers/\(bundleId)/Data/Library/Caches/org.sparkle-project.Sparkle"
        ]
        for path in cachePaths where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func runDefaultsWrite(domain: String, key: String, flag: String, value: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["write", domain, key, flag, value]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            // 偏好写入失败不阻断启动，Info.plist 已做兜底
        }
    }

    /// 对克隆应用做 --deep ad-hoc 签名，保证主进程与 WeChatAppEx 等子进程签名身份一致。
    /// 2026-12-18 实测：只签顶层（不加 --deep）虽能启动并收发消息，但 WeChatAppEx 仍保留
    /// 原版腾讯 TeamID 签名导致无法拉起，小程序/视频号等内置页面白屏，因此必须使用 --deep。
    private func signApp(appPath: String) -> Bool {
        runCodesign(arguments: ["--force", "--deep", "--sign", "-", appPath])
    }

    private func runCodesign(arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// 清理副本在 Caches / Preferences 下的附属残留，统一移入废纸篓以支持撤销
    private func trashCloneSidecars(forBundleId bundleId: String) -> [TrashedItem] {
        guard bundleId != "com.tencent.xinWeChat" else { return [] }
        let home = NSHomeDirectory()
        let paths = [
            "\(home)/Library/Caches/\(bundleId)",
            "\(home)/Library/Preferences/\(bundleId).plist"
        ]
        var trashed: [TrashedItem] = []
        for path in paths {
            if let item = moveToTrash(path: path) {
                trashed.append(item)
            }
        }
        return trashed
    }

    /// 获取每个微信实例的数据容器目录
    func getInstanceStoragePaths() -> [InstanceStoragePath] {
        var result: [InstanceStoragePath] = []
        let uniqueBundleIds = sortedBundleIds(Array(Set(listKnownBundleIdentifiers())))
        ensureAliasDefaults()
        let names = WeChatNames.make(orderedIDs: uniqueBundleIds, aliases: loadAliases())
        for bundleId in uniqueBundleIds {
            let containerPath = "\(NSHomeDirectory())/Library/Containers/\(bundleId)"
            let wechatFilesPath = "\(containerPath)/Data/Documents/xwechat_files"
            let appName = names[bundleId] ?? "微信"
            let wxidInfo = detectWxidInfo(in: wechatFilesPath)
            let expectedWxid = getExpectedWxid(for: bundleId)
            result.append(
                InstanceStoragePath(
                    appName: appName,
                    bundleIdentifier: bundleId,
                    containerPath: containerPath,
                    exists: FileManager.default.fileExists(atPath: containerPath),
                    wechatFilesPath: wechatFilesPath,
                    wechatFilesExists: FileManager.default.fileExists(atPath: wechatFilesPath),
                    activeWxid: wxidInfo.activeWxid,
                    wxidCount: wxidInfo.wxidCount,
                    expectedWxid: expectedWxid,
                    bindingStatus: computeBindingStatus(activeWxid: wxidInfo.activeWxid, expectedWxid: expectedWxid),
                    unreadable: wxidInfo.unreadable
                )
            )
        }

        return result
    }

    /// 启动运行态轮询：主线程读取运行中的应用列表，磁盘扫描放后台线程，结果在主线程发布
    func startSummaryPolling(interval: TimeInterval = 5.0) {
        summaryPollingTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refreshSummariesNow()
        }
        summaryPollingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshSummariesNow()
    }

    func refreshSummariesNow() {
        runOnMain { [weak self] in
            guard let self else { return }
            let bundleIds = self.sortedBundleIds(Array(Set(self.getRunningMainWeChatBundleIds())))
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                let summaries = self.buildRunningInstanceSummaries(for: bundleIds)
                DispatchQueue.main.async {
                    self.publishSummaries(summaries)
                }
            }
        }
    }

    /// 主线程发布运行态，并对新出现的串号实例发系统提醒
    private func publishSummaries(_ summaries: [RunningInstanceSummary]) {
        var currentMismatch = Set<String>()
        for summary in summaries {
            guard let active = summary.activeWxid, !active.isEmpty,
                  let expected = summary.expectedWxid, !expected.isEmpty,
                  active != expected else { continue }
            currentMismatch.insert(summary.bundleIdentifier)
        }
        let freshMismatches = currentMismatch.subtracting(lastMismatchBundleIds)
        lastMismatchBundleIds = currentMismatch
        runningSummaries = summaries

        guard mismatchAlertEnabled, !freshMismatches.isEmpty else { return }
        for summary in summaries where freshMismatches.contains(summary.bundleIdentifier) {
            postMismatchNotification(for: summary)
        }
    }

    private func postMismatchNotification(for summary: RunningInstanceSummary) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                self?.addMismatchNotification(for: summary)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted {
                        self?.addMismatchNotification(for: summary)
                    }
                }
            default:
                break
            }
        }
    }

    private func addMismatchNotification(for summary: RunningInstanceSummary) {
        let content = UNMutableNotificationContent()
        content.title = "微信账号不一致"
        content.body = "「\(summary.displayName)」登录的账号与常用账号不同，请在发消息前确认。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "weclone.mismatch.\(summary.bundleIdentifier)",
            content: content,
            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func shortWxid(_ wxid: String?) -> String {
        guard let wxid, !wxid.isEmpty else { return "（无）" }
        guard wxid.count > 12 else { return wxid }
        return "\(wxid.prefix(6))…\(wxid.suffix(4))"
    }

    func getRunningInstanceSummaries() -> [RunningInstanceSummary] {
        // 同一 bundleId 跑出多个进程时只算一个窗口，避免重复卡片
        let bundleIds = sortedBundleIds(Array(Set(getRunningMainWeChatBundleIds())))
        return buildRunningInstanceSummaries(for: bundleIds)
    }

    private func buildRunningInstanceSummaries(for bundleIds: [String]) -> [RunningInstanceSummary] {
        bundleIds.map { bundleId in
            let wechatFilesPath = "\(NSHomeDirectory())/Library/Containers/\(bundleId)/Data/Documents/xwechat_files"
            let wxidInfo = detectWxidInfo(in: wechatFilesPath)
            let expectedWxid = getExpectedWxid(for: bundleId)
            return RunningInstanceSummary(
                bundleIdentifier: bundleId,
                displayName: getInstanceDisplayName(for: bundleId),
                activeWxid: wxidInfo.activeWxid,
                expectedWxid: expectedWxid,
                bindingStatus: computeBindingStatus(activeWxid: wxidInfo.activeWxid, expectedWxid: expectedWxid)
            )
        }
    }

    func setInstanceDisplayName(_ displayName: String, for bundleId: String) {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        var aliases = loadAliases()
        if trimmed.isEmpty {
            aliases.removeValue(forKey: bundleId)
        } else {
            aliases[bundleId] = trimmed
        }
        saveAliases(aliases)
    }

    func bindExpectedWxid(_ wxid: String?, for bundleId: String) {
        let trimmed = (wxid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var store = loadExpectedWxids()
        if trimmed.isEmpty {
            store.removeValue(forKey: bundleId)
        } else {
            store[bundleId] = trimmed
        }
        saveExpectedWxids(store)
    }

    private var rememberedBundleIds: [String] {
        sortedBundleIds(Array(loadExpectedWxids().keys))
    }

    var rememberedWindowNames: [String] {
        rememberedBundleIds.map { getInstanceDisplayName(for: $0) }
    }

    /// 一起打开常用账号时，已打开的微信保持原状。
    func openFavorites() -> String {
        let ids = rememberedBundleIds
        guard !ids.isEmpty else { return "请先在「微信多开」中设为常用。" }
        let running = Set(getRunningMainWeChatBundleIds())
        let unopened = ids.filter { !running.contains($0) }
        guard !unopened.isEmpty else { return "常用账号都已打开。" }
        return unopened.map { openInstance(bundleId: $0) }.joined(separator: " ")
    }

    /// 按已绑定实例重启，避免运行态混乱（不自动改账号，仅重建实例入口顺序）
    func relaunchByBindings(allowClosing: Bool) -> String {
        let boundBundleIds = rememberedBundleIds
        guard !boundBundleIds.isEmpty else {
            return "登录微信后，在「微信多开」中点「设为常用」。"
        }

        if !getRunningMainWeChatBundleIds().isEmpty {
            guard allowClosing else { return "已有微信在运行，请确认是否要退出并重开。" }
            closeAllWeChat()
            Thread.sleep(forTimeInterval: 1.0)
        }

        var launched: [String] = []
        var failed: [String] = []
        for bundleId in boundBundleIds {
            if launchInstance(for: bundleId) {
                launched.append(getInstanceDisplayName(for: bundleId))
            } else {
                failed.append(getInstanceDisplayName(for: bundleId))
            }
            Thread.sleep(forTimeInterval: 0.6)
        }

        if failed.isEmpty {
            return "已请求打开：\(launched.joined(separator: "、"))"
        }
        return "部分窗口打开失败，已请求打开：\(launched.joined(separator: "、"))；失败：\(failed.joined(separator: "、"))"
    }

    /// 将当前运行实例按当前活跃 wxid 一键绑定（默认最多绑定前两个）
    func autoBindRunningInstances(limit: Int = 2) -> String {
        let normalizedLimit = max(1, limit)
        let running = getRunningInstanceSummaries()
            .filter { ($0.activeWxid ?? "").isEmpty == false }

        guard !running.isEmpty else {
            return "尚未识别到账号，请先登录微信。"
        }

        let selected = Array(running.prefix(normalizedLimit))
        for item in selected {
            bindExpectedWxid(item.activeWxid, for: item.bundleIdentifier)
        }

        let names = selected.map(\.displayName).joined(separator: "、")
        return "已将 \(names) 设为常用。"
    }

    func clearLaunchLogs() {
        runOnMain { [weak self] in
            self?.launchLogs.removeAll()
        }
    }

    /// 导出前重置本机映射（仅清理本机配置，不动微信数据）
    func resetLocalMappingsForExport() -> String {
        let aliasesSnapshot = loadAliases()
        let expectedSnapshot = loadExpectedWxids()

        UserDefaults.standard.removeObject(forKey: aliasStoreKey)
        UserDefaults.standard.removeObject(forKey: expectedWxidStoreKey)
        ensureAliasDefaults()
        setUndoOperation(.restoreMappings(aliases: aliasesSnapshot, expectedWxids: expectedSnapshot))
        let message = "已清空备注和常用账号。"
        runOnMain { [weak self] in
            self?.lastOperationMessage = message
        }
        return message
    }

    func undoLastOperation() -> String {
        guard let operation = pendingUndoOperation else {
            return "暂无可撤销操作。"
        }

        switch operation {
        case let .restoreMappings(aliases, expectedWxids):
            saveAliases(aliases)
            saveExpectedWxids(expectedWxids)
            clearUndoOperation()
            let message = "已恢复备注和常用账号。"
            runOnMain { [weak self] in
                self?.lastOperationMessage = message
            }
            return message
        case let .restoreTrashedItems(items, ids, aliases, expected):
            guard ids.isDisjoint(with: getRunningMainWeChatBundleIds()),
                  !items.contains(where: { FileManager.default.fileExists(atPath: $0.originalPath) }) else {
                return "原位置已有新的微信或数据。已保留废纸篓中的文件，没有覆盖新数据。"
            }
            var pending: [TrashedItem] = []
            for item in items {
                if !restoreFromTrash(trashedPath: item.trashedPath, originalPath: item.originalPath) {
                    pending.append(item)
                }
            }
            if !pending.isEmpty {
                setUndoOperation(.restoreTrashedItems(items: pending, ids: ids, aliases: aliases, expected: expected))
                return "有 \(pending.count) 项未恢复，可再次点「撤销」。"
            }
            saveAliases(loadAliases().merging(aliases) { current, _ in current })
            saveExpectedWxids(loadExpectedWxids().merging(expected) { current, _ in current })
            clearUndoOperation()
            let message = "已恢复移除的微信和本机数据。"
            runOnMain { [weak self] in
                self?.lastOperationMessage = message
            }
            return message
        }
    }

    func copyDiagnosticsToPasteboard() -> String {
        let report = buildDiagnosticsReport()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        return "已复制诊断信息，分享前请检查备注和路径。"
    }

    func resolveFirstRunState() -> FirstRunState {
        let isFirstRun = !UserDefaults.standard.bool(forKey: firstRunDoneKey)
        let duplicatePaths = detectOtherRunningHelperPaths()
        if isFirstRun {
            UserDefaults.standard.set(true, forKey: firstRunDoneKey)
        }
        return FirstRunState(isFirstRun: isFirstRun, duplicateAppPaths: duplicatePaths)
    }

    private func listCloneAppPaths() -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: cloneRootDirectory) else {
            return []
        }
        return items
            .filter { $0.hasPrefix("WeChat") && $0.hasSuffix(".app") }
            .map { "\(cloneRootDirectory)/\($0)" }
    }

    private struct CloneAppInfo {
        let path: String
        let bundleId: String
    }

    private func listCloneApps() -> [CloneAppInfo] {
        listCloneAppPaths().compactMap { path in
            guard let bundleId = readBundleIdentifier(fromAppPath: path) else {
                return nil
            }
            return CloneAppInfo(
                path: path,
                bundleId: bundleId
            )
        }
    }

    private func readBundleIdentifier(fromAppPath appPath: String) -> String? {
        let plistPath = "\(appPath)/Contents/Info.plist"
        guard let data = FileManager.default.contents(atPath: plistPath),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = raw as? [String: Any] else {
            return nil
        }
        return plist["CFBundleIdentifier"] as? String
    }

    private func needsUpdate(clonePath: String, sourcePath: String) -> Bool {
        guard let source = readAppVersion(at: sourcePath),
              let clone = readAppVersion(at: clonePath) else {
            return false
        }
        let shortOrder = source.short.compare(clone.short, options: .numeric)
        if shortOrder != .orderedSame {
            return shortOrder == .orderedDescending
        }
        if let sourceBuild = source.build, let cloneBuild = clone.build {
            return sourceBuild.compare(cloneBuild, options: .numeric) == .orderedDescending
        }
        return false
    }

    private func readAppVersion(at appPath: String) -> (short: String, build: String?)? {
        let plistPath = "\(appPath)/Contents/Info.plist"
        guard let data = FileManager.default.contents(atPath: plistPath),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = raw as? [String: Any],
              let short = plist["CFBundleShortVersionString"] as? String else {
            return nil
        }
        return (short, plist["CFBundleVersion"] as? String)
    }

    private func modificationDate(ofPath path: String) -> Date {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let date = attributes[.modificationDate] as? Date else {
            return .distantPast
        }
        return date
    }

    private func listKnownBundleIdentifiers() -> [String] {
        var bundleIds: [String] = ["com.tencent.xinWeChat"]

        for clonePath in listCloneAppPaths() {
            // 只认身份正常的副本；改名失败的坏副本不作为窗口展示
            if let bundleId = readBundleIdentifier(fromAppPath: clonePath),
               bundleId == "com.tencent.xinWeChat" || cloneIndex(fromBundleId: bundleId) != nil {
                bundleIds.append(bundleId)
            }
        }

        for app in NSWorkspace.shared.runningApplications {
            // 只认主程序和副本；WeChatAppEx 等子进程的 id 也带同款前缀，混进来会多出假窗口
            if let bundleId = app.bundleIdentifier,
               bundleId == "com.tencent.xinWeChat" || cloneIndex(fromBundleId: bundleId) != nil {
                bundleIds.append(bundleId)
            }
        }

        return bundleIds
    }

    private func getInstanceDisplayName(for bundleId: String) -> String {
        let aliases = loadAliases()
        if let name = aliases[bundleId]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty { return name }
        let order = sortedBundleIds(Array(Set(listKnownBundleIdentifiers() + [bundleId])))
        return WeChatNames.make(orderedIDs: order, aliases: aliases)[bundleId] ?? "微信"
    }

    private func ensureAliasDefaults() {
        var aliases = loadAliases()
        if (aliases["com.tencent.xinWeChat"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            aliases["com.tencent.xinWeChat"] = "微信"
        }

        saveAliases(aliases)
    }

    private func loadAliases() -> [String: String] {
        guard let dict = UserDefaults.standard.dictionary(forKey: aliasStoreKey) as? [String: String] else {
            return [:]
        }
        return dict
    }

    private func saveAliases(_ aliases: [String: String]) {
        UserDefaults.standard.set(aliases, forKey: aliasStoreKey)
    }

    private func loadExpectedWxids() -> [String: String] {
        guard let dict = UserDefaults.standard.dictionary(forKey: expectedWxidStoreKey) as? [String: String] else {
            return [:]
        }
        return dict
    }

    private func saveExpectedWxids(_ values: [String: String]) {
        UserDefaults.standard.set(values, forKey: expectedWxidStoreKey)
    }

    private func setUndoOperation(_ operation: UndoOperation) {
        runOnMain { [weak self] in
            self?.pendingUndoOperation = operation
            self?.canUndoLastAction = true
        }
    }

    private func clearUndoOperation() {
        runOnMain { [weak self] in
            self?.pendingUndoOperation = nil
            self?.canUndoLastAction = false
        }
    }

    private func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func getExpectedWxid(for bundleId: String) -> String? {
        let store = loadExpectedWxids()
        let value = store[bundleId]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty {
            return value
        }
        return nil
    }

    private func launchInstance(for bundleId: String) -> Bool {
        if bundleId == "com.tencent.xinWeChat" {
            guard let sourceURL = findWeChatApp() else {
                appendLaunchLog(
                    bundleIdentifier: bundleId,
                    appPath: "/Applications/WeChat.app",
                    status: "失败",
                    detail: "未找到原版微信"
                )
                return false
            }
            return launchApp(at: sourceURL.path, bundleIdentifier: bundleId)
        }

        guard let cloneIndex = cloneIndex(fromBundleId: bundleId),
              let sourceURL = findWeChatApp(),
              let clonePath = ensureClonedWeChat(sourcePath: sourceURL.path, cloneIndex: cloneIndex) else {
            appendLaunchLog(
                bundleIdentifier: bundleId,
                appPath: "\(cloneRootDirectory)/unknown.app",
                status: "失败",
                detail: "无法准备克隆实例"
            )
            return false
        }
        return launchApp(at: clonePath, bundleIdentifier: bundleId)
    }

    private func computeBindingStatus(activeWxid: String?, expectedWxid: String?) -> String {
        if let expectedWxid, !expectedWxid.isEmpty {
            guard let activeWxid, !activeWxid.isEmpty else {
                return "未识别到当前账号（期望 \(expectedWxid)）"
            }
            if activeWxid == expectedWxid {
                return "账号和绑定一致"
            }
            return "账号和绑定不一致：当前 \(activeWxid) / 绑定 \(expectedWxid)"
        }
        if let activeWxid, !activeWxid.isEmpty {
            return "未绑定（当前账号 \(activeWxid)）"
        }
        return "未绑定且未识别账号"
    }

    private func sortedBundleIds(_ bundleIds: [String]) -> [String] {
        bundleIds.sorted { lhs, rhs in
            if lhs == "com.tencent.xinWeChat" { return true }
            if rhs == "com.tencent.xinWeChat" { return false }
            let lIndex = cloneIndex(fromBundleId: lhs) ?? Int.max
            let rIndex = cloneIndex(fromBundleId: rhs) ?? Int.max
            if lIndex == rIndex {
                return lhs < rhs
            }
            return lIndex < rIndex
        }
    }

    private func moveToTrash(path: String) -> TrashedItem? {
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        let sourceURL = URL(fileURLWithPath: path)
        var trashedURL: NSURL?
        do {
            try FileManager.default.trashItem(at: sourceURL, resultingItemURL: &trashedURL)
            if let trashed = trashedURL as URL? {
                return TrashedItem(originalPath: path, trashedPath: trashed.path)
            }
        } catch {
            print("移到废纸篓失败: \(path), error: \(error)")
        }
        return nil
    }

    private func restoreFromTrash(trashedPath: String, originalPath: String) -> Bool {
        guard FileManager.default.fileExists(atPath: trashedPath) else {
            return false
        }
        do {
            guard !FileManager.default.fileExists(atPath: originalPath) else { return false }
            try FileManager.default.moveItem(atPath: trashedPath, toPath: originalPath)
            return true
        } catch {
            print("从废纸篓恢复失败: \(trashedPath) -> \(originalPath), error: \(error)")
            return false
        }
    }

    private func detectOtherRunningHelperPaths() -> [String] {
        let currentExecutable = Bundle.main.executableURL?.path ?? ""
        return NSWorkspace.shared.runningApplications
            .filter { app in
                guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                    return false
                }
                guard let exec = app.executableURL?.path else {
                    return false
                }
                guard exec.hasSuffix("/WeClone") else {
                    return false
                }
                return exec != currentExecutable
            }
            .compactMap { $0.bundleURL?.path }
            .sorted()
    }

    private func redactDiagnostics(_ raw: String, wxids: [String] = []) -> String {
        var result = raw.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        for wxid in Set(wxids) where !wxid.isEmpty {
            result = result.replacingOccurrences(of: wxid, with: shortWxid(wxid))
        }
        return result
    }

    private func buildDiagnosticsReport() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let appPath = redactDiagnostics(Bundle.main.bundleURL.path)
        let count = getRunningWeChatCount()
        let summaries = getRunningInstanceSummaries()
        let paths = getInstanceStoragePaths()
        let allWxids = summaries.compactMap { $0.activeWxid } + summaries.compactMap { $0.expectedWxid }
            + paths.compactMap { $0.activeWxid } + paths.compactMap { $0.expectedWxid }
        let runningLine = summaries.map { summary in
            let maskedActive = summary.activeWxid.map { shortWxid($0) } ?? "-"
            let maskedStatus = redactDiagnostics(summary.bindingStatus, wxids: allWxids)
            return "\(summary.displayName):\(maskedActive)|\(maskedStatus)"
        }.joined(separator: " ; ")
        let pathsLine = paths.map { "\($0.appName):\(redactDiagnostics($0.wechatFilesPath))" }.joined(separator: " ; ")
        let lines: [String] = [
            "WeClone Diagnostics",
            "time=\(ISO8601DateFormatter().string(from: Date()))",
            "app=\(appPath)",
            "version=\(version) (\(build))",
            "running_count=\(count)",
            "running=\(runningLine)",
            "paths=\(pathsLine)",
            "last_operation=\(redactDiagnostics(lastOperationMessage, wxids: allWxids))"
        ]
        return lines.joined(separator: "\n")
    }

    private func detectWxidInfo(in wechatFilesPath: String) -> (activeWxid: String?, wxidCount: Int, unreadable: Bool) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            atPath: wechatFilesPath
        ) else {
            // 目录在但读不进去（别的应用的容器数据受系统保护），和「目录不存在」要区分开
            if FileManager.default.fileExists(atPath: wechatFilesPath) {
                return (nil, 0, true)
            }
            return (nil, 0, false)
        }

        let wxids = items.filter { $0.hasPrefix("wxid_") }
        guard !wxids.isEmpty else {
            return (nil, 0, false)
        }

        var latestWxid: String?
        var latestDate: Date = .distantPast
        for wxid in wxids {
            let date = accountActivityDate(at: "\(wechatFilesPath)/\(wxid)")
            if date > latestDate {
                latestDate = date
                latestWxid = wxid
            }
        }

        return (latestWxid, wxids.count, false)
    }

    /// 账号最近活跃时间。微信登录后的写入大多发生在 db_storage/config 深层文件，
    /// 账号目录自身的 mtime 基本不动，只看它会把活跃账号判旧；
    /// 对这两个轻量目录做有上限的抽样，取最新文件时间。
    private func accountActivityDate(at accountPath: String) -> Date {
        var latest = modificationDate(ofPath: accountPath)
        let fileManager = FileManager.default
        for section in ["db_storage", "config"] {
            let sectionPath = "\(accountPath)/\(section)"
            guard let entries = try? fileManager.contentsOfDirectory(atPath: sectionPath) else {
                continue
            }
            for entry in entries.prefix(40) {
                let entryPath = "\(sectionPath)/\(entry)"
                var isDir: ObjCBool = false
                fileManager.fileExists(atPath: entryPath, isDirectory: &isDir)
                if isDir.boolValue {
                    guard let files = try? fileManager.contentsOfDirectory(atPath: entryPath) else {
                        continue
                    }
                    for file in files.prefix(40) {
                        let date = modificationDate(ofPath: "\(entryPath)/\(file)")
                        if date > latest {
                            latest = date
                        }
                    }
                } else {
                    let date = modificationDate(ofPath: entryPath)
                    if date > latest {
                        latest = date
                    }
                }
            }
        }
        return latest
    }

    private func appendLaunchLog(
        bundleIdentifier: String,
        appPath: String,
        status: String,
        detail: String
    ) {
        let entry = LaunchLogEntry(
            timestamp: Date(),
            displayName: getInstanceDisplayName(for: bundleIdentifier),
            bundleIdentifier: bundleIdentifier,
            appPath: appPath,
            status: status,
            detail: detail
        )
        runOnMain { [weak self] in
            guard let self else { return }
            self.launchLogs.insert(entry, at: 0)
            if self.launchLogs.count > 60 {
                self.launchLogs = Array(self.launchLogs.prefix(60))
            }
            self.lastOperationMessage = "\(entry.displayName)：\(status)（\(detail)）"
        }
    }

    func getRunningMainWeChatBundleIds() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter(isMainWeChatApp)
            .compactMap { $0.bundleIdentifier }
    }

    private func cloneIndex(fromBundleId bundleId: String) -> Int? {
        let prefix = "com.tencent.xinWeChat.multi"
        guard bundleId.hasPrefix(prefix) else {
            return nil
        }
        return Int(bundleId.replacingOccurrences(of: prefix, with: ""))
    }

    /// 仅识别微信主进程，排除 WeChatAppEx/Helper 等子进程
    private func isMainWeChatApp(_ app: NSRunningApplication) -> Bool {
        guard let execName = app.executableURL?.lastPathComponent, execName == "WeChat" else {
            return false
        }
        guard let bundleId = app.bundleIdentifier, bundleId.hasPrefix("com.tencent.xinWeChat") else {
            return false
        }
        return true
    }

    /// 查找微信应用路径
    private func findWeChatApp() -> URL? {
        let paths = [
            "/Applications/WeChat.app",
            "/Applications/微信.app"
        ]

        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}
