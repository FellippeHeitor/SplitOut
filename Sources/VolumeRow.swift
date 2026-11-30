import AppKit

/// A menu row with a device's name, volume slider and percentage.
final class VolumeRow: NSView {
    private let device: OutputDevice
    private let router: Router
    private let icon = NSImageView()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let percent = NSTextField(labelWithString: "")

    init(device: OutputDevice, router: Router, enabled: Bool) {
        self.device = device
        self.router = router
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 46))
        autoresizingMask = .width

        let name = NSTextField(labelWithString: device.name)
        name.font = .menuFont(ofSize: 0)
        name.lineBreakMode = .byTruncatingTail
        name.textColor = enabled ? .labelColor : .disabledControlTextColor

        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right

        icon.contentTintColor = .secondaryLabelColor
        slider.controlSize = .small
        slider.isContinuous = true
        slider.isEnabled = enabled
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.setAccessibilityLabel("\(device.name) volume")
        if !enabled {
            toolTip = "This device has no volume control of its own. Allow audio recording so SplitOut can provide one."
        }

        for view in [name, percent, icon, slider] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            name.trailingAnchor.constraint(lessThanOrEqualTo: percent.leadingAnchor, constant: -8),
            percent.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            percent.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            percent.widthAnchor.constraint(equalToConstant: 40),
            icon.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            slider.trailingAnchor.constraint(equalTo: percent.trailingAnchor),
            slider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        show(router.volume(of: device))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        // Don't fight the slider while it is being dragged.
        if NSEvent.pressedMouseButtons == 0 { show(router.volume(of: device)) }
    }

    private func show(_ volume: Float) {
        slider.floatValue = volume
        label(volume)
    }

    private func label(_ volume: Float) {
        percent.stringValue = "\(Int((volume * 100).rounded()))%"
        let name = volume <= 0 ? "speaker.slash.fill" : volume < 0.34 ? "speaker.wave.1.fill"
            : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    @objc private func sliderMoved() {
        router.setVolume(slider.floatValue, of: device)
        label(slider.floatValue)
    }
}
