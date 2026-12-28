import AppKit

/// Where a dragged panel snaps on a screen, in global coordinates.
struct SnapGuides {
    static let threshold: CGFloat = 10

    let centerX: CGFloat
    let centerY: CGFloat
    /// Height of the panel's top edge when it first opens.
    let homeTop: CGFloat

    struct Result {
        var origin: NSPoint
        var snapsCenterX = false
        var snapsCenterY = false
        var snapsHomeTop = false
    }

    init(visibleFrame: NSRect, homeTopInset: CGFloat) {
        centerX = visibleFrame.midX
        centerY = visibleFrame.midY
        homeTop = visibleFrame.maxY - homeTopInset
    }

    /// Each axis snaps on its own, so the panel can slide along a guide.
    func snap(_ frame: NSRect) -> Result {
        var result = Result(origin: frame.origin)

        if abs(frame.midX - centerX) <= Self.threshold {
            result.origin.x = centerX - frame.width / 2
            result.snapsCenterX = true
        }

        let toCenter = abs(frame.midY - centerY)
        let toHome = abs(frame.maxY - homeTop)
        if min(toCenter, toHome) <= Self.threshold {
            if toCenter <= toHome {
                result.origin.y = centerY - frame.height / 2
                result.snapsCenterY = true
            } else {
                result.origin.y = homeTop - frame.height
                result.snapsHomeTop = true
            }
        }
        return result
    }
}

/// Click-through window that draws the guides across the screen while the
/// panel is being dragged.
@MainActor
final class SnapGuideOverlay {
    private let guideView = SnapGuideView()
    private let window: NSWindow

    init() {
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = guideView
    }

    func show(_ guides: SnapGuides, snapped: SnapGuides.Result, on screen: NSScreen, below panel: NSWindow) {
        if window.frame != screen.frame {
            window.setFrame(screen.frame, display: false)
        }
        guideView.update(guides, snapped: snapped, screenOrigin: screen.frame.origin)
        if !window.isVisible {
            window.order(.below, relativeTo: panel.windowNumber)
        }
    }

    func hide() {
        window.orderOut(nil)
    }
}

private final class SnapGuideView: NSView {
    private struct Line {
        let isVertical: Bool
        let position: CGFloat
        let isSnapped: Bool
    }

    private var lines: [Line] = []

    func update(_ guides: SnapGuides, snapped: SnapGuides.Result, screenOrigin: NSPoint) {
        lines = [
            Line(isVertical: true, position: guides.centerX - screenOrigin.x, isSnapped: snapped.snapsCenterX),
            Line(isVertical: false, position: guides.centerY - screenOrigin.y, isSnapped: snapped.snapsCenterY),
            Line(isVertical: false, position: guides.homeTop - screenOrigin.y, isSnapped: snapped.snapsHomeTop),
        ]
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for line in lines {
            let path = NSBezierPath()
            if line.isVertical {
                path.move(to: NSPoint(x: line.position, y: bounds.minY))
                path.line(to: NSPoint(x: line.position, y: bounds.maxY))
            } else {
                path.move(to: NSPoint(x: bounds.minX, y: line.position))
                path.line(to: NSPoint(x: bounds.maxX, y: line.position))
            }
            if line.isSnapped {
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 2
            } else {
                NSColor.systemGray.withAlphaComponent(0.7).setStroke()
                path.lineWidth = 1
                path.setLineDash([6, 6], count: 2, phase: 0)
            }
            path.stroke()
        }
    }
}

/// Covers the panel while it can be grabbed. The SwiftUI views underneath
/// set their own cursors, which would replace the hand on every mouse move.
final class GrabCursorView: NSView {
    var isGrabbing = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            applyCursor()
        }
    }

    private var cursor: NSCursor { isGrabbing ? .closedHand : .openHand }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyCursor()
    }

    /// Cursor rects only take effect once the mouse moves.
    private func applyCursor() {
        guard let window, window.frame.contains(NSEvent.mouseLocation) else { return }
        cursor.set()
    }
}
