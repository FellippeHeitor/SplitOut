import AppKit
import SwiftUI

/// Stands in for `@State`, whose macro comes with Xcode but not with the Command Line Tools.
@propertyWrapper
private struct Local<Value>: DynamicProperty {
    private final class Box: ObservableObject {
        @Published var value: Value
        init(_ value: Value) { self.value = value }
    }
    @StateObject private var box: Box

    init(wrappedValue: Value) { _box = StateObject(wrappedValue: Box(wrappedValue)) }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }
}

/// Apps on the left, outputs on the right, and a cable from each app to where it plays.
/// Every row has a fixed size, so the cables' ends can be worked out instead of measured.
private enum Bay {
    static let everythingElse = "*"      // the row that stands for the default output
    static let appWidth: CGFloat = 214, gutter: CGFloat = 112, deviceWidth: CGFloat = 272
    static let appHeight: CGFloat = 46, appSpacing: CGFloat = 6
    static let deviceHeight: CGFloat = 84, deviceSpacing: CGFloat = 10
    static let moreHeight: CGFloat = 26
    static let deviceX = appWidth + gutter
    static let width = deviceX + deviceWidth
    static let maxHeight: CGFloat = 540
    static let glow: CGFloat = 12, fade: CGFloat = 28, corner: CGFloat = 20
    static let resize = Animation.smooth(duration: 0.3)
    static let padding: CGFloat = 16, gap: CGFloat = 12
    static let headerHeight: CGFloat = 22, bannerHeight: CGFloat = 32
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.78)
}

struct PatchBayView: View {
    @ObservedObject var model: BayModel
    let switchInterface: () -> Void
    @Local private var drag: (id: String, point: CGPoint)? = nil
    @Local private var selected: String? = nil
    @Local private var hovered: String? = nil

    init(model: BayModel, switchInterface: @escaping () -> Void) {
        self.model = model
        self.switchInterface = switchInterface
    }

