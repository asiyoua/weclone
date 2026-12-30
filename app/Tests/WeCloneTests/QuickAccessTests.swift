import AppKit
import XCTest
@testable import WeClone

final class QuickAccessTests: XCTestCase {
    private func row(_ id: String) -> WeChatManager.InstanceStoragePath {
        .init(appName: "同名", bundleIdentifier: id, containerPath: "", exists: true,
              wechatFilesPath: "", wechatFilesExists: true, activeWxid: "saved", wxidCount: 1,
              expectedWxid: "saved", bindingStatus: "", unreadable: false)
    }

    private func live(_ id: String, account: String? = "saved") -> WeChatManager.RunningInstanceSummary {
        .init(bundleIdentifier: id, displayName: "同名", activeWxid: account,
              expectedWxid: "saved", bindingStatus: "")
    }

    func testNamesAreNotUsedAsIdentifiers() {
        let snapshot = AccountSnapshot(rows: [row("one"), row("two")])
        let items = QuickAccount.entries(snapshot: snapshot, running: [live("two")], runningIDs: ["two"])
        XCTAssertEqual(items.map(\.id), ["one", "two"])
        XCTAssertEqual(items.map(\.status), ["未运行", "运行中"])
        XCTAssertEqual(items.map(\.info.actionLabel), ["打开", "切换"])
    }

    func testMenuUsesLiveProcessStateAndDoesNotRelaunchOnSwitch() {
        let snapshot = AccountSnapshot(rows: [row("one"), row("two")])
        let items = QuickAccount.entries(snapshot: snapshot, running: [live("one")], runningIDs: ["two"])
        XCTAssertEqual(items.map(\.info.running), [false, true])
        XCTAssertEqual(items[0].action(isRunningNow: false), .open)
        XCTAssertEqual(items[0].action(isRunningNow: true), .activate)
        XCTAssertEqual(items[1].action(isRunningNow: true), .activate)
        XCTAssertEqual(items[1].action(isRunningNow: false), .refresh)
    }

    func testSummaryCanArriveBeforeThumbnailAndNeverDuplicatesAnEntry() {
        let entries = QuickAccount.entries(snapshot: AccountSnapshot(), running: [live("new"), live("new")],
                                           runningIDs: ["new"])
        XCTAssertEqual(entries.map(\.id), ["new"])
        XCTAssertNil(entries.first?.avatar)
    }

    func testChangedAccountSuppressesCachedAvatar() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let snapshot = AccountSnapshot(rows: [row("one"), row("two")], avatars: ["one": image, "two": image])
        let entries = QuickAccount.entries(snapshot: snapshot, running: [live("one", account: "other"), live("two")],
                                           runningIDs: ["one", "two"])
        XCTAssertEqual(entries[0].status, "账号不一致")
        XCTAssertNil(entries[0].avatar)
        XCTAssertNotNil(entries[1].avatar)
    }

    func testAddingWeChatSkipsExistingAppsAndDataEvenWhenNothingRuns() {
        let original = "com.tencent.xinWeChat"
        XCTAssertEqual(NewWeChat.nextNumber(knownIDs: [original]) { _ in false }, 2)
        let saved: Set<String> = [original, original + ".multi3", original + ".multi5"]
        XCTAssertEqual(NewWeChat.nextNumber(knownIDs: saved) { _ in false }, 6)
        XCTAssertEqual(NewWeChat.nextNumber(knownIDs: saved) { [6, 7].contains($0) }, 8)
        XCTAssertNil(NewWeChat.nextNumber(knownIDs: [original + ".multi\(Int.max)"]) { _ in false })
    }

    func testMenuReusesIdleWeChatAndSkipsLaunchesStillInFlight() {
        let original = "com.tencent.xinWeChat"
        let installed = [7, 3]
        var requested = Set<String>()
        for expected in [original, original + ".multi3", original + ".multi7"] {
            XCTAssertEqual(NewWeChat.idleID(installedClones: installed, excluding: requested), expected)
            requested.insert(expected)
        }
        XCTAssertNil(NewWeChat.idleID(installedClones: installed, excluding: requested))
    }

    func testMenuNeverReusesOldDataOrAWeChatPendingUndo() {
        let active: Set<String> = ["com.tencent.xinWeChat", "com.tencent.xinWeChat.multi3"]
        let reserved = active.union(["com.tencent.xinWeChat.multi6"])
        XCTAssertNil(NewWeChat.idleID(installedClones: [3, 6], excluding: reserved))
        XCTAssertEqual(NewWeChat.nextNumber(knownIDs: active) { [4, 5].contains($0) }, 6)
        XCTAssertEqual(NewWeChat.nextNumber(knownIDs: reserved) { [4, 5].contains($0) }, 7)
    }

    func testShortPagesKeepNormalHeightWhileLoadingAndAfterSwitching() {
        let display = NSRect(x: 0, y: 24, width: 1440, height: 876)
        let initial = NSRect(x: 100, y: 190, width: 820, height: 680)
        XCTAssertEqual(DashboardSizing.defaultContentSize, NSSize(width: 820, height: 600))
        for content in [CGFloat(0), 170, 306, 551.5, 600] {
            let frame = DashboardSizing.fittedFrame(current: initial, visible: display, content: content, titleBar: 28)
            XCTAssertEqual(frame.height, 628)
            XCTAssertEqual(frame.maxY, initial.maxY)
        }
    }

    func testDefaultHeightFitsShortDisplay() {
        let display = NSRect(x: 0, y: 0, width: 1280, height: 590)
        let initial = NSRect(x: 100, y: 0, width: 820, height: 600)
        let result = DashboardSizing.fittedFrame(current: initial, visible: display, content: 300, titleBar: 28)
        XCTAssertEqual(result.height, 550)
        XCTAssertTrue(display.contains(result))
    }

    func testWindowFitsContentWithoutMovingTopOrChangingWidth() {
        let display = NSRect(x: 0, y: 24, width: 1440, height: 876)
        let initial = NSRect(x: 100, y: 450, width: 940, height: 390)
        let small = DashboardSizing.fittedFrame(current: initial, visible: display, content: 170, titleBar: 32)
        XCTAssertEqual(small.height, 632)
        let expanded = DashboardSizing.fittedFrame(current: small, visible: display, content: 651.5, titleBar: 32)
        XCTAssertEqual(expanded.height, 684)
        XCTAssertEqual(expanded.maxY, initial.maxY)
        XCTAssertEqual(expanded.width, initial.width)
        XCTAssertEqual(expanded.minX, initial.minX)
    }

    func testLargePageStaysOnSecondaryDisplay() {
        let display = NSRect(x: -1280, y: -320, width: 1280, height: 700)
        let initial = NSRect(x: -1100, y: -310, width: 900, height: 390)
        let expanded = DashboardSizing.fittedFrame(current: initial, visible: display, content: 1400, titleBar: 32)
        XCTAssertTrue(display.contains(expanded))
        XCTAssertEqual(expanded.height, 660)
    }
}
