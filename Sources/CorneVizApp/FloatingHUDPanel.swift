import AppKit
import SwiftUI

/// Borderless, always-on-top, non-activating floating HUD panel that stays above
/// all macOS windows, Spaces, and full-screen apps without ever stealing keyboard focus.
public final class FloatingHUDPanel: NSPanel {
    private static let frameDefaultsKey = "hud.panelOrigin"

    public init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 270),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.level = .statusBar
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.animationBehavior = .none
        self.contentView = contentView

        restorePositionOrCenterBottom()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public func updateSize(_ size: NSSize) {
        var frame = self.frame
        let centerX = frame.midX
        frame.size = size
        frame.origin.x = centerX - size.width / 2.0
        self.setFrame(frame, display: true, animate: false)
        clampToVisibleScreen()
    }

    public func savePosition() {
        let origin = self.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: Self.frameDefaultsKey)
    }

    public func centerAtBottom() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - frame.width / 2.0
        let y = visible.minY + 26.0
        setFrameOrigin(NSPoint(x: x, y: y))
        savePosition()
    }

    private func restorePositionOrCenterBottom() {
        if let arr = UserDefaults.standard.array(forKey: Self.frameDefaultsKey) as? [Double], arr.count == 2 {
            setFrameOrigin(NSPoint(x: arr[0], y: arr[1]))
            clampToVisibleScreen()
        } else {
            centerAtBottom()
        }
    }

    private func clampToVisibleScreen() {
        guard let screen = self.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        var origin = self.frame.origin
        origin.x = max(visible.minX - frame.width * 0.5, min(origin.x, visible.maxX - frame.width * 0.5))
        origin.y = max(visible.minY - 20, min(origin.y, visible.maxY - 40))
        if origin != self.frame.origin {
            setFrameOrigin(origin)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        savePosition()
    }
}