    var body: some View {
        VStack(spacing: Bay.gap) {
            header.frame(height: Bay.headerHeight)
            if model.permissionDenied { permissionBanner.frame(height: Bay.bannerHeight) }
            // The padding leaves room for a targeted card's glow, which the scroll view would clip.
            ScrollView(.vertical) { bay.padding(Bay.glow).padding(.bottom, overflows ? Bay.fade : 0) }
                .scrollBounceBehavior(.basedOnSize)
                // A scroll bar would take its width from the content; a fade says the same.
                .scrollIndicators(.never)
                .frame(width: Bay.width + 2 * Bay.glow, height: Bay.maxHeight + 2 * Bay.glow)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, overflows ? .clear : .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: Bay.fade)
                    }
                }
                .padding(-Bay.glow)
        }
        .padding(Bay.padding)
        .frame(width: Self.fullSize.width, height: Self.fullSize.height, alignment: .top)
        .background {
            let tint = defaultDevice.map { model.color(of: $0.id) } ?? .accentColor
            RadialGradient(colors: [tint.opacity(0.16), .clear], center: .topTrailing, startRadius: 0, endRadius: 520)
                .animation(.easeInOut(duration: 0.5), value: defaultDevice?.id)
                .ignoresSafeArea()
        }
        .frame(height: panelHeight, alignment: .top)
        .clipShape(outline)
        .background {
            outline.stroke(.black.opacity(0.45), lineWidth: 6).blur(radius: 9)
            PanelMaterial()
        }
        .overlay { outline.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
        .animation(Bay.resize, value: panelHeight)
        .padding(Self.windowMargin)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height, alignment: .top)
        .onChange(of: rows.map(\.id)) { _, ids in
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
    }

    // MARK: Around the bay

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: Glyph.image()).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("SplitOut").font(.headline)
            Spacer()
            Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Menu {
                Toggle("Show Virtual Outputs", isOn: $model.showVirtual)
                Toggle("Open at Login", isOn: Binding(get: { AppActions.opensAtLogin },
                                                      set: { _ in AppActions.toggleLogin() }))
                Divider()
                Button("Use Classic Interface", action: switchInterface)
                Divider()
                Button("Quit SplitOut") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Image(systemName: "gearshape.fill") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .focusEffectDisabled()
                .accessibilityLabel("Settings")
        }
    }

    private var permissionBanner: some View {
        Button(action: AppActions.openPrivacySettings) {
            Label("Allow audio recording in System Settings to route apps", systemImage: "exclamationmark.triangle.fill")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private var hint: String {
        if let drag {
            let name = rowName(drag.id)
            if let target = dropDevice { return "Play \(name) on \(target.name)" }
            if dropsOnEverythingElse { return "\(name) follows everything else" }
            return "Drop \(name) on an output"
        }
        if let selected { return "Choose an output for \(rowName(selected))" }
        return "Drag an app to an output, or click one and then the other"
    }

    // MARK: Layout

    private var rows: [BayApp] { model.apps + (model.showIdle ? model.idleApps : []) }
    private var defaultDevice: BayDevice? { model.devices.first(where: \.isDefault) }

    private var appsHeight: CGFloat {
        CGFloat(rows.count + 1) * (Bay.appHeight + Bay.appSpacing) - Bay.appSpacing
            + (model.idleApps.isEmpty ? 0 : Bay.moreHeight + Bay.appSpacing)
    }
    private var devicesHeight: CGFloat {
        max(CGFloat(model.devices.count) * (Bay.deviceHeight + Bay.deviceSpacing) - Bay.deviceSpacing, 0)
    }
    private var bayHeight: CGFloat { max(appsHeight, devicesHeight) }

    /// The content is always laid out this big, and the panel shows as much of it as fits.
    private static let fullSize = CGSize(width: Bay.width + 2 * Bay.padding,
                                         height: 2 * Bay.padding + Bay.headerHeight + Bay.gap
                                             + Bay.bannerHeight + Bay.gap + Bay.maxHeight)
    /// Room for the shadow.
    static let windowMargin: CGFloat = 28
    static let windowSize = CGSize(width: fullSize.width + 2 * windowMargin, height: fullSize.height + 2 * windowMargin)

    private var overflows: Bool { bayHeight > Bay.maxHeight }
    private var panelHeight: CGFloat {
        2 * Bay.padding + Bay.headerHeight + Bay.gap
            + (model.permissionDenied ? Bay.bannerHeight + Bay.gap : 0)
            + min(bayHeight, Bay.maxHeight)
    }
    private var outline: RoundedRectangle { RoundedRectangle(cornerRadius: Bay.corner, style: .continuous) }

    /// Row 0 is "Everything else". Silent apps come after the button that reveals them, which
    /// therefore stays put.
    private func appY(_ row: Int) -> CGFloat {
        CGFloat(row) * (Bay.appHeight + Bay.appSpacing)
            + (row > model.apps.count ? Bay.moreHeight + Bay.appSpacing : 0)
    }
    private var moreY: CGFloat { CGFloat(model.apps.count + 1) * (Bay.appHeight + Bay.appSpacing) }
    private func deviceY(_ index: Int) -> CGFloat { CGFloat(index) * (Bay.deviceHeight + Bay.deviceSpacing) }

    private func rowName(_ id: String) -> String {
        id == Bay.everythingElse ? "everything else" : rows.first { $0.id == id }?.name ?? ""
    }

    private struct CableEnds: Identifiable {
        let id: String
        let device: String
        let from, to: CGPoint
        let follows: Bool        // an app without a route of its own
        let playing: Bool
        let live: Bool           // the route works right now
    }

    private var cables: [CableEnds] {
        var plugs: [(id: String, row: Int, device: String, follows: Bool, playing: Bool, live: Bool)] = []
        let home = defaultDevice?.id
        if let home { plugs.append((Bay.everythingElse, 0, home, false, false, true)) }
        for (i, app) in rows.enumerated() {
            if let route = app.route {
                plugs.append((app.id, i + 1, route.deviceUID, false, app.playing, app.status == nil))
            } else if let home {
                plugs.append((app.id, i + 1, home, true, app.playing, true))
            }
        }
        return plugs.compactMap { plug in
            guard let d = model.devices.firstIndex(where: { $0.id == plug.device }) else { return nil }
            // Cables to the same device get a jack each, in the order of their rows.
            let mates = plugs.filter { $0.device == plug.device }
            let place = CGFloat(mates.firstIndex { $0.id == plug.id } ?? 0) - CGFloat(mates.count - 1) / 2
            let pitch = min(13, (Bay.deviceHeight - 24) / CGFloat(max(mates.count - 1, 1)))
            return CableEnds(id: plug.id, device: plug.device,
                             from: CGPoint(x: Bay.appWidth, y: appY(plug.row) + Bay.appHeight / 2),
                             to: CGPoint(x: Bay.deviceX, y: deviceY(d) + Bay.deviceHeight / 2 + place * pitch),
                             follows: plug.follows, playing: plug.playing, live: plug.live)
        }
    }

    // MARK: The bay

    private struct LayoutKey: Equatable {
        let apps: [BayApp]
        let devices: [String]
        let home: String?
    }

    private var bay: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { selected = nil }
            ForEach(cables) { cable in
                CableView(meters: model.meters, id: cable.id, from: cable.from, to: cable.to,
                          color: model.color(of: cable.device), follows: cable.follows,
                          playing: cable.playing && cable.live, dimmed: drag?.id == cable.id || !cable.live,
                          highlighted: selected == cable.id || hovered == cable.id)
            }
            .allowsHitTesting(false)

            row(id: Bay.everythingElse, index: 0, app: nil)
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, app in
                row(id: app.id, index: i + 1, app: app)
            }
            if !model.idleApps.isEmpty { moreButton.offset(y: moreY) }

            ForEach(Array(model.devices.enumerated()), id: \.element.id) { i, device in
                DeviceCard(model: model, device: device, color: model.color(of: device.id),
                           choosing: selected != nil || drag != nil, targeted: dropDevice?.id == device.id) {
                    guard let id = selected else { return }
                    connect(id, to: device)
                    selected = nil
                }
                .frame(width: Bay.deviceWidth, height: Bay.deviceHeight)
                .offset(x: Bay.deviceX, y: deviceY(i))
                .transition(.opacity)
            }

            if let drag, let start = dragStart(drag.id) {
                LooseCable(from: start, to: drag.point,
                           color: dropDevice.map { model.color(of: $0.id) } ?? .secondary)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: Bay.width, height: bayHeight, alignment: .topLeading)
        .coordinateSpace(name: "bay")
        .animation(Bay.spring, value: LayoutKey(apps: rows, devices: model.devices.map(\.id), home: defaultDevice?.id))
    }

    private func row(id: String, index: Int, app: BayApp?) -> some View {
        let device = app?.route.flatMap { route in model.devices.first { $0.id == route.deviceUID } }
            ?? (app?.route == nil ? defaultDevice : nil)
        return AppRowView(meters: model.meters, id: id, app: app, deviceName: device?.name,
                          color: device.map { model.color(of: $0.id) },
                          selected: selected == id,
                          targeted: app == nil && dropsOnEverythingElse,
                          reset: { model.setRoute(of: id, to: nil) })
            .frame(width: Bay.appWidth, height: Bay.appHeight)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered = id } else if hovered == id { hovered = nil }
            }
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { selected = selected == id ? nil : id } }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("bay"))
                .onChanged { value in
                    model.isDragging = true
                    selected = nil
                    drag = (id, value.location)
                }
                .onEnded { _ in drop() })
            .contextMenu {
                if let app, app.route != nil || app.dormant {
                    Button("Same as Everything Else") { model.setRoute(of: id, to: nil) }
                    Divider()
                }
                ForEach(model.devices.filter { $0.device != nil }) { device in
                    Button(device.name) { connect(id, to: device) }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                ForEach(model.devices.filter { $0.device != nil }) { device in
                    Button("Play on \(device.name)") { connect(id, to: device) }
                }
                if app?.route != nil || app?.dormant == true {
                    Button("Same as everything else") { model.setRoute(of: id, to: nil) }
                }
            }
            .offset(y: appY(index))
            .transition(.opacity)
    }

    private var moreButton: some View {
        Button {
            model.showIdle.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(model.showIdle ? 90 : 0))
                    .animation(.easeOut(duration: 0.2), value: model.showIdle)
                // The same text either way: swapping it would cross-fade into a smear.
                Text("\(model.idleApps.count) silent app\(model.idleApps.count == 1 ? "" : "s")")
                Spacer()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(width: Bay.appWidth, height: Bay.moreHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(model.showIdle ? "expanded" : "collapsed")
    }

    // MARK: Connecting

    private func dragStart(_ id: String) -> CGPoint? {
        if id == Bay.everythingElse { return CGPoint(x: Bay.appWidth, y: appY(0) + Bay.appHeight / 2) }
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return CGPoint(x: Bay.appWidth, y: appY(i + 1) + Bay.appHeight / 2)
    }

    private var dropDevice: BayDevice? {
        guard let drag, drag.point.x > Bay.deviceX - 24, drag.point.x < Bay.width + 12 else { return nil }
        return model.devices.enumerated().first { i, device in
            device.device != nil
                && drag.point.y >= deviceY(i) - Bay.deviceSpacing / 2
                && drag.point.y < deviceY(i) + Bay.deviceHeight + Bay.deviceSpacing / 2
        }?.element
    }

    private var dropsOnEverythingElse: Bool {
        guard let drag, drag.id != Bay.everythingElse, drag.point.x >= 0, drag.point.x < Bay.appWidth else { return false }
        return drag.point.y >= appY(0) && drag.point.y < appY(0) + Bay.appHeight
    }

    private func drop() {
        if let drag {
            if let target = dropDevice { connect(drag.id, to: target) }
            else if dropsOnEverythingElse { model.setRoute(of: drag.id, to: nil) }
        }
        drag = nil
        model.isDragging = false
    }

    private func connect(_ id: String, to device: BayDevice) {
        guard device.device != nil else { return }
        if id == Bay.everythingElse { model.makeDefault(device) } else { model.setRoute(of: id, to: device) }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// The system's popover material, showing what is behind the window.
private struct PanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        // This material ignores clipping, but takes a stretchable mask.
        let radius = Bay.corner
        let mask = NSImage(size: CGSize(width: 2 * radius + 1, height: 2 * radius + 1), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - Cables

private struct CableShape: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { AnimatablePair(from.animatableData, to.animatableData) }
        set { from.animatableData = newValue.first; to.animatableData = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let reach = max(abs(to.x - from.x) * 0.55, 30)
        return Path { p in
            p.move(to: from)
            p.addCurve(to: to, control1: CGPoint(x: from.x + reach, y: from.y),
                       control2: CGPoint(x: to.x - reach, y: to.y))
        }
    }
}

private struct CableView: View {
    @ObservedObject var meters: BayMeters
    let id: String
    let from, to: CGPoint
    let color: Color
    let follows, playing, dimmed, highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = CableShape(from: from, to: to)
        let level = CGFloat(meters.apps[id] ?? 0)
        // Glow and motion stand for sound that was measured, never for a guess.
        let sounding = playing && !dimmed && level > 0
        let strength = dimmed ? 0.18 : follows ? (playing ? 0.55 : 0.2) : 0.95
        ZStack(alignment: .topLeading) {
            if sounding {
                shape.stroke(color.opacity(0.48 * level.squareRoot()), style: StrokeStyle(lineWidth: 6 + 12 * level, lineCap: .round))
                    .blur(radius: 4)
            }
            shape.stroke(color.opacity(highlighted ? 1 : strength),
                         style: StrokeStyle(lineWidth: follows ? 1.5 : 3, lineCap: .round,
                                            dash: follows && !playing ? [3, 5] : []))
            if sounding && !reduceMotion {
                // Sound travelling along the cable.
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    shape.stroke(.white.opacity(0.75),
                                 style: StrokeStyle(lineWidth: follows ? 1.5 : 2, lineCap: .round,
                                                    dash: [5, 23], dashPhase: -28 * phase))
                }
            }
            Jack(color: color.opacity(strength)).position(from)
            Jack(color: color.opacity(strength)).position(to)
        }
    }
}

