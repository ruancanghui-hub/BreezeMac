import AppKit

/// A temporary, application-local black surface. This deliberately leaves macOS
/// shortcuts, app switching and system dialogs available as escape routes.
@MainActor
final class ScreenCare: NSObject {
    static let shared = ScreenCare()

    private final class Cover: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        init(on screen: NSScreen) {
            super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            isOpaque = true
            hasShadow = false
            backgroundColor = .black
            animationBehavior = .none
            level = .floating
            collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .ignoresCycle]
            setFrame(screen.frame, display: false)
        }
    }

    private var covers: [Cover] = []
    private var monitor: Any?
    private var timeout: Task<Void, Never>?
    private weak var previousKeyWindow: NSWindow?
    private var previousPresentation: NSApplication.PresentationOptions = []
    private var lastEscape: TimeInterval?

    private override init() { super.init() }

    func start() {
        // Allow the confirmation sheet to return focus to its parent first.
        DispatchQueue.main.async { [weak self] in self?.showCovers() }
    }

    private func showCovers() {
        guard NSApp.isActive, covers.isEmpty, !NSScreen.screens.isEmpty else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] event in
            guard let self else { return event }
            return self.filter(event)
        }
        guard monitor != nil else {
            let alert = NSAlert()
            alert.messageText = "无法启动屏幕清洁"
            alert.informativeText = "暂时无法屏蔽应用内输入，屏幕保持开启。"
            alert.runModal()
            return
        }

        previousKeyWindow = NSApp.keyWindow
        previousPresentation = NSApp.presentationOptions
        covers = NSScreen.screens.map(Cover.init(on:))
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        NSCursor.hide()
        for cover in covers { cover.orderFront(nil) }
        covers.first?.makeKeyAndOrderFront(nil)

        let center = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSApplication.willHideNotification,
                     NSApplication.didChangeScreenParametersNotification, NSApplication.willTerminateNotification] {
            center.addObserver(self, selector: #selector(leave(_:)), name: name, object: NSApp)
        }
        center.addObserver(self, selector: #selector(checkFocus(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification] {
            workspace.addObserver(self, selector: #selector(leave(_:)), name: name, object: nil)
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.stop()
        }
        checkFocus()
    }

    private func filter(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown, .keyUp:
            if !event.modifierFlags.intersection([.command, .control, .function]).isEmpty { return event }
            if event.type == .keyDown, event.keyCode == 53, !event.isARepeat {
                if let lastEscape, event.timestamp - lastEscape <= 1.5 {
                    DispatchQueue.main.async { [weak self] in self?.stop() }
                }
                lastEscape = event.timestamp
            }
            return nil
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .pressure,
             .tabletPoint, .gesture, .magnify, .rotate, .swipe, .smartMagnify, .quickLook:
            return nil
        default:
            return event
        }
    }

    @objc private func checkFocus(_ notification: Notification? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.covers.isEmpty else { return }
            if !NSApp.isActive || !self.covers.contains(where: { $0 === NSApp.keyWindow }) {
                self.stop()
            }
        }
    }

    @objc private func leave(_ notification: Notification) { stop() }

    private func stop() {
        guard !covers.isEmpty else { return }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        timeout?.cancel()
        timeout = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        lastEscape = nil
        NSCursor.unhide()
        NSApp.presentationOptions = previousPresentation
        for cover in covers { cover.orderOut(nil) }
        covers.removeAll()
        if NSApp.isActive && NSApp.keyWindow == nil { previousKeyWindow?.makeKey() }
        previousKeyWindow = nil
    }
}
