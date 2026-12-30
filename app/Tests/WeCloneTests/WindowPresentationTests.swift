import XCTest
@testable import WeClone

final class WindowPresentationTests: XCTestCase {
    private func display(running: Bool, active: String? = nil, expected: String? = nil,
                         unreadable: Bool = false, needsSync: Bool = false) -> WindowPresentation {
        WindowPresentation(running: running, active: active, expected: expected,
                           unreadable: unreadable, needsSync: needsSync)
    }

    func testStoppedWindowCanBeRememberedWithoutLookingOnline() {
        for active in [nil, "same"] {
            let info = display(running: false, active: active, expected: "same", needsSync: true)
            XCTAssertEqual(info.state, .remembered)
            XCTAssertEqual(info.statusLabel, "未运行")
            XCTAssertEqual(info.actionLabel, "打开")
            XCTAssertFalse(info.canRemember)
            XCTAssertEqual(info.notice(on: .clones), "待更新")
            XCTAssertNil(info.notice(on: .windows))
        }
    }

    func testStoppedMismatchDescribesPreviousAccountOnly() {
        let info = display(running: false, active: "other", expected: "saved")
        XCTAssertEqual(info.notice(on: .windows), "上次账号不一致")
        XCTAssertFalse(info.canRemember)
    }

    func testRoutineAccountsHaveNoExtraTextOnAnyWindowPage() {
        for page in SettingsPage.allCases.filter(\.showsWindows) {
            for running in [false, true] {
                let remembered = display(running: running, active: "same", expected: "same")
                let unremembered = display(running: running, active: "same")
                XCTAssertNil(remembered.notice(on: page))
                XCTAssertNil(unremembered.notice(on: page))
            }
        }
    }

    func testAccountIssuesAreStillActionable() {
        let mismatch = display(running: true, active: "other", expected: "saved")
        XCTAssertEqual(mismatch.notice(on: .windows), "账号不一致")
        XCTAssertTrue(mismatch.canRemember)
        let unreadable = display(running: true, unreadable: true)
        XCTAssertEqual(unreadable.notice(on: .windows), "无法读取账号")
        XCTAssertNil(unreadable.notice(on: .clones))
        XCTAssertEqual(display(running: true).notice(on: .windows), "尚未识别账号")
    }

    func testRememberingNeedsReadableRunningWindowAndRecognizedAccount() {
        for running in [true, false] {
            for active in [nil, "", "recognized"] {
                for expected in [nil, "", "recognized", "other"] {
                    for unreadable in [true, false] {
                        let info = display(running: running, active: active, expected: expected, unreadable: unreadable)
                        XCTAssertEqual(info.canRemember, running && !unreadable && active == "recognized" && expected != active)
                        if unreadable { XCTAssertEqual(info.state, .unreadable) }
                        XCTAssertEqual(info.actionLabel, running ? "切换" : "打开")
                    }
                }
            }
        }
    }

    func testScanDoesNotMistakeMissingAccountForLogout() {
        XCTAssertEqual(display(running: true).state, .unidentified)
        XCTAssertEqual(display(running: true, expected: "saved").state, .remembered)
        XCTAssertEqual(display(running: true, active: "found").state, .unremembered)
        XCTAssertEqual(display(running: true, active: "other", expected: "saved").state, .mismatch)
    }

    func testMenuDistinguishesAdditionalWindowsFromTotal() {
        XCTAssertEqual(WindowTarget(running: 0, total: 2).menuTitle, "打开 2 个微信")
        XCTAssertEqual(WindowTarget(running: 2, total: 3).menuTitle, "再打开 1 个（共 3 个）")
        XCTAssertEqual(WindowTarget(running: 1, total: 3).additional, 2)
    }

    func testDisplayNumbersFollowVisibleOrderWithoutChangingInternalIDs() {
        let root = "com.tencent.xinWeChat"
        let second = root + ".multi3", added = root + ".multi6"
        let aliases = [root: "工作", second: "生活"]
        let names = WeChatNames.make(orderedIDs: [root, second, added], aliases: aliases)
        XCTAssertEqual(names, [root: "工作", second: "生活", added: "微信 3"])
        XCTAssertEqual(WeChatNames.make(orderedIDs: [root, added], aliases: aliases)[added], "微信 2")
        XCTAssertEqual(WeChatNames.make(orderedIDs: [root, second, added], aliases: [added: "自定义"])[added], "自定义")
    }

    func testAutomaticNumbersAvoidNameCollisions() {
        let root = "com.tencent.xinWeChat"
        let second = root + ".multi3", third = root + ".multi6"
        for name in ["微信3", "微信 3"] {
            let names = WeChatNames.make(orderedIDs: [root, second, third], aliases: [second: name])
            XCTAssertEqual(names[second], name)
            XCTAssertEqual(names[third], "微信 4")
        }
    }
}