private struct Jack: View {
    let color: Color
    var body: some View {
        Circle().fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().fill(.background).frame(width: 3.5, height: 3.5))
    }
}

private struct LooseCable: View {
    let from, to: CGPoint
    let color: Color

    var body: some View {
        ZStack(alignment: .topLeading) {
            CableShape(from: from, to: to)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .shadow(color: color.opacity(0.6), radius: 6)
            Jack(color: color).scaleEffect(1.5).position(to)
        }
    }
}

// MARK: - Apps

private struct AppRowView: View {
    @ObservedObject var meters: BayMeters
    let id: String
    let app: BayApp?             // nil for "Everything else"
    let deviceName: String?
    let color: Color?
    let selected, targeted: Bool
    let reset: () -> Void
    @Local private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(app?.name ?? "Everything else").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(subtitle).font(.system(size: 10.5)).lineLimit(1)
                    .foregroundStyle(app?.route != nil && app?.status != nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 0)
            if (app?.route != nil || app?.dormant == true) && hovering {
                Button(action: reset) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Play with everything else again")
            } else if app?.playing == true {
                if let levels = meters.history[id] {
                    LevelBars(levels: levels, color: color ?? .secondary)
                } else {
                    // Not passing through SplitOut, so there is nothing to measure.
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(color ?? .secondary)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering || selected || targeted ? 0.11 : 0.055))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected || targeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.07)),
                              lineWidth: selected || targeted ? 2 : 1)
        }
        .opacity(app == nil || app?.playing == true || app?.route != nil ? 1 : 0.75)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(app?.status ?? "")
    }

    private var subtitle: String {
        guard let app else { return deviceName ?? "Default output" }
        if app.dormant { return "Already the default output" }
        guard let route = app.route else { return app.playing ? "Playing" : "Silent" }
        return app.status ?? "→ \(deviceName ?? route.deviceName)"
    }

    @ViewBuilder private var icon: some View {
        if let path = app?.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
        } else {
            Image(systemName: app == nil ? "square.grid.2x2.fill" : "app.dashed")
                .font(.system(size: 18)).foregroundStyle(color ?? .secondary)
        }
    }
}

