import AppKit
import XCTest
@testable import WeClone

final class WindowAvatarTests: XCTestCase {
    private var root: URL!
    private var current: URL { root.appendingPathComponent("all_users/head_imgs/0") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 240, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let jpeg = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
        try jpeg.write(to: current.appendingPathComponent("123"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func thumbnail(active: String? = "a", expected: String? = "a",
                           count: Int = 1, unreadable: Bool = false) -> CGImage? {
        WindowAvatar.thumbnail(in: root, active: active, expected: expected,
                               accountCount: count, unreadable: unreadable)
    }

    func testSingleAccountUsesOnlyThisContainersThumbnail() throws {
        let image = try XCTUnwrap(thumbnail())
        XCTAssertEqual(image.width, 108)
        XCTAssertEqual(image.height, 108)
        XCTAssertNotNil(thumbnail(expected: nil))
        let other = root.appendingPathComponent("other")
        XCTAssertNil(WindowAvatar.thumbnail(in: other, active: "a", expected: "a",
                                            accountCount: 1, unreadable: false))
    }

    func testNoGuessWhenAccountIsUncertain() {
        XCTAssertNil(thumbnail(active: nil))
        XCTAssertNil(thumbnail(active: ""))
        XCTAssertNil(thumbnail(expected: "other"))
        XCTAssertNil(thumbnail(count: 0))
        XCTAssertNil(thumbnail(count: 2))
        XCTAssertNil(thumbnail(unreadable: true))
    }

    func testAmbiguousAndInvalidImagesFallBackWithoutLookingAtHistory() throws {
        let original = current.appendingPathComponent("123")
        let history = current.deletingLastPathComponent().appendingPathComponent("998")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: original, to: history.appendingPathComponent("123"))
        let duplicate = current.appendingPathComponent("456")
        try FileManager.default.copyItem(at: original, to: duplicate)
        XCTAssertNil(thumbnail())
        try FileManager.default.removeItem(at: duplicate)
        try Data([0, 1, 2]).write(to: original)
        XCTAssertNil(thumbnail())
        try FileManager.default.removeItem(at: original)
        XCTAssertNil(thumbnail())
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: history.appendingPathComponent("123"))
        XCTAssertNil(thumbnail())
    }
}
