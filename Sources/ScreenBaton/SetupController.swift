import AppKit
import Foundation

/// A nonmodal setup window keeps sampling while the user operates the physical switch.
@MainActor
final class SetupController: NSWindowController, NSWindowDelegate {
    struct Selection {
        let display: Screen
        let usb: USBDevice
        let automatic: Bool
        let additional: [USBDevice]
    }

    private let desktop: any Desktop
    private let screens: [Screen]
    private var devices: [USBDevice]
    private let displayPicker = NSPopUpButton()
    private let usbPicker = NSPopUpButton()
    private let detectButton = NSButton(title: "Detect switch…", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let automatic = NSButton(checkboxWithTitle: "Enable automatic switching after saving", target: nil, action: nil)
    private let confirmation = NSButton(checkboxWithTitle:
        "The shared monitor switched with USB on both cycles.", target: nil, action: nil)
    private let progress = NSTextField(wrappingLabelWithString:
        "Select this Mac on your KVM, then choose Detect switch. Manual USB selection is also available.")
    private var detectionTask: Task<Void, Never>?
    private var continuation: CheckedContinuation<Selection?, Never>?
    private var group: [USBDevice] = []
    private var detected = false
    private var saving = false
    private var observers: [NSObjectProtocol] = []

    init(desktop: any Desktop, screens: [Screen], devices: [USBDevice], saved: Configuration?) {
        self.desktop = desktop
        self.screens = screens
        self.devices = devices
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 480),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Set up ScreenBaton"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        displayPicker.addItems(withTitles: screens.map { "\($0.label) (\($0.uuid.prefix(8)))" })
        if let index = screens.firstIndex(where: { $0.uuid == saved?.displayUUID }) {
            displayPicker.selectItem(at: index)
        }
        populateDevices(devices, placeholder: "Choose a device or use Detect switch")
        if let saved, saved.switches.count > 1 {
            offerGroup(saved.switches, title: "Use saved group")
        } else if let saved, let index = devices.firstIndex(where: { saved.usb.identity.matches($0.identity) }) {
            usbPicker.selectItem(at: index + 1)
        }
        usbPicker.target = self
        usbPicker.action = #selector(selectionChanged)
        detectButton.target = self
        detectButton.action = #selector(detect)
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"
        automatic.state = saved?.automationEnabled == false ? .off : .on
        confirmation.target = self
        confirmation.action = #selector(selectionChanged)
        confirmation.isHidden = true
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [cancel, saveButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        let stack = NSStackView(views: [
            NSTextField(wrappingLabelWithString:
                "Switching is paused during setup. Keep the MacBook lid open."),
            NSTextField(labelWithString: "Shared external display"), displayPicker,
            NSTextField(labelWithString: "USB device that moves with the hardware button"), usbPicker,
            detectButton, progress, confirmation, automatic, buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
            displayPicker.widthAnchor.constraint(equalTo: stack.widthAnchor),
            usbPicker.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        for label in stack.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        selectionChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func run() async -> Selection? {
        observeSleep()
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            window?.center()
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.stopDetection(message: "Sleep interrupted detection. Select this Mac and retry.")
                }
            })
        }
    }

    private func populateDevices(_ values: [USBDevice], placeholder: String) {
        group = []
        devices = values
        usbPicker.removeAllItems()
        usbPicker.addItem(withTitle: placeholder)
        usbPicker.addItems(withTitles: values.map {
            "\($0.name) (\($0.identity.vendor):\($0.identity.product), port \($0.identity.location))"
        })
    }

    private func offerGroup(_ values: [USBDevice], title: String) {
        group = values
        usbPicker.addItem(withTitle: "\(title) (\(values.count) devices)")
        usbPicker.selectItem(at: devices.count + 1)
    }

    @objc private func selectionChanged() {
        saveButton.isEnabled = !saving && detectionTask == nil && usbPicker.indexOfSelectedItem > 0
            && (!detected || confirmation.state == .on)
    }

