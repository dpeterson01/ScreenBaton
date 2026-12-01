import AppKit
import Foundation
import ServiceManagement

@main
struct ScreenBaton {
    @MainActor
    static func main() async {
        do {
            let desktop = MacDesktop()
            let store = try Store.standard()
            switch Array(CommandLine.arguments.dropFirst()) {
            case ["status"]:
                struct Report: Encodable {
                    let screens: [Screen]
                    let devices: [USBDevice]
                    let configuration: Configuration?
                    let ownership: Ownership?
                }
                let report = try await Report(
                    screens: desktop.screens(), devices: desktop.devices(),
                    configuration: store.configuration(), ownership: store.ownership()
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(report), as: UTF8.self))
            case ["restore"]:
                let restored = try await DisplayOperations(desktop: desktop, store: store)
                    .restore(pauseAutomation: true)
                print(restored ? "Display and original layout restored and verified." : "No app-owned display to restore.")
            case []:
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                let delegate = AppDelegate(desktop: desktop, store: store)
                app.delegate = delegate
                withExtendedLifetime(delegate) { app.run() }
            default:
                throw DeskError("Usage: ScreenBaton [status|restore]")
            }
        } catch {
            FileHandle.standardError.write(Data("ScreenBaton error: \(error)\n".utf8))
            exit(1)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let desktop: MacDesktop
    private let store: Store
    private let session: SwitchSession
    private var item: NSStatusItem?
    private var watcher: USBWatcher?
    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var instanceDescriptor: Int32 = -1
    private var hasInstanceLock = false
    private var showingSetup = false
    private var quitting = false
    private let statusItem = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
    private let automaticItem = NSMenuItem(title: "Enable automatic switching", action: #selector(toggleAutomatic), keyEquivalent: "")
    private let configureItem = NSMenuItem(title: "Configure display and USB switch...", action: #selector(configure), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")
    private var latest: SessionStatus?
    private var renderedIndicator: SessionStatus.Indicator?

    init(desktop: MacDesktop, store: Store) {
        self.desktop = desktop
        self.store = store
        self.session = SwitchSession(desktop: desktop, store: store)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try store.prepare()
            instanceDescriptor = open(store.root.appendingPathComponent("app.lock").path, O_CREAT | O_RDWR, 0o600)
            guard instanceDescriptor >= 0, flock(instanceDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                throw DeskError("ScreenBaton is already running, or its app lock is unavailable.")
            }
            hasInstanceLock = true
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            self.item = item
            let menu = NSMenu()
            menu.autoenablesItems = false
            statusItem.isEnabled = false
            automaticItem.isEnabled = false
            menu.addItem(statusItem)
            menu.addItem(.separator())
            for entry in [automaticItem, configureItem, loginItem] { entry.target = self }
            menu.addItem(automaticItem)
            let restore = NSMenuItem(title: "Pause & restore", action: #selector(restoreNow), keyEquivalent: "")
            restore.target = self
            menu.addItem(restore)
            menu.addItem(configureItem)
            menu.addItem(loginItem)
            menu.addItem(.separator())
            let quit = NSMenuItem(title: "Quit ScreenBaton", action: #selector(quit), keyEquivalent: "q")
            quit.target = self
            menu.addItem(quit)
            item.menu = menu
            let watcher = USBWatcher { [weak self] in self?.poll() }
            try watcher.start()
            self.watcher = watcher
            observeWorkspace()
            updateLoginItem()
            Task { [self] in
                await session.start { [weak self] status in
                    Task { @MainActor in self?.render(status) }
                }
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.poll() }
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
                poll()
                if await session.currentStatus().indicator == .unconfigured {
                    configure()
                }
            }
        } catch {
            show(error)
            NSApplication.shared.terminate(nil)
        }
    }

    private func render(_ status: SessionStatus) {
        latest = status
        statusItem.title = status.message
        automaticItem.state = status.enabled ? .on : .off
        automaticItem.isEnabled = status.configured && !status.busy && !status.fault && !showingSetup && !quitting
        configureItem.isEnabled = !status.busy && !showingSetup && !quitting
        guard let button = item?.button else { return }
        button.toolTip = status.message
        button.setAccessibilityLabel("ScreenBaton: \(status.message)")
        guard renderedIndicator != status.indicator else { return }
        renderedIndicator = status.indicator
        do {
            button.image = try MenuBarIcon.image(for: status.indicator)
            button.title = ""
        } catch {
            button.image = nil
            button.title = "SB!"
            show(error)
        }
    }

    private func poll() {
        Task { await session.poll() }
    }

    @objc private func toggleAutomatic() {
        let enable = latest?.enabled != true
        Task {
            do {
                if enable { try await session.setAutomatic(true) }
                else { try await session.pauseAndRestore() }
                poll()
            } catch { show(error); await session.report(error) }
        }
    }

    @objc private func restoreNow() {
        Task {
            do { try await session.pauseAndRestore() }
            catch { show(error) }
        }
    }

    @objc private func configure() {
        guard !showingSetup, !quitting else { return }
        showingSetup = true
        configureItem.isEnabled = false
        automaticItem.isEnabled = false
        Task {
            defer {
                showingSetup = false
                if !NSApplication.shared.setActivationPolicy(.accessory) {
                    show(DeskError("Could not return ScreenBaton to menu-bar-only mode."))
                }
                if let latest { render(latest) }
            }
            do {
                try await session.pauseAndRestore()
                let screens = try await desktop.screens().filter { !$0.builtin }
                let devices = try await desktop.devices()
                guard !screens.isEmpty, !devices.isEmpty else {
                    throw DeskError("Connect and select this Mac's external display and USB switch before configuring.")
                }
                let displayPicker = NSPopUpButton(frame: NSRect(x: 0, y: 58, width: 370, height: 28))
                displayPicker.addItems(withTitles: screens.map { "\($0.label) (\($0.uuid.prefix(8)))" })
                let usbPicker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 370, height: 28))
                usbPicker.addItems(withTitles: devices.map {
                    "\($0.name) (\($0.identity.vendor):\($0.identity.product), port \($0.identity.location))"
                })
                if let index = devices.firstIndex(where: { $0.name == "AV Access iDock" }) {
                    usbPicker.selectItem(at: index)
                }
                let view = NSView(frame: NSRect(x: 0, y: 0, width: 370, height: 110))
                let displayLabel = NSTextField(labelWithString: "Shared external display")
                displayLabel.frame = NSRect(x: 0, y: 88, width: 370, height: 18)
                let usbLabel = NSTextField(labelWithString: "USB device that moves with the hardware button")
                usbLabel.frame = NSRect(x: 0, y: 30, width: 370, height: 18)
                for child in [displayLabel, displayPicker, usbLabel, usbPicker] { view.addSubview(child) }
                let alert = NSAlert()
                alert.messageText = "Set up ScreenBaton"
                alert.informativeText = "Choose your shared display and switched USB device. After saving, enable automatic switching from the display icon in the menu bar. Keep your MacBook lid open."
                alert.accessoryView = view
                alert.addButton(withTitle: "Save")
                alert.addButton(withTitle: "Cancel")
                guard NSApplication.shared.setActivationPolicy(.regular) else {
                    throw DeskError("Could not show ScreenBaton in the Dock for setup.")
                }
                NSApplication.shared.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try await session.configure(
                    display: screens[displayPicker.indexOfSelectedItem],
                    usb: devices[usbPicker.indexOfSelectedItem]
                )
            } catch { show(error); await session.report(error) }
        }
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, sleeping) in [
            (NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false),
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
        ] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.session.systemSleep(sleeping) }
            })
        }
    }

    private func updateLoginItem() {
        let status = SMAppService.mainApp.status
        loginItem.state = status == .enabled || status == .requiresApproval ? .on : .off
        loginItem.title = status == .requiresApproval ? "Launch at login (approval needed)" : "Launch at login"
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            if service.status == .enabled || service.status == .requiresApproval { try service.unregister() }
            else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            updateLoginItem()
        } catch { show(error) }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard hasInstanceLock else { return .terminateNow }
        guard !quitting else { return .terminateLater }
        quitting = true
        Task {
            do {
                try await session.pauseAndRestore()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                quitting = false
                sender.reply(toApplicationShouldTerminate: false)
                show(error)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        watcher?.stop()
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        if instanceDescriptor >= 0 { close(instanceDescriptor) }
    }

    private func show(_ error: any Error) {
        NSLog("ScreenBaton: %@", String(describing: error))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ScreenBaton needs attention"
        alert.informativeText = String(describing: error)
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
