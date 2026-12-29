import AppKit
import SwiftUI

/// Non-activating floating panel for the search interface.
/// Uses NSPanel + .nonactivatingPanel so the previously focused app keeps focus.
/// This allows "paste to frontmost app" to work after selecting a clipboard item.
@MainActor
final class SearchPanel: NSPanel {
    private let hostingView: NSHostingView<MainView>
    let viewModel = SearchViewModel()

    /// The app that was frontmost before we showed the panel.
    private var previousApp: NSRunningApplication?

    /// Floating action panel window.
    private var actionWindow: NSWindow?
    private var actionHosting: NSHostingView<ActionPanelView>?
    private var actionSelectedIndex = 0

    init() {
        let mainView = MainView(viewModel: viewModel)
        hostingView = NSHostingView(rootView: mainView)
        // Default sizingOptions (.standardBounds) for correct auto-sizing.
        // Removing .titled eliminates the title bar constraints that caused
        // the infinite recursion between updateWindowContentSizeExtremaIfNecessary
        // and updateConstraints when display configuration changes (macOS 14/15).
        // The panel's visual appearance is unchanged — SwiftUI provides its own
        // glassmorphism background via VisualEffectBackground + RoundedRectangle.

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.contentView = hostingView
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        // The system open animation draws the shadow rim for the unmasked
        // rectangle, leaving a straight line across the rounded top corners
        // for about half a second.
        self.animationBehavior = .none

        if let cv = self.contentView {
            Theme.shapePanelWindow(cv, radius: Theme.panelRadius)
        }

        // Accept keyboard input even without activating the app
        self.becomesKeyOnlyIfNeeded = false

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        if let contentView = self.contentView {
            NSLayoutConstraint.activate([
                hostingView.topAnchor.constraint(equalTo: contentView.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                hostingView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            ])
        }

        // Wire up the paste action
        viewModel.onPasteAndHide = { [weak self] in
            self?.pasteToFrontmostApp()
        }

        // Wire up grab selection for AI commands
        viewModel.onGrabSelection = { [weak self] completion in
            self?.grabSelectionFromPreviousApp(completion: completion)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(contentDidResize),
            name: NSWindow.didResizeNotification,
            object: self
        )

        viewModel.loadAISettings()
    }

    @objc private func contentDidResize() {
        guard isVisible else { return }
        settleTop()
    }

    /// Whether the user has ever positioned the panel manually.
    private var hasUserPosition = false

    func showPanel() {
        // Remember the currently focused app before showing
        previousApp = NSWorkspace.shared.frontmostApplication

        // Pick up any Settings change to the AI master switch.
        viewModel.loadAISettings()

        if !hasUserPosition || reachableScreen == nil {
            moveToHome()
        } else {
            settleTop()
        }

        // Do NOT call NSApp.activate — keep the previous app focused
        makeKeyAndOrderFront(nil)
        viewModel.selectAll()
        // Pick up apps installed/removed since the last time the panel opened.
        viewModel.refreshApps()
    }

    /// Default position, on the screen with the mouse.
    private func moveToHome() {
        let screen = NSScreen.screens.first(where: {
            NSMouseInRect(NSEvent.mouseLocation, $0.frame, false)
        }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        if !hasUserPosition {
            homeTopInset = visible.height * 0.25 - frame.height
            hasUserPosition = true
        }
        chosenScreen = screen
        chosenTop = visible.maxY - homeTopInset
        setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: chosenTop - frame.height))
        settleTop()
    }

    func hidePanel() {
        hideActionPanel()
        orderOut(nil)
    }

