import AppKit
import SwiftUI

/// Shows the patch bay under the menu bar icon until the user clicks elsewhere.
///
/// The window never changes size: it is a clear sheet big enough for the tallest panel, which the
/// view draws on. Resizing a window along with its content isn't atomic, so a popover that grows
/// and shrinks shows its content out of place for a frame here and there.
final class PatchBayController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private let model: BayModel
    private let switchInterface: () -> Void
    private var clickMonitor: Any?
    private var closedAt = Date.distantPast

    init(router: Router, switchInterface: @escaping () -> Void) {
        model = BayModel(router: router)
        self.switchInterface = switchInterface
    }

    func toggle(from button: NSStatusBarButton) {
        if panel != nil { return close() }
        // The click that closes the panel by landing outside it may be this very one.
        if Date().timeIntervalSince(closedAt) > 0.25 { open(from: button) }
    }

    func open(from button: NSStatusBarButton) {
        guard panel == nil else { return }
        let panel = BayPanel(contentRect: CGRect(origin: .zero, size: PatchBayView.windowSize),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // the view draws one that keeps up with it
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        self.panel = panel
        model.start()
        // Let the first reading arrive, so the panel opens at its final size.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            guard self.panel === panel else { return }
            let host = NSHostingView(rootView: PatchBayView(model: model, switchInterface: switchInterface))
            host.sizingOptions = []
            host.safeAreaRegions = []
            panel.contentView = host
            place(panel, under: button)
            panel.alphaValue = 0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    private func place(_ panel: NSPanel, under button: NSStatusBarButton) {
        guard let anchor = button.window?.frame, let screen = button.window?.screen ?? NSScreen.main else { return }
        let size = PatchBayView.windowSize, margin = PatchBayView.windowMargin
        let area = screen.visibleFrame
        // The panel itself stays on screen; the clear margin around it may hang off.
        let x = min(max(anchor.midX - size.width / 2, area.minX + 8 - margin), area.maxX - 8 + margin - size.width)
        let top = min(anchor.minY, area.maxY) - 6 + margin
        panel.setFrame(CGRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        closedAt = Date()
        model.stop()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        panel.delegate = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: {
            panel.orderOut(nil)
            panel.contentView = nil             // stops its animations too
        }
    }

    func windowDidResignKey(_ note: Notification) { close() }
}

private final class BayPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    // Don't push the panel down by its clear margin.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}
