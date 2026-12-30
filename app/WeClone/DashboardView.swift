import SwiftUI
import Cocoa
import Combine

struct DashboardView: View {
    @ObservedObject var weChatManager: WeChatManager
    @ObservedObject var autoUpdate: AutoUpdateController
    @ObservedObject var directory: AccountDirectory
    let onHeightChange: (CGFloat) -> Void
    private typealias WindowItem = WeChatManager.InstanceStoragePath

    @State private var selectedPage: SettingsPage = .windows
    @State private var forgetCandidate: WindowItem?
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var maintenance: WeChatMaintenance?
    @State private var feedbackMessage = ""
    @State private var conflictPaths: [String] = []
    private var accountRows: [WindowItem] { directory.snapshot.rows }
    private var rememberedNames: [String] { directory.snapshot.names }
    @State private var renameCandidate: WindowItem?
    @State private var newName = ""
    @State private var isBusy = false
    private var isLoadingAccounts: Bool { directory.isLoading }
    private var pendingSyncBundleIds: Set<String> { directory.snapshot.pendingSync }
    private var legacyRunningNames: [String] { directory.snapshot.legacyNames }
    @State private var forceNextScan = false
    @State private var quitCandidate: WindowItem?
    @State private var helpTopic: HelpTopic?
    @State private var storageSizes: [String: Int64] = [:]
    @State private var sizeScansInProgress: Set<String> = []
    @State private var sizeScanTimestamps: [String: Date] = [:]
    private let sizeScanCooldown: TimeInterval = 300
    @State private var showResetConfirmation = false
    @State private var showCloseConfirmation = false
    @State private var showBindConfirmation = false
    @AppStorage("weclone.onboarding_dismissed") private var onboardingDismissed = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var runningCount: Int { weChatManager.runningSummaries.count }
    private var extras: [WindowItem] {
        accountRows.filter { WeChatMaintenance.cloneNumber($0.bundleIdentifier) != nil }
    }
    private var runningIDs: Set<String> { Set(weChatManager.runningSummaries.map(\.bundleIdentifier)) }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $selectedPage, version: version)
            contentArea
        }
        .frame(minWidth: DashboardSizing.minimum.width, idealWidth: DashboardSizing.defaultContentSize.width,
               minHeight: DashboardSizing.minimum.height)
        .onPreferenceChange(DashboardHeight.self, perform: onHeightChange)
        .onAppear {
            let state = weChatManager.resolveFirstRunState()
            if state.isFirstRun || !onboardingDismissed {
                selectedPage = .help
                onboardingDismissed = true
            }
            conflictPaths = state.duplicateAppPaths
            DispatchQueue.global(qos: .utility).async {
                weChatManager.hardenExistingClonesOnLaunch()
            }
            refreshAccountRows()
        }
        .onChange(of: selectedPage) { page in
            feedbackMessage = ""
            selecting = false
            selectedIDs.removeAll()
            if page != .help { helpTopic = nil }
            if page.showsWindows { refreshAccountRows() }
        }
        .onReceive(directory.$snapshot.dropFirst()) { updateRows($0.rows) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if selectedPage.showsWindows { refreshAccountRows() }
        }
        .alert("修改备注", isPresented: isPresenting($renameCandidate), presenting: renameCandidate) { item in
            TextField("留空恢复默认名称", text: $newName)
                .accessibilityLabel("备注")
            Button("取消", role: .cancel) {}
            Button("保存") {
                weChatManager.setInstanceDisplayName(newName, for: item.bundleIdentifier)
                weChatManager.refreshSummariesNow()
                refreshAccountRows()
            }
        }
        .confirmationDialog("将「\(forgetCandidate?.appName ?? "")」移出常用账号？",
            isPresented: isPresenting($forgetCandidate), titleVisibility: .visible, presenting: forgetCandidate
        ) { item in
            Button("移出常用") {
                weChatManager.bindExpectedWxid(nil, for: item.bundleIdentifier)
                feedbackMessage = "「\(item.appName)」已移出常用账号。"
                weChatManager.refreshSummariesNow()
                refreshAccountRows()
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("下次一起打开时会跳过它。微信不会退出，聊天记录会保留。")
        }
        .confirmationDialog("退出「\(quitCandidate?.appName ?? "")」？",
            isPresented: isPresenting($quitCandidate), titleVisibility: .visible, presenting: quitCandidate
        ) { item in
            Button("退出微信") { closeWindow(item) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            if selectedPage == .clones { Text("退出后可以修复这个微信。") }
        }
        .confirmationDialog(maintenance?.title ?? "", isPresented: isPresenting($maintenance),
                            titleVisibility: .visible, presenting: maintenance) { request in
            if request.action == .repair {
                Button("修复") { perform(request) }
            } else {
                Button(request.removalButton, role: .destructive) { perform(request) }
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
        .confirmationDialog("清空全部备注和常用账号？", isPresented: $showResetConfirmation,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                feedbackMessage = weChatManager.resetLocalMappingsForExport()
                weChatManager.refreshSummariesNow()
                refreshAccountRows()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空 WeClone 里的设置。不会退出微信或删除聊天记录。")
        }
    }

    private func isPresenting<Value>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    // MARK: - Navigation

    private var contentArea: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if selectedPage == .clones {
                    Button { selectedPage = .windows } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("返回微信多开")
                    .help("返回微信多开")
                }
                Text(selectedPage == .windows && selecting ? "选择要打开的微信" : selectedPage.rawValue)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if selectedPage == .clones {
                    Button { showHelp(.clones) } label: {
                        Image(systemName: "questionmark.circle").frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                        .buttonStyle(.borderless).help("修复和移除有什么区别？")
                        .accessibilityLabel("修复和移除有什么区别？")
                }
                if selectedPage.showsWindows {
                    Button {
                        weChatManager.refreshSummariesNow()
                        refreshAccountRows(forceSizes: selectedPage == .windows)
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("刷新")
                    .help("刷新")
                    .disabled(isLoadingAccounts || isBusy)
                }
                if weChatManager.canUndoLastAction && (selectedPage == .general || selectedPage == .clones ||
                    (selectedPage == .windows && !selecting && !weChatManager.restorableIDs.isEmpty)) {
                    Button(selectedPage == .windows ? "撤销删除" : "撤销上次操作") {
                        feedbackMessage = weChatManager.undoLastOperation()
                        weChatManager.refreshSummariesNow()
                        refreshAccountRows()
                    }
                    .disabled(isBusy)
                }
                if selectedPage == .windows { launchControl }
                if selectedPage == .clones && extras.count > 1 {
                    Button(selecting ? "取消多选" : "多选") {
                        selectedIDs.removeAll()
                        selecting.toggle()
                    }
                    .disabled(isBusy)
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 28)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .includeInDashboardHeight()
            ScrollViewReader { proxy in
                ScrollView {
                    pageContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                        .includeInDashboardHeight()
                }
                .id(selectedPage)
                .onChange(of: helpTopic) { topic in
                    guard let topic else { return }
                    DispatchQueue.main.async { proxy.scrollTo(topic.rawValue, anchor: .bottom) }
                }
            }
            if isBusy || !feedbackMessage.isEmpty {
                Divider()
                feedbackBar.includeInDashboardHeight()
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
    }

    @ViewBuilder
    private var pageContent: some View {
        switch selectedPage {
        case .windows: windowsPage
        case .general: generalPage
        case .clones: clonesPage
        case .help: SettingsHelp(selection: $selectedPage, topic: $helpTopic)
        case .about:
            AboutView(updater: autoUpdate, version: version, isBusy: isBusy) {
                runBusy { weChatManager.copyDiagnosticsToPasteboard() }
            }
        }
    }

    // MARK: - 微信多开

    private var windowsPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !conflictPaths.isEmpty { conflictWarning }
            if !legacyRunningNames.isEmpty { legacyCloneWarning }
            accountOverview
            if !selecting && (!extras.isEmpty || runningCount > 1) {
                HStack(spacing: 14) {
                    if unopenedIDs.count > 1 {
                        Button {
                            selectedIDs.removeAll()
                            selecting = true
                        } label: {
                            Label("批量打开", systemImage: "checklist")
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                    if !extras.isEmpty {
                        Button {
                            selectedPage = .clones
                        } label: {
                            Label("修复与删除", systemImage: "wrench.and.screwdriver")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    if runningCount > 1 {
                        if accountRows.contains(where: { presentation($0).canRemember }) {
                            rememberButton
                        }
                        closeAllButton
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var unopenedIDs: Set<String> {
        Set(accountRows.map(\.bundleIdentifier)).subtracting(runningIDs)
    }

    @ViewBuilder
    private var launchControl: some View {
        if selecting {
            let chosen = selectedIDs.intersection(unopenedIDs)
            Button(chosen == unopenedIDs ? "取消全选" : "全选") {
                selectedIDs = chosen == unopenedIDs ? [] : unopenedIDs
            }
            Button("取消") {
                selecting = false
                selectedIDs.removeAll()
            }
            Button(chosen.isEmpty ? "打开所选" : "打开所选（\(chosen.count)）") {
                let ids = accountRows.map(\.bundleIdentifier).filter(chosen.contains)
                selecting = false
                selectedIDs.removeAll()
                runBusy { weChatManager.openSelected(ids) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(chosen.isEmpty || isBusy)
        } else {
            if !rememberedNames.isEmpty && !allFavoritesRunning {
                Button("打开常用账号", action: openFavorites)
                    .disabled(isBusy)
            }
            Button {
                let reserved = weChatManager.restorableIDs
                runBusy { weChatManager.addWeChat(reserving: reserved) }
            } label: {
                Label("添加微信", systemImage: "plus")
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 3)
                    .frame(height: 21)
            }
            .buttonStyle(.borderedProminent)
            .help("新建一个微信窗口，登录其他账号")
            .disabled(isBusy)
        }
    }

    private func selectionToggle(_ item: WindowItem) -> Binding<Bool> {
        Binding(
            get: { selectedIDs.contains(item.bundleIdentifier) },
            set: { chosen in
                if chosen { selectedIDs.insert(item.bundleIdentifier) }
                else { selectedIDs.remove(item.bundleIdentifier) }
            }
        )
    }

    private func launchSelectionRow(_ item: WindowItem) -> some View {
        let running = isInstanceRunning(item.bundleIdentifier)
        return Toggle(isOn: selectionToggle(item)) {
            HStack(spacing: 12) {
                accountIcon(item)
                accountName(item)
                Spacer()
                if running {
                    Text("已打开").foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .disabled(running || isBusy)
    }

    private func openFavorites() {
        runBusy { weChatManager.openFavorites() }
    }

    private var allFavoritesRunning: Bool {
        let favorites = accountRows.filter { $0.expectedWxid != nil }
        return favorites.count == rememberedNames.count && favorites.allSatisfy { runningIDs.contains($0.bundleIdentifier) }
    }

    private var rememberButton: some View {
        Button("批量设为常用…") { showBindConfirmation = true }
            .disabled(isBusy)
            .confirmationDialog("将已登录的账号设为常用？", isPresented: $showBindConfirmation,
                                titleVisibility: .visible) {
                Button("设为常用") { runBusy { weChatManager.autoBindRunningInstances(limit: 4) } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("最多添加前 4 个识别到的账号。换过账号的微信会改用当前账号。")
            }
    }

    private var closeAllButton: some View {
        Button("退出所有微信…") { showCloseConfirmation = true }
            .disabled(isBusy)
            .confirmationDialog("退出所有正在运行的微信？", isPresented: $showCloseConfirmation,
                                titleVisibility: .visible) {
                Button("全部退出", role: .destructive) {
                    runBusy { weChatManager.closeAllWeChat(); return "已请求退出所有微信。" }
                }
                Button("取消", role: .cancel) {}
            }
    }

    private func presentation(_ item: WindowItem) -> WindowPresentation {
        WindowPresentation(
            running: isInstanceRunning(item.bundleIdentifier),
            active: item.activeWxid, expected: item.expectedWxid, unreadable: item.unreadable,
            needsSync: pendingSyncBundleIds.contains(item.bundleIdentifier)
        )
    }

    private func accountIcon(_ item: WindowItem, size: CGFloat = 36) -> some View {
        WindowIcon(name: item.appName, isOriginal: isOriginal(item),
                   avatar: directory.snapshot.avatars[item.bundleIdentifier], size: size)
    }

    private func accountName(_ item: WindowItem) -> some View {
        Text(item.appName)
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .help(item.appName)
    }

    private func repairRow(_ item: WindowItem) -> some View {
        let info = presentation(item)
        return HStack(spacing: 12) {
            if selecting {
                Toggle("选择\(item.appName)", isOn: selectionToggle(item))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(info.running || isBusy)
            }
            accountIcon(item)
            accountName(item)
            Spacer(minLength: 0)
            accountNotice(item, info: info)
            if info.running {
                runningStatus(info)
                Button("退出微信…") { quitCandidate = item }.disabled(isBusy)
                if !selecting { deleteButton(item) }
            } else if !selecting {
                maintenanceButtons(ids: [item.bundleIdentifier])
            }
            if !selecting { accountMenu(item) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func accountNotice(_ item: WindowItem, info: WindowPresentation) -> some View {
        if let notice = info.notice(on: selectedPage) {
            if info.state == .mismatch {
                let when = info.running ? "当前" : "上次"
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize()
                    .help("常用 \(weChatManager.shortWxid(item.expectedWxid)) · \(when) \(weChatManager.shortWxid(item.activeWxid))")
            } else {
                Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    private func favoriteButton(_ item: WindowItem) -> some View {
        Button { forgetCandidate = item } label: {
            Image(systemName: "star.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .frame(width: 17, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("常用账号，点此移出常用")
        .accessibilityLabel("\(item.appName)是常用账号，点此移出常用")
        .disabled(isBusy)
    }

    private func showHelp(_ topic: HelpTopic) {
        helpTopic = topic
        selectedPage = .help
    }

    private var authorizationButton: some View {
        Button("查看授权步骤") { showHelp(.permissions) }
    }

    @ViewBuilder
    private func windowActions(_ item: WindowItem, info: WindowPresentation) -> some View {
        Button(info.actionLabel) { openOrSwitch(item, running: info.running) }
            .fixedSize()
            .accessibilityLabel("\(info.actionLabel)\(item.appName)")
            .disabled(isBusy)
        HStack(spacing: 7) {
            accountMenu(item)
            if WeChatMaintenance.cloneNumber(item.bundleIdentifier) != nil {
                deleteButton(item)
            } else if !extras.isEmpty {
                Color.clear.frame(width: 24, height: 24)
            }
        }
    }

    private func deleteButton(_ item: WindowItem) -> some View {
        Button { prepareRemoval(item) } label: {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("删除「\(item.appName)」和本机聊天数据…")
        .accessibilityLabel("删除\(item.appName)")
        .disabled(isBusy)
    }

    private func prepareRemoval(_ item: WindowItem) {
        prepare(.remove, ids: [item.bundleIdentifier], allowSingleQuit: true)
    }

    private func runningStatus(_ info: WindowPresentation) -> some View {
        HStack(spacing: 6) {
            Circle().fill(info.running ? Color.green : Color.secondary.opacity(0.55))
                .frame(width: 7, height: 7)
            Text(info.statusLabel).font(.callout)
                .foregroundStyle(info.running ? .primary : .secondary)
        }
    }

    private func closeWindow(_ item: WindowItem) {
        weChatManager.closeWeChatInstance(bundleId: item.bundleIdentifier)
        feedbackMessage = "已请求退出「\(item.appName)」。"
        weChatManager.refreshSummariesNow()
    }

    private func openOrSwitch(_ item: WindowItem, running: Bool) {
        guard running else {
            runBusy { weChatManager.openInstance(bundleId: item.bundleIdentifier) }
            return
        }
        if weChatManager.activateInstance(bundleId: item.bundleIdentifier) { return }
        feedbackMessage = "无法切换到「\(item.appName)」，请重试。"
        weChatManager.refreshSummariesNow()
    }

    @ViewBuilder
    private func bindButton(_ item: WindowItem, info: WindowPresentation) -> some View {
        if info.canRemember, let active = item.activeWxid {
            Button(info.state == .mismatch ? "改用当前账号" : "设为常用") {
                weChatManager.bindExpectedWxid(active, for: item.bundleIdentifier)
                feedbackMessage = "已将「\(item.appName)」设为常用。"
                weChatManager.refreshSummariesNow()
                refreshAccountRows()
            }
            .fixedSize()
            .disabled(isBusy)
        }
    }

    private func accountMenu(_ item: WindowItem) -> some View {
        let running = isInstanceRunning(item.bundleIdentifier)
        return Menu {
            Button("修改备注…") { rename(item) }
            if item.wechatFilesExists && !item.unreadable {
                if selectedPage == .clones {
                    Button("打开数据文件夹") { openFolder(item) }
                }
                copyPathButton(item)
            }
            if selectedPage == .windows {
                if item.expectedWxid != nil {
                    Button("移出常用账号…") { forgetCandidate = item }
                }
                if running {
                    Divider()
                    Button("重启此微信") {
                        runBusy { weChatManager.relaunchInstance(bundleId: item.bundleIdentifier) }
                    }
                    Button("退出此微信…") { quitCandidate = item }
                }
                if WeChatMaintenance.cloneNumber(item.bundleIdentifier) != nil {
                    Divider()
                    Button("删除此微信…", role: .destructive) { prepareRemoval(item) }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
        .accessibilityLabel("\(item.appName)的更多操作")
        .disabled(isBusy)
    }

    private func openFolder(_ item: WindowItem) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.wechatFilesPath, isDirectory: &isDirectory),
              isDirectory.boolValue,
              NSWorkspace.shared.open(URL(fileURLWithPath: item.wechatFilesPath, isDirectory: true)) else {
            feedbackMessage = "无法打开「\(item.appName)」的数据文件夹。"
            return
        }
    }

    private func copyPathButton(_ item: WindowItem) -> some View {
        Button("复制文件夹路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.wechatFilesPath, forType: .string)
            feedbackMessage = "已复制「\(item.appName)」的文件夹路径。"
        }
        .disabled(!item.wechatFilesExists || item.unreadable)
    }

    private func rename(_ item: WindowItem) {
        newName = item.appName
        renameCandidate = item
    }

    private func isInstanceRunning(_ bundleId: String) -> Bool {
        weChatManager.runningSummaries.contains { $0.bundleIdentifier == bundleId }
    }

    private func isOriginal(_ item: WindowItem) -> Bool {
        item.bundleIdentifier == "com.tencent.xinWeChat"
    }

    @ViewBuilder
    private var conflictWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("另一个 WeClone 正在运行，请只保留一个。", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.orange)
            ForEach(conflictPaths, id: \.self) { path in
                Text(path)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var legacyCloneWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "以下微信需要重新打开：\(legacyRunningNames.joined(separator: "、"))",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.orange)
            Text("请退出这些微信，再从这里打开。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 通用设置

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(title: "微信账号") {
                SettingsRow(label: "登录其他账号时提醒我") {
                    Toggle("登录其他账号时提醒我", isOn: $weChatManager.mismatchAlertEnabled)
                        .labelsHidden().controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(label: "账号识别权限") {
                    authorizationButton
                }
            }
            SettingsGroup(title: "软件更新") {
                SettingsRow(label: "自动检查更新") {
                    Toggle("自动检查更新", isOn: $autoUpdate.autoUpdateEnabled)
                        .labelsHidden().controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(label: "自动下载并安装") {
                    Toggle("自动下载并安装", isOn: $autoUpdate.autoInstallUpdates)
                        .labelsHidden().controlSize(.small)
                }
            }
            .disabled(autoUpdate.isBusy)
            SettingsGroup {
                SettingsRow(label: "清空备注和常用账号") {
                    Button("清空…", role: .destructive) { showResetConfirmation = true }
                        .disabled(isBusy)
                }
            }
        }
        .toggleStyle(.switch)
    }

    // MARK: - 账号与存储用量

    private var accountOverview: some View {
        let rows = accountRows
        let summary = StorageSummary(sizes: rows.map { item in
            if item.unreadable { return nil }
            return item.wechatFilesExists ? storageSizes[item.bundleIdentifier] : 0
        }, scanning: rows.contains { sizeScansInProgress.contains($0.bundleIdentifier) })

        return VStack(spacing: 16) {
            SettingsGroup {
                if rows.isEmpty {
                    HStack {
                        if isLoadingAccounts { ProgressView().controlSize(.small) }
                        Text(isLoadingAccounts ? "正在读取微信…" : "暂无微信")
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.bundleIdentifier) { index, item in
                        if index > 0 { SettingsDivider() }
                        if selecting {
                            launchSelectionRow(item)
                        } else {
                            accountRow(item, index: index, summary: summary)
                        }
                    }
                }
            }
            if rows.count > 1 && !selecting {
                SettingsGroup {
                    StorageOverview(summary: summary, rows: rows) { showHelp(.storage) }
                }
            }
        }
    }

    private func accountRow(_ item: WindowItem, index: Int, summary: StorageSummary) -> some View {
        let info = presentation(item)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                accountIcon(item, size: 42)
                    .overlay(alignment: .bottomTrailing) {
                        if info.running {
                            Circle().fill(.green)
                                .frame(width: 10, height: 10)
                                .overlay(Circle().stroke(Color(nsColor: .controlBackgroundColor), lineWidth: 2))
                                .help(info.statusLabel)
                                .accessibilityLabel(info.statusLabel)
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        accountName(item)
                        if info.state == .remembered { favoriteButton(item) }
                    }
                    if item.wechatFilesExists && !item.unreadable { dataLocation(item) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !item.unreadable {
                    storageAmount(item, index: index, summary: summary)
                        .fixedSize()
                        .padding(.trailing, 5)
                }
                windowActions(item, info: info)
            }
            accountOptions(item, info: info)
                .padding(.leading, 54)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
    }

    private func dataLocation(_ item: WindowItem) -> some View {
        let folder = URL(fileURLWithPath: item.wechatFilesPath)
        let parent = folder.deletingLastPathComponent().lastPathComponent
        return Button { openFolder(item) } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor.opacity(0.8))
                Text("…/\(parent)/\(folder.lastPathComponent)").truncationMode(.middle)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开\(item.appName)的数据文件夹")
        .accessibilityValue(item.wechatFilesPath)
        .help("在访达中打开\n\(item.wechatFilesPath)")
    }

    @ViewBuilder
    private func accountOptions(_ item: WindowItem, info: WindowPresentation) -> some View {
        if info.canRemember || info.notice(on: .windows) != nil {
            HStack(spacing: 10) {
                accountNotice(item, info: info)
                if item.unreadable { authorizationButton }
                else { bindButton(item, info: info) }
            }
        }
    }

    @ViewBuilder
    private func storageAmount(_ item: WindowItem, index: Int, summary: StorageSummary) -> some View {
        if !item.wechatFilesExists {
            Text("暂无数据").foregroundStyle(.secondary)
        } else if let size = summary.sizes[index] {
            HStack(spacing: 8) {
                Circle()
                    .fill(StorageOverview.color(for: item.bundleIdentifier))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(StorageSummary.formattedSize(size))
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 69, alignment: .trailing)
            }
        } else {
            Text(sizeScansInProgress.contains(item.bundleIdentifier) ? "统计中…" : "无法统计")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 修复与移除

    private var clonesPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            if extras.isEmpty {
                SettingsGroup {
                    SettingsRow(label: isLoadingAccounts ? "正在读取微信…" : "没有可修复或删除的微信") {
                        Button("返回微信多开") { selectedPage = .windows }
                    }
                }
            } else {
                SettingsGroup {
                    ForEach(extras, id: \.bundleIdentifier) { item in
                        if item.bundleIdentifier != extras.first?.bundleIdentifier { SettingsDivider() }
                        repairRow(item)
                    }
                }
                if selecting {
                    HStack {
                        Text("已选 \(selectedIDs.count) 个").foregroundStyle(.secondary)
                        Spacer()
                        maintenanceButtons(ids: selectedIDs)
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
    }

    private func maintenanceButtons(ids: Set<String>) -> some View {
        HStack(spacing: 10) {
            Button("修复…") { prepare(.repair, ids: ids) }
                .help("重新创建微信程序，保留聊天记录")
            Button("删除微信和数据…", role: .destructive) { prepare(.remove, ids: ids) }
        }
        .disabled(isBusy || ids.isEmpty || !runningIDs.isDisjoint(with: ids))
    }

    private func prepare(_ action: WeChatMaintenance.Action, ids: Set<String>, allowSingleQuit: Bool = false) {
        maintenance = WeChatMaintenance(action: action, rows: extras, selection: ids,
                                       running: Set(weChatManager.getRunningMainWeChatBundleIds()),
                                       allowSingleQuit: allowSingleQuit)
        if maintenance == nil {
            feedbackMessage = "微信状态有变化，请重新选择。"
            refreshAccountRows()
        }
    }

    private func perform(_ request: WeChatMaintenance) {
        selecting = false
        selectedIDs.removeAll()
        runBusy { weChatManager.performMaintenance(request) }
    }

    // MARK: - 操作反馈

    private var feedbackBar: some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
                Text("正在处理…")
            } else {
                Image(systemName: feedbackMessage.contains("失败") ? "exclamationmark.circle" : "info.circle")
                Text(feedbackMessage)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .help(feedbackMessage)
                Spacer(minLength: 0)
                Button { feedbackMessage = "" } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    /// 耗时操作放后台线程执行，避免首次克隆微信副本时界面卡死，界面在主线程刷新
    private func runBusy(_ work: @escaping () -> String) {
        guard !isBusy else { return }
        isBusy = true
        feedbackMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work()
            DispatchQueue.main.async {
                feedbackMessage = result
                isBusy = false
                weChatManager.refreshSummariesNow()
                refreshAccountRows()
            }
        }
    }

    private func refreshAccountRows(forceSizes: Bool = false) {
        if forceSizes { forceNextScan = true }
        directory.refresh(weChatManager)
    }

    private func updateRows(_ rows: [WindowItem]) {
        let available = Set(rows.map(\.bundleIdentifier))
        selectedIDs.formIntersection(available.subtracting(runningIDs))
        if (selectedPage == .clones && rows.filter({ !isOriginal($0) }).count < 2) ||
            (selectedPage == .windows && available.subtracting(runningIDs).isEmpty) {
            selecting = false
            selectedIDs.removeAll()
        }
        let valid = Set(rows.filter { $0.wechatFilesExists && !$0.unreadable }.map(\.bundleIdentifier))
        storageSizes = storageSizes.filter { valid.contains($0.key) }
        sizeScanTimestamps = sizeScanTimestamps.filter { valid.contains($0.key) }
        if selectedPage == .windows {
            scanStorageSizes(for: rows, force: forceNextScan)
            forceNextScan = false
        }
    }

    /// 逐个实例后台统计数据目录体积；进行中的实例不重复扫，5 分钟冷却期内沿用缓存值
    private func scanStorageSizes(for rows: [WeChatManager.InstanceStoragePath], force: Bool = false) {
        let now = Date()
        for row in rows where row.wechatFilesExists && !row.unreadable {
            let bundleId = row.bundleIdentifier
            guard !sizeScansInProgress.contains(bundleId) else { continue }
            if !force, let last = sizeScanTimestamps[bundleId], now.timeIntervalSince(last) < sizeScanCooldown {
                continue
            }
            sizeScanTimestamps[bundleId] = nil
            storageSizes[bundleId] = nil
            sizeScansInProgress.insert(bundleId)
            let target = row.wechatFilesPath
            DispatchQueue.global(qos: .utility).async {
                let size = WeChatManager.directorySize(target)
                DispatchQueue.main.async {
                    sizeScansInProgress.remove(bundleId)
                    guard accountRows.contains(where: {
                        $0.bundleIdentifier == bundleId && $0.wechatFilesPath == target &&
                            $0.wechatFilesExists && !$0.unreadable
                    }) else { return }
                    storageSizes[bundleId] = size
                    if size != nil { sizeScanTimestamps[bundleId] = Date() }
                }
            }
        }
    }
}