    /// Hide panel, re-activate the previous app, and simulate Cmd+V to paste.
    func pasteToFrontmostApp() {
        hidePanel()

        // Re-activate the previous app
        if let app = previousApp {
            app.activate()
        }

        // Small delay to let the app activate, then simulate Cmd+V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.simulatePaste()
        }
    }

    /// Simulate Cmd+V keystroke.
    private func simulatePaste() {
        let source = CGEventSource(stateID: .combinedSessionState)

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true) // V key
        keyDown?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyUp?.flags = .maskCommand
        keyUp?.post(tap: .cghidEventTap)
    }

    /// Hide panel, activate previous app, simulate Cmd+C to grab selection, then call back.
    func grabSelectionFromPreviousApp(completion: @escaping (String) -> Void) {
        let pasteboard = NSPasteboard.general
        let previousContent = pasteboard.string(forType: .string)

        // Hide panel and activate previous app
        hidePanel()
        previousApp?.activate()

        // Wait for app activation, then simulate Cmd+C
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            pasteboard.clearContents()
            self.simulateCopy()

            // Wait for clipboard to update
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let selection = pasteboard.string(forType: .string) ?? ""

                // Restore previous clipboard content
                pasteboard.clearContents()
                if let prev = previousContent {
                    pasteboard.setString(prev, forType: .string)
                    pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                }

                // Re-show panel and call back
                self.makeKeyAndOrderFront(nil)
                completion(selection)
            }
        }
    }

    /// Simulate Cmd+C keystroke.
    private func simulateCopy() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true)
        cDown?.flags = .maskCommand
        cDown?.post(tap: .cghidEventTap)
        let cUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        cUp?.flags = .maskCommand
        cUp?.post(tap: .cghidEventTap)
    }

    // MARK: - Action Panel

    func showActionPanel() {
        let actions = viewModel.currentActions
        guard !actions.isEmpty else { return }
        actionSelectedIndex = 0

        let title = viewModel.results.indices.contains(viewModel.selectedIndex)
            ? viewModel.results[viewModel.selectedIndex].title : ""

        let panelView = ActionPanelView(
            title: title,
            actions: actions,
            onDismiss: { [weak self] in self?.hideActionPanel() },
            selectedIndex: actionSelectedIndex
        )
        let hosting = NSHostingView(rootView: panelView)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)

        let window = NSPanel(
            contentRect: hosting.frame,
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        Theme.shapePanelWindow(hosting, radius: Theme.popoverRadius)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.level = .floating

        // Position to the right of the main panel, or to the left near the
        // edge of the screen
        let mainFrame = self.frame
        let size = hosting.frame.size
        var origin = NSPoint(x: mainFrame.maxX + 8, y: mainFrame.maxY - size.height - 40)
        if let visible = reachableScreen?.visibleFrame {
            if origin.x + size.width > visible.maxX {
                origin.x = mainFrame.minX - 8 - size.width
            }
            // Neither side has room: overlap the panel instead.
            if origin.x < visible.minX {
                origin.x = visible.maxX - size.width
            }
            origin.y = max(origin.y, visible.minY)
        }
        window.setFrameOrigin(origin)

        window.orderFront(nil)
        actionWindow = window
        actionHosting = hosting
        viewModel.showActionPanel = true
    }

    func hideActionPanel() {
        actionWindow?.orderOut(nil)
        actionWindow = nil
        actionHosting = nil
        viewModel.showActionPanel = false
        actionSelectedIndex = 0
    }

    func updateActionPanelSelection() {
        guard let hosting = actionHosting else { return }
        let actions = viewModel.currentActions
        let title = viewModel.results.indices.contains(viewModel.selectedIndex)
            ? viewModel.results[viewModel.selectedIndex].title : ""

        let panelView = ActionPanelView(
            title: title,
            actions: actions,
            onDismiss: { [weak self] in self?.hideActionPanel() },
            selectedIndex: actionSelectedIndex
        )
        // Swap the root view rather than the hosting view, which carries the
        // window's rounded mask and edge.
        hosting.rootView = panelView
    }

    var isPanelVisible: Bool {
        isVisible && isKeyWindow
    }

    // Auto-hide when losing focus
    override func resignKey() {
        super.resignKey()
        hidePanel()
    }

    // NSPanel override: allow key events even when app is not active
    override var canBecomeKey: Bool { true }

    // MARK: - Dragging

    /// Distance from the top of the screen to the panel where it first opened.
    private var homeTopInset: CGFloat = 0
    /// Top edge the user last left the panel at. The panel sits higher than
    /// this while its content is too tall to fit below it.
    private var chosenTop: CGFloat = 0
    private var chosenScreen: NSScreen?
    /// Mouse position and the panel's top left corner when the drag started.
    private var dragStart: (mouse: NSPoint, topLeft: NSPoint)?
    private var lastSnap: SnapGuides.Result?
    private var grabCursorView: GrabCursorView?
    private var pendingGrabCursor: DispatchWorkItem?
    private lazy var snapGuideOverlay = SnapGuideOverlay()

    /// ⌘-drag moves the panel from anywhere on it. Plain drags stay with the
    /// content, which uses them to select text and press buttons.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            updateGrabCursor(for: event.modifierFlags)
            super.sendEvent(event)
        case .leftMouseDown where event.modifierFlags.contains(.command):
            beginDrag()
        case .leftMouseDown, .rightMouseDown:
            // A menu swallows the release of ⌘, which would leave the cover
            // in the way of plain clicks.
            hideGrabCursor()
            super.sendEvent(event)
        case .leftMouseDragged where dragStart != nil:
            continueDrag()
        case .leftMouseUp where dragStart != nil:
            endDrag()
            if !event.modifierFlags.contains(.command) {
                hideGrabCursor()
            }
        default:
            super.sendEvent(event)
        }
    }

    private func beginDrag() {
        hideActionPanel()
        dragStart = (NSEvent.mouseLocation, NSPoint(x: frame.minX, y: frame.maxY))
        showGrabCursor()
        grabCursorView?.isGrabbing = true
    }

    private func continueDrag() {
        guard let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        var target = frame
        target.origin.x = dragStart.topLeft.x + mouse.x - dragStart.mouse.x
        target.origin.y = dragStart.topLeft.y + mouse.y - dragStart.mouse.y - frame.height

        let mouseScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        guard let screen = mouseScreen ?? chosenScreen else { return }

        let guides = SnapGuides(
            visibleFrame: screen.visibleFrame,
            homeTopInset: homeTopInset,
            topRange: topRange(on: screen)
        )
        let snap = guides.snap(target)
        let isNewSnap = (snap.snapsCenterX && lastSnap?.snapsCenterX != true)
            || (snap.snapsCenterY && lastSnap?.snapsCenterY != true)
            || (snap.snapsHomeTop && lastSnap?.snapsHomeTop != true)
        // The panel already sits on a guide when a drag starts from there.
        if isNewSnap && lastSnap != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastSnap = snap

        chosenScreen = screen
        chosenTop = snap.origin.y + frame.height
        setFrameOrigin(snap.origin)
        snapGuideOverlay.show(guides, snapped: snap, on: screen, below: self)
    }

    private func endDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        lastSnap = nil
        snapGuideOverlay.hide()
        grabCursorView?.isGrabbing = false
    }

    /// The screen showing enough of the search bar to grab, if any. There is
    /// none once the display the panel was on is unplugged. When the panel
    /// straddles two, the one it was left on wins.
    private var reachableScreen: NSScreen? {
        let bar = NSRect(
            x: frame.minX,
            y: frame.maxY - Theme.searchBarHeight,
            width: frame.width,
            height: Theme.searchBarHeight
        )
        let reachable = NSScreen.screens.filter {
            let shown = $0.visibleFrame.intersection(bar)
            return shown.width >= 100 && shown.height >= bar.height / 2
        }
        return reachable.first { $0 == chosenScreen } ?? reachable.first
    }

    /// Where the top edge can go without content running off the screen.
    /// Always leaves room for the full result list, so the search bar stays
    /// put as results come and go.
    private func topRange(on screen: NSScreen) -> ClosedRange<CGFloat> {
        let visible = screen.visibleFrame
        let lowest = visible.minY + max(frame.height, Theme.fullListPanelHeight)
        return min(lowest, visible.maxY)...visible.maxY
    }

    /// Puts the top edge where the user left it, or as close as the content
    /// and the screen allow.
    private func settleTop() {
        guard let screen = reachableScreen else { return }
        let range = topRange(on: screen)
        let top = min(max(chosenTop, range.lowerBound), range.upperBound)
        guard abs(frame.maxY - top) > 0.5 else { return }
        setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
    }

    /// Waits briefly before showing the hand, so shortcuts such as ⌘K don't
    /// flash it.
    private func updateGrabCursor(for flags: NSEvent.ModifierFlags) {
        guard dragStart == nil else { return }
        hideGrabCursor()
        guard flags.intersection([.command, .shift, .option, .control]) == .command else { return }
        let task = DispatchWorkItem { [weak self] in
            guard NSEvent.modifierFlags.contains(.command) else { return }
            self?.showGrabCursor()
        }
        pendingGrabCursor = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: task)
    }

    private func showGrabCursor() {
        guard isVisible, grabCursorView == nil else { return }
        let view = GrabCursorView(frame: hostingView.bounds)
        view.autoresizingMask = [.width, .height]
        hostingView.addSubview(view)
        grabCursorView = view
    }

    private func hideGrabCursor() {
        guard dragStart == nil else { return }
        pendingGrabCursor?.cancel()
        pendingGrabCursor = nil
        guard let view = grabCursorView else { return }
        view.removeFromSuperview()
        grabCursorView = nil
        NSCursor.arrow.set()
    }

    private var localEventMonitor: Any?

    private func installKeyMonitor() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow else { return event }
            self.hideGrabCursor()
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let keyCode = Int(event.keyCode)
            let hasCmd = flags.contains(.command)

            // Forward standard text editing shortcuts to first responder.
            // NonActivatingPanel doesn't receive Edit menu actions automatically.
            if hasCmd, self.firstResponder is NSTextView {
                let action: Selector? = switch keyCode {
                case 6: flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:")) // Z
                case 0: #selector(NSText.selectAll(_:))  // A
                case 7: #selector(NSText.cut(_:))        // X
                case 8: #selector(NSText.copy(_:))       // C
                case 9: #selector(NSText.paste(_:))      // V
                default: nil
                }
                if let action {
                    NSApp.sendAction(action, to: nil, from: nil)
                    return nil
                }
            }

            // Cmd+K — toggle action panel
            if hasCmd && keyCode == 40 { // K key
                if self.viewModel.showActionPanel {
                    self.hideActionPanel()
                } else {
                    self.showActionPanel()
                }
                return nil
            }

            // When action panel is shown, handle its navigation
            if self.viewModel.showActionPanel {
                let actions = self.viewModel.currentActions
                switch keyCode {
                case 125: // Down
                    if self.actionSelectedIndex < actions.count - 1 {
                        self.actionSelectedIndex += 1
                        self.updateActionPanelSelection()
                    }
                    return nil
                case 126: // Up
                    if self.actionSelectedIndex > 0 {
                        self.actionSelectedIndex -= 1
                        self.updateActionPanelSelection()
                    }
                    return nil
                case 36: // Enter — run selected action
                    if self.actionSelectedIndex < actions.count {
                        let action = actions[self.actionSelectedIndex]
                        action.action()
                        self.hideActionPanel()
                        if !action.keepPanel {
                            self.hidePanel()
                        }
                    }
                    return nil
                case 53: // Escape — close action panel
                    self.hideActionPanel()
                    return nil
                default:
                    return event
                }
            }

            // Cmd+Enter — save snippet/AI command form
            if hasCmd && keyCode == 36 {
                if self.viewModel.isEditingSnippet {
                    self.viewModel.saveEditingSnippet()
                    return nil
                }
                if self.viewModel.isEditingAICommand {
                    self.viewModel.saveEditingAICommand()
                    return nil
                }
            }

            // Cmd+C in Claude page — copy last response
            if hasCmd && keyCode == 8 && self.viewModel.page == .claude { // C key
                self.viewModel.claudeCopyLastResponse()
                return nil
            }

            // Cmd+Enter in Claude page — replace selected text with response
            if hasCmd && keyCode == 36 && self.viewModel.page == .claude && !self.viewModel.claudeIsStreaming {
                self.viewModel.replaceSelectedText()
                return nil
            }

            // Cmd+N — new snippet/AI command
            if hasCmd && keyCode == 45 { // N key
                if self.viewModel.page == .snippets && !self.viewModel.isEditingSnippet {
                    self.viewModel.addSnippet()
                    return nil
                }
                if self.viewModel.page == .aiCommands && !self.viewModel.isEditingAICommand {
                    self.viewModel.addAICommand()
                    return nil
                }
            }

            // Cmd+D or Cmd+Backspace — delete selected item
            if hasCmd && (keyCode == 2 || keyCode == 51) { // D key or Backspace
                if self.viewModel.page == .snippets && !self.viewModel.isEditingSnippet {
                    let items = self.viewModel.filteredSnippets
                    if self.viewModel.snippetSelectedIndex < items.count {
                        self.viewModel.deleteSnippet(id: items[self.viewModel.snippetSelectedIndex].id)
                    }
                    return nil
                }
                if self.viewModel.page == .aiCommands && !self.viewModel.isEditingAICommand {
                    let items = self.viewModel.filteredAICommands
                    if self.viewModel.aiCommandSelectedIndex < items.count {
                        self.viewModel.deleteAICommand(id: items[self.viewModel.aiCommandSelectedIndex].id)
                    }
                    return nil
                }
                if self.viewModel.page == .clipboard {
                    let items = self.viewModel.filteredClipboardItems
                    if self.viewModel.clipboardSelectedIndex < items.count {
                        self.viewModel.deleteClipboardItem(id: items[self.viewModel.clipboardSelectedIndex].id)
                    }
                    return nil
                }
            }

            // Cmd+E — edit selected snippet/AI command
            if hasCmd && keyCode == 14 { // E key
                if self.viewModel.page == .snippets && !self.viewModel.isEditingSnippet {
                    self.viewModel.editSelectedSnippet()
                    return nil
                }
                if self.viewModel.page == .aiCommands && !self.viewModel.isEditingAICommand {
                    self.viewModel.editSelectedAICommand()
                    return nil
                }
            }

            // Tab — toggle search mode (apps ↔ Claude)
            if keyCode == 48 && !hasCmd && self.viewModel.page == .main { // Tab key
                self.viewModel.toggleSearchMode()
                return nil
            }

            // Let the IME handle Enter/Escape/arrows while composing
            // (marked text means the input method is mid-composition).
            if let textView = self.firstResponder as? NSTextView,
               textView.hasMarkedText(),
               [36, 53, 125, 126].contains(keyCode) {
                return event
            }

            switch keyCode {
            case 53 where self.viewModel.isEditingSnippet: // Escape in snippet edit — cancel
                self.viewModel.cancelEditingSnippet()
                return nil
            case 53 where self.viewModel.isEditingAICommand: // Escape in AI command edit — cancel
                self.viewModel.cancelEditingAICommand()
                return nil
            case 125: // Down arrow
                self.viewModel.moveSelection(by: 1)
                return nil
            case 126: // Up arrow
                self.viewModel.moveSelection(by: -1)
                return nil
            case 36: // Enter/Return
                if self.viewModel.searchMode == .claude && self.viewModel.page == .main {
                    self.viewModel.claudeAsk()
                    return nil
                }
                if self.viewModel.page == .claude && !self.viewModel.claudeIsStreaming {
                    self.viewModel.claudeAsk()
                    return nil
                }
                self.viewModel.openSelected()
                if self.viewModel.page == .main {
                    self.hidePanel()
                }
                return nil
            case 53: // Escape
                if self.viewModel.page != .main {
                    self.viewModel.goBack()
                } else if self.viewModel.query.isEmpty {
                    self.hidePanel()
                } else {
                    self.viewModel.clearQuery()
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        installKeyMonitor()
    }

    override func orderOut(_ sender: Any?) {
        endDrag()
        hideGrabCursor()
        removeKeyMonitor()
        super.orderOut(sender)
    }
}