/// The app's last few measured levels, newest on the right. Flat when it is silent.
private struct LevelBars: View {
    let levels: [Float]
    let color: Color

    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule().fill(color).frame(width: 2, height: 2 + 14 * CGFloat(level).squareRoot())
            }
        }
        .frame(width: 20, height: 18)
        .accessibilityHidden(true)
    }
}

// MARK: - Outputs

private struct DeviceCard: View {
    @ObservedObject var model: BayModel
    let device: BayDevice
    let color: Color
    let choosing, targeted: Bool
    let choose: () -> Void
    @Local private var hovering = false

    private var connected: Bool { device.device != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: device.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(device.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                badge
            }
            if connected {
                VolumePill(meters: model.meters, device: device, color: color,
                           set: { model.setVolume($0, of: device.id) },
                           toggleMute: { model.toggleMute(device) })
                    // While an app is being connected, the whole card is the target.
                    .allowsHitTesting(!choosing)
            } else {
                Text("Not connected").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(lit ? 0.34 : 0.18), color.opacity(lit ? 0.2 : 0.07)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(color.opacity(lit ? 1 : choosing ? 0.6 : 0.25), lineWidth: lit ? 2 : 1)
        }
        .shadow(color: lit ? color.opacity(0.5) : .clear, radius: 8)
        .scaleEffect(lit ? 1.015 : 1)
        .opacity(connected ? 1 : 0.5)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: choose)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: lit)
        .animation(.easeOut(duration: 0.15), value: choosing)
    }

    private var lit: Bool { targeted || (choosing && hovering && connected) }

    @ViewBuilder private var badge: some View {
        if device.isDefault {
            Text("Default")
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(color.opacity(0.3), in: Capsule())
        } else if connected && hovering && !choosing {
            Button("Make Default") { model.makeDefault(device) }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
    }
}

