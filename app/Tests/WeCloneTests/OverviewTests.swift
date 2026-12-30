import XCTest
@testable import WeClone

final class OverviewTests: XCTestCase {
    func testStorageCountsHardLinksOnceAndSkipsSymbolicLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let chat = root.appendingPathComponent("chat", isDirectory: true)
        try fm.createDirectory(at: chat, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        XCTAssertEqual(WeChatManager.directorySize(chat.path), 0)
        let first = chat.appendingPathComponent("附件")
        let data = Data(repeating: 0x41, count: 16384)
        try data.write(to: first)
        let single = try XCTUnwrap(WeChatManager.directorySize(chat.path))
        XCTAssertGreaterThan(single, 0)
        let nested = chat.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        try fm.linkItem(at: first, to: nested.appendingPathComponent("link"))
        let outside = root.appendingPathComponent("outside")
        try data.write(to: outside)
        try fm.createSymbolicLink(at: nested.appendingPathComponent("external"), withDestinationURL: outside)
        XCTAssertEqual(WeChatManager.directorySize(chat.path), single)
        try data.write(to: nested.appendingPathComponent("independent"))
        XCTAssertEqual(WeChatManager.directorySize(chat.path), single * 2)
    }

    func testStorageDoesNotReportMissingOrRedirectedFolderAsEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        XCTAssertNil(WeChatManager.directorySize(root.path))
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let redirect = root.appendingPathComponent("redirect")
        try fm.createSymbolicLink(at: redirect, withDestinationURL: root)
        XCTAssertNil(WeChatManager.directorySize(redirect.path))
    }

    func testColorsFollowAccountsAcrossRemovalsAndLongLists() {
        let ids = ["com.tencent.xinWeChat"] + (2...15).map { "com.tencent.xinWeChat.multi\($0)" }
        let all = ids.map { StorageOverview.color(for: $0) }
        XCTAssertEqual(Set(all).count, ids.count)
        let kept = ids.enumerated().filter { $0.offset % 2 == 0 }
        XCTAssertEqual(kept.map { StorageOverview.color(for: $0.element) }, kept.map { all[$0.offset] })
    }

    func testSmallAccountKeepsItsActualSizeAndProportionalSegment() throws {
        let stats = StorageSummary(sizes: [21_840_000_000, 98_000], scanning: false)
        let segment = try XCTUnwrap(stats.segments.last)
        XCTAssertEqual(segment.index, 1)
        XCTAssertEqual(segment.bytes, 98_000)
        XCTAssertEqual(segment.fraction, 98_000 / 21_840_098_000.0, accuracy: 1e-12)
    }

    func testTotalsRequireCompleteData() {
        let stats = StorageSummary(sizes: [300, 100], scanning: false)
        XCTAssertEqual(stats.total, 400)
        XCTAssertEqual(stats.fraction(at: 0), 0.75)
        XCTAssertEqual(stats.fraction(at: 1), 0.25)
        XCTAssertNil(stats.fraction(at: 2))
        XCTAssertNil(StorageSummary(sizes: [0], scanning: false).fraction(at: 0))
        XCTAssertNil(StorageSummary(sizes: [100, nil], scanning: false).total)
        XCTAssertNil(StorageSummary(sizes: [100, 200], scanning: true).total)
        XCTAssertNil(StorageSummary(sizes: [], scanning: false).total)
    }

    func testBarSegmentsUseTheSameTotalInAccountOrder() throws {
        let stats = StorageSummary(sizes: [17_110_000_000, 4_730_000_000], scanning: false)
        XCTAssertEqual(stats.total, 21_840_000_000)
        let first = try XCTUnwrap(stats.fraction(at: 0))
        let second = try XCTUnwrap(stats.fraction(at: 1))
        XCTAssertEqual(first, 17.11 / 21.84, accuracy: 0.000001)
        XCTAssertEqual(second, 4.73 / 21.84, accuracy: 0.000001)
        XCTAssertEqual(first + second, 1, accuracy: 0.000001)
    }

    func testBarSegmentsWaitForEveryAccount() {
        XCTAssertNil(StorageSummary(sizes: [25, nil], scanning: false).fraction(at: 0))
        XCTAssertNil(StorageSummary(sizes: [25, 30], scanning: true).fraction(at: 1))
        XCTAssertEqual(StorageSummary(sizes: [0, 12], scanning: false).fraction(at: 0), 0)
        XCTAssertEqual(StorageSummary(sizes: [12], scanning: false).fraction(at: 0), 1)
        XCTAssertEqual(StorageSummary(sizes: [0, 0], scanning: false).title, "0 KB")
    }

    func testNoColoredSegmentsForIncompleteOrEmptyStorage() {
        for values: [Int64?] in [[], [0, 0], [nil, 200]] {
            XCTAssertTrue(StorageSummary(sizes: values, scanning: false).segments.isEmpty)
        }
        XCTAssertTrue(StorageSummary(sizes: [25, 30], scanning: true).segments.isEmpty)
    }

    func testEmptyAccountDoesNotShiftLaterSegments() {
        let stats = StorageSummary(sizes: [80, 0, 20], scanning: false)
        XCTAssertEqual(stats.total, 100)
        XCTAssertEqual(stats.segments.map(\.index), [0, 2])
        XCTAssertEqual(stats.segments.map(\.fraction), [0.8, 0.2])
        XCTAssertEqual(stats.fraction(at: 0), 0.8)
        XCTAssertEqual(stats.fraction(at: 1), 0)
        XCTAssertEqual(stats.fraction(at: 2), 0.2)
        XCTAssertNil(stats.fraction(at: -1))
    }

    private func row(_ suffix: String, _ name: String) -> WeChatManager.InstanceStoragePath {
        .init(appName: name, bundleIdentifier: "com.tencent.xinWeChat" + suffix,
              containerPath: "", exists: true, wechatFilesPath: "", wechatFilesExists: true,
              activeWxid: nil, wxidCount: 0, expectedWxid: nil, bindingStatus: "", unreadable: false)
    }

    func testMaintenanceOnlyIncludesNamedSelection() throws {
        let a = row(".multi2", "工作"), b = row(".multi3", "生活"), c = row(".multi4", "旅行")
        let request = try XCTUnwrap(WeChatMaintenance(action: .remove, rows: [a,b,c],
            selection: [c.bundleIdentifier, a.bundleIdentifier], running: [b.bundleIdentifier]))
        XCTAssertEqual(request.targets.map(\.appName), ["工作", "旅行"])
        XCTAssertTrue(request.title.contains("工作"))
        XCTAssertFalse(request.title.contains("生活"))
        XCTAssertTrue(request.title.contains("本机聊天数据"))
        XCTAssertTrue(request.message.contains("废纸篓"))
        let repair = try XCTUnwrap(WeChatMaintenance(action: .repair, rows: [a,b],
            selection: [b.bundleIdentifier], running: []))
        XCTAssertEqual(repair.targets.map(\.appName), ["生活"])
        XCTAssertTrue(repair.message.contains("保留"))
    }

    func testRunningRemovalIsExplicitAndOnlyForOneClone() throws {
        let original = row("", "工作"), first = row(".multi3", "生活"), last = row(".multi6", "微信 3")
        let rows = [original, first, last]
        let running = Set(rows.map(\.bundleIdentifier))
        let chosen: Set<String> = [last.bundleIdentifier]
        let req = try XCTUnwrap(WeChatMaintenance(action: .remove, rows: rows, selection: chosen,
                                                   running: running, allowSingleQuit: true))
        XCTAssertEqual(req.quitBeforeRemoval, last.bundleIdentifier)
        XCTAssertEqual(req.removalButton, "退出并移到废纸篓")
        XCTAssertTrue(req.message.contains("退出「微信 3」"))
        XCTAssertFalse(req.message.contains(first.appName))
        XCTAssertNil(WeChatMaintenance(action: .repair, rows: rows, selection: chosen,
                                       running: running, allowSingleQuit: true))
        for ids: Set<String> in [[original.bundleIdentifier], [first.bundleIdentifier, last.bundleIdentifier]] {
            XCTAssertNil(WeChatMaintenance(action: .remove, rows: rows, selection: ids,
                                           running: running, allowSingleQuit: true))
        }
        let stopped = try XCTUnwrap(WeChatMaintenance(action: .remove, rows: rows, selection: chosen,
                                                      running: [], allowSingleQuit: true))
        XCTAssertNil(stopped.quitBeforeRemoval)
        XCTAssertEqual(stopped.removalButton, "移到废纸篓")
    }

    func testNoImplicitOrRunningTargets() {
        let extra = row(".multi3", "旅行")
        for action in [WeChatMaintenance.Action.repair, .remove] {
            for suffix in ["", ".multi", ".multi0", ".multi-1", ".multi03", ".multi2.helper"] {
                let invalid = row(suffix, "微信")
                XCTAssertNil(WeChatMaintenance(action: action, rows: [invalid,extra],
                    selection: [invalid.bundleIdentifier,extra.bundleIdentifier], running: []))
            }
            XCTAssertNil(WeChatMaintenance(action: action, rows: [extra], selection: [], running: []))
            XCTAssertNil(WeChatMaintenance(action: action, rows: [], selection: [extra.bundleIdentifier], running: []))
            XCTAssertNil(WeChatMaintenance(action: action, rows: [extra], selection: [extra.bundleIdentifier],
                                            running: [extra.bundleIdentifier]))
        }
    }
}