    @objc private func detect() {
        guard !saving else { return }
        if detectionTask != nil {
            stopDetection(message: "Detection cancelled. Select this Mac before retrying.")
            return
        }
        detected = false
        confirmation.state = .off
        confirmation.isHidden = true
        usbPicker.isEnabled = false
        displayPicker.isEnabled = false
        saveButton.isEnabled = false
        detectButton.title = "Stop detection"
        progress.stringValue = "Preparing USB capture. Keep this Mac selected…"
        detectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard try await desktop.lidOpen() else {
                    throw DeskError("Open the MacBook lid, select this Mac, and retry.")
                }
                let baseline = try await desktop.devices()
                guard !baseline.isEmpty else { throw DeskError("No USB devices found. Select this Mac and retry.") }
                try Task.checkCancellation()
                populateDevices(baseline, placeholder: "Choose a device or use Detect switch")
                var detection = SwitchDetection(devices: baseline, now: ProcessInfo.processInfo.systemUptime)
                let deadline = ProcessInfo.processInfo.systemUptime + 120
                progress.stringValue = "Cycle 1 of 2: switch to the other computer for at least 5 seconds, then switch back and wait 5 seconds."
                while true {
                    try await Task.sleep(for: .milliseconds(250))
                    let current = try await desktop.devices()
                    guard try await desktop.lidOpen() else {
                        throw DeskError("The lid closed during detection. Open it and retry.")
                    }
                    try Task.checkCancellation()
                    let now = ProcessInfo.processInfo.systemUptime
                    detection.observe(current, now: now)
                    if detection.resultsReady(now: now) || (now >= deadline && !detection.candidates.isEmpty) {
                        populateDevices(detection.candidates, placeholder: "Choose a detected device")
                        if devices.count == 1 { usbPicker.selectItem(at: 1) }
                        else { offerGroup(devices, title: "Use all detected devices") }
                        detected = true
                        confirmation.isHidden = false
                        finishDetection()
                        progress.stringValue = devices.count == 1
                            ? "\(devices[0].name) disappeared and returned in both cycles. Confirm the monitor followed the same button before saving."
                            : "\(devices.count) devices disappeared and returned in both cycles. Use all to disconnect only when every device leaves, or select one."
                        selectionChanged()
                        return
                    }
                    guard now < deadline else {
                        throw DeskError("No device completed two stable cycles within 2 minutes. Select this Mac and retry, or choose a USB device manually.")
                    }
                    if !detection.candidates.isEmpty {
                        progress.stringValue = "Both cycles complete. Waiting for remaining USB devices to reconnect…"
                        continue
                    }
                    progress.stringValue = detection.isAway
                        ? "USB departure detected. Switch back to this Mac and wait 5 seconds."
                        : "Cycle \(min(detection.completedCycles + 1, 2)) of 2: switch away for at least 5 seconds, then return and wait 5 seconds."
                }
            } catch is CancellationError {
                // Stop/close already restored the controls. Never apply a late result.
            } catch {
                guard !Task.isCancelled else { return }
                stopDetection(message: "Detection stopped: \(error)")
            }
        }
    }

    private func finishDetection() {
        detectionTask = nil
        usbPicker.isEnabled = true
        displayPicker.isEnabled = true
        detectButton.title = "Detect switch…"
    }

    private func stopDetection(message: String) {
        guard detectionTask != nil else { return }
        detectionTask?.cancel()
        finishDetection()
        progress.stringValue = message
        selectionChanged()
    }

    @objc private func save() {
        guard saveButton.isEnabled else { return }
        saving = true
        saveButton.isEnabled = false
        detectButton.isEnabled = false
        usbPicker.isEnabled = false
        displayPicker.isEnabled = false
        confirmation.isEnabled = false
        Task {
            do {
                let index = usbPicker.indexOfSelectedItem - 1
                let selected = index == devices.count ? group : [devices[index]]
                guard let usb = selected.first else { throw DeskError("Choose a USB device.") }
                let display = screens[displayPicker.indexOfSelectedItem]
                let current = try await desktop.devices()
                guard selected.allSatisfy({ device in current.filter { device.identity.matches($0.identity) }.count == 1 }),
                      try await desktop.screens().contains(where: { $0.uuid == display.uuid && $0.active }) else {
                    throw DeskError("Select this Mac and reconnect the chosen display and USB device before saving.")
                }
                guard continuation != nil else { return }
                finish(Selection(display: display, usb: usb, automatic: automatic.state == .on, additional: Array(selected.dropFirst())))
            } catch {
                guard continuation != nil else { return }
                progress.stringValue = String(describing: error)
                saving = false
                detectButton.isEnabled = true
                usbPicker.isEnabled = true
                displayPicker.isEnabled = true
                confirmation.isEnabled = true
                selectionChanged()
            }
        }
    }

    @objc private func cancel() { finish(nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(nil)
        return false
    }

    private func finish(_ selection: Selection?) {
        detectionTask?.cancel()
        detectionTask = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        window?.orderOut(nil)
        let pending = continuation
        continuation = nil
        pending?.resume(returning: selection)
    }
}