/// A wide volume bar: click or drag anywhere on it. The speaker mutes.
private struct VolumePill: View {
    @ObservedObject var meters: BayMeters
    let device: BayDevice
    let color: Color
    let set: (Float) -> Void
    let toggleMute: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggleMute) {
                Image(systemName: device.volume <= 0 ? "speaker.slash.fill" : "speaker.wave.3.fill",
                      variableValue: Double(device.volume))
                    .font(.system(size: 12))
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(device.volume <= 0 ? "Unmute \(device.name)" : "Mute \(device.name)")

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.1))
                    Rectangle().fill(color.gradient)
                        .frame(width: geo.size.width * CGFloat(device.volume))
                    if let level = meters.devices[device.id], level > 0 {
                        Rectangle().fill(.white.opacity(0.35))
                            .frame(width: geo.size.width * CGFloat(min(device.volume, level.squareRoot())))
                    }
                }
                .clipShape(Capsule())
                .contentShape(Capsule())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { set(Float($0.location.x / max(geo.size.width, 1))) })
            }
            .frame(height: 18)
            .accessibilityElement()
            .accessibilityLabel("\(device.name) volume")
            .accessibilityValue("\(Int((device.volume * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(device.volume + 0.05)
                case .decrement: set(device.volume - 0.05)
                @unknown default: break
                }
            }

            Text("\(Int((device.volume * 100).rounded()))%")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .disabled(!device.canSetVolume)
        .opacity(device.canSetVolume ? 1 : 0.4)
        .help(device.canSetVolume ? "" : "This device has no volume control of its own. Allow audio recording so SplitOut can provide one.")
    }
}
