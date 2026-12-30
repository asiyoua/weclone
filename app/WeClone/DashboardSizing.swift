import SwiftUI
import AppKit

/// 量取顶部工具栏、滚动区内容和底部反馈各自的高度，避免把当前窗口高度当成内容高度。
struct DashboardHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

extension View {
    func includeInDashboardHeight() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: DashboardHeight.self, value: geometry.size.height)
            }
        }
    }
}

enum DashboardSizing {
    // 自动调整从常规高度起算。最小尺寸只限制手动缩放和小屏幕。
    static let defaultContentSize = NSSize(width: 820, height: 600)
    static let minimum = NSSize(width: 720, height: 284)

    static func fittedFrame(current: NSRect, visible: NSRect, content: CGFloat, titleBar: CGFloat) -> NSRect {
        let minimumHeight = minimum.height + titleBar
        let limit = max(minimumHeight, min(800, visible.height - 40))
        let preferredHeight = max(defaultContentSize.height, content)
        let height = min(limit, ceil(preferredHeight + titleBar))
        var result = current
        result.size.height = height
        result.origin.y = max(visible.minY, min(current.maxY, visible.maxY) - height)
        return result
    }
}

@MainActor
final class DashboardWindowSizer: NSObject, NSWindowDelegate {
    weak var window: NSWindow?
    private var initialHeight: CGFloat?
    private var manualHeight = false
    private var desiredHeight: CGFloat = 0
    private var resize: DispatchWorkItem?

    func update(height: CGFloat) {
        guard height > 0 else { return }
        desiredHeight = height
        resize?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fit() }
        resize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
    }

    func fit() {
        guard let window, !manualHeight, desiredHeight > 0,
              !window.inLiveResize, !window.styleMask.contains(.fullScreen),
              !window.isMiniaturized, window.attachedSheet == nil,
              let screen = window.screen ?? NSScreen.main else { return }
        let frame = DashboardSizing.fittedFrame(
            current: window.frame, visible: screen.visibleFrame, content: desiredHeight,
            titleBar: max(0, window.frame.height - window.contentLayoutRect.height)
        )
        if abs(frame.height - window.frame.height) >= 1 {
            window.setFrame(frame, display: true)
        }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        initialHeight = window?.frame.height
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let window, let initialHeight, abs(initialHeight - window.frame.height) >= 1 {
            manualHeight = true
        }
        initialHeight = nil
        fit()
    }

    func windowDidDeminiaturize(_ notification: Notification) { fit() }
    func windowDidExitFullScreen(_ notification: Notification) { update(height: desiredHeight) }
    func windowDidEndSheet(_ notification: Notification) { update(height: desiredHeight) }
}
