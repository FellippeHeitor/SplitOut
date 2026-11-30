import AppKit
import CoreAudio

// `SplitOut --list` prints what the app sees, for troubleshooting.
if CommandLine.arguments.contains("--list") {
    print("Outputs:")
    for d in OutputDevice.all() { print("  \(d.name)\(d.id == OutputDevice.defaultID ? "  [default]" : "")  \(d.uid)") }
    print("Apps:")
    for a in AudioApp.all() {
        print("  \(a.name)\(a.isPlaying ? "  [playing]" : "")  \(a.key)  processes: \(a.processes.count)\(a.isRegular ? "" : "  (background)")")
    }
    exit(0)
}

final class AppController: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var router: Router!
    private var classic: ClassicMenu!
    private var panel: PatchBayController!

    private enum Interface: String { case patchBay, classic }
    private var interface: Interface {
        get { UserDefaults.standard.string(forKey: "interface").flatMap(Interface.init) ?? .patchBay }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "interface") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        router = Router()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "arrow.triangle.branch",
                                           accessibilityDescription: "SplitOut")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        // On mouse down, like a menu. By mouse up the open panel has already closed itself.
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        classic = ClassicMenu(router: router) { [weak self] in self?.use(.patchBay) }
        panel = PatchBayController(router: router) { [weak self] in self?.use(.classic) }
        statusItem.menu = interface == .classic ? classic.menu : nil
        if CapturePermission.state == .notAsked {
            CapturePermission.request { [weak self] _ in self?.router.refresh() }
        }
    }

    func applicationWillTerminate(_ note: Notification) { router.shutDown() }

    /// Opening the app again shows the interface, for when the icon is hidden behind the notch.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    /// Switches and opens the new choice right away, so it's clear what changed.
    private func use(_ choice: Interface) {
        interface = choice
        panel.close()
        statusItem.menu = choice == .classic ? classic.menu : nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.show() }
    }

    private func show() {
        guard let button = statusItem.button else { return }
        if interface == .classic { button.performClick(nil) } else { panel.open(from: button) }
    }

    @objc private func statusItemClicked() {
        guard let button = statusItem.button else { return }
        panel.toggle(from: button)
    }
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
