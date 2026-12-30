import AppKit

/// Where a dragged panel snaps on a screen, in global coordinates.
struct SnapGuides {
    static let threshold: CGFloat = 10

    let centerX: CGFloat
    let centerY: CGFloat
    /// Height of the panel's top edge when it first opens.
    let homeTop: CGFloat
    /// The panel's top edge can't be dragged outside this range.
    let topRange: ClosedRange<CGFloat>

    struct Result {
        var origin: NSPoint
        var snapsCenterX = false
        var snapsCenterY = false
        var snapsHomeTop = false
    }

    init(visibleFrame: NSRect, homeTopInset: CGFloat, topRange: ClosedRange<CGFloat>) {
        centerX = visibleFrame.midX
        centerY = visibleFrame.midY
        homeTop = visibleFrame.maxY - homeTopInset
        self.topRange = topRange
    }

    /// Each axis snaps on its own, so the panel can slide along a guide.
    func snap(_ dragged: NSRect) -> Result {
        var frame = dragged
        frame.origin.y = min(max(frame.maxY, topRange.lowerBound), topRange.upperBound) - frame.height
        var result = Result(origin: frame.origin)

        if abs(frame.midX - centerX) <= Self.threshold {
            result.origin.x = centerX - frame.width / 2
            result.snapsCenterX = true
        }

        let centeredTop = centerY + frame.height / 2
        let toCenter = topRange.contains(centeredTop) ? abs(frame.maxY - centeredTop) : .infinity
        let toHome = topRange.contains(homeTop) ? abs(frame.maxY - homeTop) : .infinity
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

/// Draws the lines as shape layers. Drawing them in `draw(_:)` would back the
/// view with a bitmap the size of the screen, and the hidden window keeps it.
private final class SnapGuideView: NSView {
    private let centerX = CAShapeLayer()
    private let centerY = CAShapeLayer()
    private let homeTop = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for line in [centerX, centerY, homeTop] {
            layer?.addSublayer(line)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(_ guides: SnapGuides, snapped: SnapGuides.Result, screenOrigin: NSPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let x = guides.centerX - screenOrigin.x
        setLine(centerX, from: NSPoint(x: x, y: bounds.minY), to: NSPoint(x: x, y: bounds.maxY), isSnapped: snapped.snapsCenterX)
        for (line, y, isSnapped) in [
            (centerY, guides.centerY - screenOrigin.y, snapped.snapsCenterY),
            (homeTop, guides.homeTop - screenOrigin.y, snapped.snapsHomeTop),
        ] {
            setLine(line, from: NSPoint(x: bounds.minX, y: y), to: NSPoint(x: bounds.maxX, y: y), isSnapped: isSnapped)
        }
        CATransaction.commit()
    }

    private func setLine(_ line: CAShapeLayer, from start: NSPoint, to end: NSPoint, isSnapped: Bool) {
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        line.path = path
        line.strokeColor = (isSnapped ? NSColor.controlAccentColor : NSColor.systemGray.withAlphaComponent(0.7)).cgColor
        line.lineWidth = isSnapped ? 2 : 1
        line.lineDashPattern = isSnapped ? nil : [6, 6]
    }
}

/// Covers the panel while it can be grabbed. The SwiftUI views underneath
/// set their own cursors, which would replace the hand on every mouse move.
final class GrabCursorView: NSView {
    /// How long the hand shows before the hint joins it. Someone who already
    /// knows the gesture has started dragging by then.
    private static let hintDelay: TimeInterval = 0.6

    private var hint: DragHintView?
    private var pendingHint: DispatchWorkItem?

    var isGrabbing = false {
        didSet {
            if isGrabbing { dismissHint() }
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
        if window == nil {
            dismissHint()
        } else {
            applyCursor()
            scheduleHint()
        }
    }

    private func scheduleHint() {
        let task = DispatchWorkItem { [weak self] in self?.showHint() }
        pendingHint = task
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hintDelay, execute: task)
    }

    private func showHint() {
        let view = DragHintView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.alphaValue = 0
        addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: centerXAnchor),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        hint = view
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            view.animator().alphaValue = 1
        }
    }

    private func dismissHint() {
        pendingHint?.cancel()
        pendingHint = nil
        hint?.removeFromSuperview()
        hint = nil
    }

    /// Cursor rects only take effect once the mouse moves.
    private func applyCursor() {
        guard let window, window.frame.contains(NSEvent.mouseLocation) else { return }
        cursor.set()
    }
}

/// "Drag to move" pill shown over the panel while ⌘ is held.
private final class DragHintView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.9).cgColor
        layer?.cornerRadius = 16

        let label = NSTextField(labelWithString: "Drag to move")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
