import AppKit
import CoreAudio
import ServiceManagement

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

final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var router: Router!
    private var volumeRows: [VolumeRow] = []
    private var volumeTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        router = Router()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "arrow.triangle.branch",
                                           accessibilityDescription: "SplitOut")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        if CapturePermission.state == .notAsked {
            CapturePermission.request { [weak self] _ in self?.router.refresh() }
        }
    }

    func applicationWillTerminate(_ note: Notification) { router.shutDown() }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let devices = OutputDevice.all()
        let routes = router.routes
        let status = router.status
        let apps = AudioApp.all()

        if CapturePermission.state == .denied {
            add(menu, "Allow audio recording in System Settings…", #selector(openPrivacySettings))
            menu.addItem(.separator())
        }

        header(menu, "Volume")
        // Virtual devices (meeting apps' drivers) only clutter the list unless they're in use.
        let inUse = Set(routes.values.map(\.deviceUID))
        let captureAllowed = [.granted, .unknown].contains(CapturePermission.state)
        volumeRows = devices.filter { !$0.isVirtual || $0.id == OutputDevice.defaultID || inUse.contains($0.uid) }
            .map { device in
                VolumeRow(device: device, router: router,
                          enabled: device.hasHardwareVolume || captureAllowed)
            }
        for row in volumeRows {
            let entry = NSMenuItem()
            entry.view = row
            menu.addItem(entry)
        }

        menu.addItem(.separator())
        header(menu, "Everything else")
        let current = devices.first { $0.id == OutputDevice.defaultID }
        let defaultItem = add(menu, current?.name ?? "Default output", nil)
        defaultItem.image = symbol("speaker.wave.2")
        defaultItem.submenu = submenu(devices.map { device in
            item(device.name, #selector(chooseDefault(_:)), device.uid, on: device.id == current?.id)
        })

        menu.addItem(.separator())
        header(menu, "Apps")
        let visible = apps.filter { $0.isPlaying || $0.isRegular || routes[$0.key] != nil }
        for app in visible { addApp(menu, key: app.key, name: app.name, path: app.path,
                                    route: routes[app.key], status: status[app.key], devices: devices) }
        // Saved routes whose app isn't running stay listed so they can be removed.
        for (key, route) in routes.sorted(by: { $0.value.appName < $1.value.appName })
        where !visible.contains(where: { $0.key == key }) {
            addApp(menu, key: key, name: route.appName, path: nil,
                   route: route, status: status[key] ?? "not playing", devices: devices)
        }
        if visible.isEmpty && routes.isEmpty { header(menu, "No apps are using audio") }

        menu.addItem(.separator())
        let login = add(menu, "Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let quit = add(menu, "Quit SplitOut", #selector(quit))
        quit.keyEquivalent = "q"
    }

    // Follow the keyboard's volume keys and other apps while the menu is open.
    func menuWillOpen(_ menu: NSMenu) {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.volumeRows.forEach { $0.reload() }
        }
        RunLoop.main.add(timer, forMode: .common)
        volumeTimer = timer
    }

    func menuDidClose(_ menu: NSMenu) {
        volumeTimer?.invalidate()
        volumeTimer = nil
    }

    private func addApp(_ menu: NSMenu, key: String, name: String, path: String?,
                        route: Route?, status: String?, devices: [OutputDevice]) {
        let entry = add(menu, name, nil)
        if let path {
            let icon = NSWorkspace.shared.icon(forFile: path)
            icon.size = NSSize(width: 16, height: 16)
            entry.image = icon
        } else {
            entry.image = symbol("app.dashed")
        }
        if let route {
            entry.state = status == nil ? .on : .mixed
            entry.subtitle = "→ \(route.deviceName)" + (status.map { " (\($0))" } ?? "")
        }
        var choices = [item("Same as everything else", #selector(clearRoute(_:)), key, on: route == nil), .separator()]
        for device in devices {
            choices.append(item(device.name, #selector(chooseRoute(_:)),
                                Route(appName: name, deviceUID: device.uid, deviceName: device.name),
                                on: route?.deviceUID == device.uid))
            choices.last?.identifier = NSUserInterfaceItemIdentifier(key)
        }
        entry.submenu = submenu(choices)
    }

    // MARK: Actions

    @objc private func chooseRoute(_ sender: NSMenuItem) {
        guard let key = sender.identifier?.rawValue, let route = sender.representedObject as? Route else { return }
        router.setRoute(route, for: key)
        if CapturePermission.state == .notAsked {
            CapturePermission.request { [weak self] _ in self?.router.refresh() }
        }
    }

    @objc private func clearRoute(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        router.setRoute(nil, for: key)
    }

    @objc private func chooseDefault(_ sender: NSMenuItem) {
        OutputDevice.all().first { $0.uid == sender.representedObject as? String }?.makeDefault()
    }

    @objc private func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Menu helpers

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector?) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        menu.addItem(i)
        return i
    }

    private func item(_ title: String, _ action: Selector, _ payload: Any, on: Bool) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        i.representedObject = payload
        i.state = on ? .on : .off
        return i
    }

    private func submenu(_ items: [NSMenuItem]) -> NSMenu {
        let m = NSMenu()
        items.forEach(m.addItem)
        return m
    }

    private func header(_ menu: NSMenu, _ title: String) { menu.addItem(.sectionHeader(title: title)) }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}

let app = NSApplication.shared
let controller = MenuController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
