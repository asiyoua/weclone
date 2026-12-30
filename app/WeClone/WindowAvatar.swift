import Foundation
import ImageIO

enum WindowAvatar {
    /// 微信把窗口最近使用的头像缓存在 head_imgs/0，文件名没有 wxid。
    /// 只在单账号且与已记住账号一致时使用，不从历史头像中猜选。
    static func thumbnail(in root: URL, active: String?, expected: String?,
                          accountCount: Int, unreadable: Bool) -> CGImage? {
        guard !unreadable, accountCount == 1, let active, !active.isEmpty,
              expected == nil || expected == active else { return nil }

        let files = FileManager.default
        var directory = root
        for part in ["all_users", "head_imgs", "0"] {
            directory.appendPathComponent(part, isDirectory: true)
            guard let attrs = try? files.attributesOfItem(atPath: directory.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory else { return nil }
        }
        guard let contents = try? files.contentsOfDirectory(atPath: directory.path) else { return nil }
        let names = contents.filter { !$0.hasPrefix(".") }
        guard names.count == 1, let name = names.first, name.utf8.allSatisfy({ (48...57).contains($0) })
        else { return nil }

        let url = directory.appendingPathComponent(name)
        guard let attrs = try? files.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let bytes = attrs[.size] as? Int, (1...5_242_880).contains(bytes),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 108,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
