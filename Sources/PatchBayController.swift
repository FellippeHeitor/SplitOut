import AppKit
import SwiftUI

/// Shows the patch bay in a popover under the menu bar icon. It stays open until the user
/// clicks elsewhere.
final class PatchBayController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let model: BayModel
    private let switchInterface: () -> Void
    private var closedAt = Date.distantPast

    init(router: Router, switchInterface: @escaping () -> Void) {
        model = BayModel(router: router)
        self.switchInterface = switchInterface
        super.init()
        popover.behavior = .transient
        popover.delegate = self
    }

    func toggle(from button: NSStatusBarButton) {
        if popover.isShown { return close() }
        // The click that closes the panel by landing outside it may be this very one.
        if Date().timeIntervalSince(closedAt) > 0.25 { open(from: button) }
    }

    func open(from button: NSStatusBarButton) {
        guard !popover.isShown else { return }
        model.start()
        // Let the first reading arrive, so the panel opens at its final size.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            guard !popover.isShown else { return }
            let host = NSHostingController(rootView: PatchBayView(model: model, switchInterface: switchInterface))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func close() { popover.performClose(nil) }

    func popoverDidClose(_ note: Notification) {
        closedAt = Date()
        model.stop()
        // Dropping the content stops its animations, but shrinks the window if it's still fading out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [popover] in
            if !popover.isShown { popover.contentViewController = nil }
        }
    }
}
