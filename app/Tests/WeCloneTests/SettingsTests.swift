import AppKit
import XCTest
@testable import WeClone

final class SettingsTests: XCTestCase {
    func testAuthorCodeCanLoadFromPackageResources() throws {
        let url = try XCTUnwrap(SupportCode.imageURL)
        let image = try XCTUnwrap(NSImage(contentsOf: url))
        XCTAssertTrue(image.isValid)
    }

    func testOnlyPagesWithWindowDataExposeRefresh() {
        let listPages = SettingsPage.allCases.filter(\.showsWindows)
        XCTAssertEqual(listPages, [.windows, .clones])
        XCTAssertEqual(SettingsPage.primary.map(\.rawValue), ["微信多开", "通用设置"])
        XCTAssertEqual(SettingsPage.clones.sidebarPage, .windows)
    }
}
