import Foundation
import OSLog

actor SwitchSession {
    private let log = Logger(subsystem: "io.github.dpeterson01.ScreenBaton", category: "Switching")
    private var history: [String] = []
    private var lastPresence: [Bool]?
    private var lastLoggedMessage: String?
    private let desktop: any Desktop
    private let store: Store
    private let operations: DisplayOperations
    private var configuration: Configuration?
    private var policy = SwitchPolicy()
    private var busy = false
    private var polling = false
    private var sleeping = false
    private var offline = false
    private var fault: String?
    private var message = "Starting"
    private var disconnectTimes: [TimeInterval] = []
    private var update: (@Sendable (SessionStatus) -> Void)?

    init(desktop: any Desktop, store: Store) {
        self.desktop = desktop
        self.store = store
        self.operations = DisplayOperations(desktop: desktop, store: store)
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(update: @escaping @Sendable (SessionStatus) -> Void) async {
        self.update = update
        busy = true
        publish()
        do {
            let restored = try await operations.restore()
            configuration = try store.configuration()
            if let configuration {
                if try await desktop.osBuild() != configuration.osBuild {
                    try await validateBuild(configuration)
                }
                policy.enable(configuration.automationEnabled, now: now)
                message = policy.enabled ? (restored ? "Recovered previous display session" : "Observing switch") : "Paused"
            } else {
                message = "Choose Configure to select the shared display and USB switch"
            }
        } catch {
            logFailure(error)
            fault = String(describing: error)
            message = "Needs attention: \(error)"
        }
        busy = false
        publish()
    }

    private func validateBuild(_ saved: Configuration) async throws {
        let lease = try await store.lock()
        defer { withExtendedLifetime(lease) {} }
        let screens = try await desktop.screens()
        guard let target = screens.first(where: { $0.uuid == saved.displayUUID && !$0.builtin && $0.active }),
              screens.contains(where: { $0.builtin && $0.active && $0.width > 0 && $0.height > 0 }),
              !screens.contains(where: \.mirrored), try await desktop.lidOpen(),
              try await desktop.knownIDs().contains(target.id),
              try await saved.presence(in: desktop.devices()).allSatisfy({ $0 }),
              try store.ownership() == nil else {
            throw DeskError("macOS changed. Select this Mac, open the lid and retry validation from the menu.")
        }
        _ = try await desktop.scope()
        guard let current = try store.configuration(), current.displayUUID == saved.displayUUID,
              current.switches == saved.switches, current.automationEnabled == saved.automationEnabled else {
            throw DeskError("Setup changed during validation. Retry from Diagnostics.")
        }
        var checked = saved
        checked.osBuild = try await desktop.osBuild()
        try store.save(checked)
        configuration = checked
        record("Saved setup validated after macOS update")
    }

    func retryValidation() async throws {
        guard !busy, let saved = try store.configuration(),
              try await desktop.osBuild() != saved.osBuild else {
            throw DeskError("No macOS change pending. Check Diagnostics for current status.")
        }
        busy = true
        defer { busy = false; publish() }
        try await validateBuild(saved)
        fault = nil
        policy.enable(saved.automationEnabled, now: now)
        message = policy.enabled ? "Validated, waiting to arm" : "Validated, paused"
    }

    func configure(display: Screen, usb: USBDevice, automatic: Bool = true, additional: [USBDevice] = []) async throws {
        try await suspendAndRestore()
        guard !display.builtin else { throw DeskError("Choose an external display.") }
        let value = try await Configuration(
            displayUUID: display.uuid, usb: usb, automationEnabled: automatic, osBuild: desktop.osBuild(), additionalUSB: additional.isEmpty ? nil : additional
        )
        if automatic {
            guard try await value.presence(in: desktop.devices()).allSatisfy({ $0 }) else {
                throw DeskError("Select this Mac before saving with automatic switching enabled.")
            }
        }
        let lease = try await store.lock()
        defer { withExtendedLifetime(lease) {} }
        try store.save(value)
        configuration = value
        fault = nil
        policy.enable(automatic, now: now)
        message = automatic ? "Configured, waiting to arm" : "Configured, automation paused"
        publish()
    }

    func setAutomatic(_ enabled: Bool) async throws {
        guard var configuration else { throw DeskError("Configure the display and switch first.") }
        if enabled {
            guard fault == nil else { throw DeskError("Resolve the displayed fault or reconfigure before enabling.") }
            guard try await desktop.osBuild() == configuration.osBuild else {
                throw DeskError("macOS build changed; reconfigure and re-test first.")
            }
            let online = try await desktop.screens().contains { $0.uuid == configuration.displayUUID }
            if online, try await !operations.usbPresent(configuration) {
                throw DeskError("Select this Mac with the hardware button before enabling automation.")
            }
        }
        configuration.automationEnabled = enabled
        let lease = try await store.lock()
        policy.enable(enabled, now: now)
        do { try store.save(configuration) }
        catch {
            policy.enable(false, now: now)
            throw error
        }
        withExtendedLifetime(lease) {}
        self.configuration = configuration
        message = enabled ? "Automatic: observing before arming" : "Paused"
        publish()
    }

    func pauseAndRestore() async throws {
        policy.enable(false, now: now)
        if configuration != nil { try await setAutomatic(false) }
        try await suspendAndRestore()
        fault = nil
        publish()
    }

    // Setup and quit must restore the desktop without overwriting the saved preference.
    func suspendAndRestore() async throws {
        offline = false
        policy.enable(false, now: now)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while busy {
            guard ContinuousClock.now < deadline else {
                throw DeskError("A display operation is still finishing. Use Restore now again shortly.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        busy = true
        publish()
        do {
            let restored = try await operations.restore()
            message = restored ? "Paused; original display layout restored" : "Paused; no app-owned display to restore"
            busy = false
            publish()
        } catch {
            busy = false
            fault = String(describing: error)
            message = "Restore failed: \(error)"
            publish()
            throw error
        }
    }

    func resumeAfterSetup() {
        if let fault {
            message = "Needs attention: \(fault)"
            publish()
            return
        }
        do {
            // Standalone recovery may have paused automation while setup was open.
            configuration = try store.configuration()
            policy.enable(configuration?.automationEnabled == true, now: now)
            message = policy.enabled ? "Setup cancelled, waiting to arm" : "Setup cancelled"
        } catch {
            fault = String(describing: error)
            message = "Cannot reload configuration: \(error)"
        }
        publish()
    }

    func systemSleep(_ sleeping: Bool) {
        self.sleeping = sleeping
        policy.reset(now: now)
        guard policy.enabled else { return }
        message = sleeping ? "Sleeping; disconnect suppressed" : "Waking; observing before arming"
        publish()
    }

    private func markOffline() {
        if !offline {
            policy.reset(now: now)
            offline = true
            lastPresence = nil
        }
        message = "Offline — waiting for the shared display"
        publish()
    }

    func poll() async {
        guard let configuration, policy.enabled, fault == nil, !busy, !sleeping, !polling else { return }
        polling = true
        defer { polling = false }
        do {
            if let stored = try store.configuration(), !stored.automationEnabled {
                self.configuration = stored
                policy.enable(false, now: now)
                message = "Paused by standalone recovery"
                publish()
                return
            }
            let owned = try store.ownership()
            let beforeScreens = policy.generation
            let screens = try await desktop.screens()
            guard beforeScreens == policy.generation, !busy, !sleeping else { return }
            // A display hidden by ScreenBaton is expected to be missing until USB returns.
            if owned == nil && !screens.contains(where: { $0.uuid == configuration.displayUUID }) {
                markOffline()
                return
            }
            if offline {
                offline = false
                policy.reset(now: now)
            }
            let generation = policy.generation
            let presence = try await configuration.presence(in: desktop.devices())
            let present = presence.contains(true)
            guard generation == policy.generation else { return }
            if lastPresence != presence {
                lastPresence = presence
                record("USB connected \(presence.filter { $0 }.count)/\(presence.count)")
            }
            if policy.present != present {
                log.notice("Selected USB present: \(present, privacy: .public)")
            }
            policy.observe(present: present, now: now)
            guard !busy, fault == nil else { publish(); return }
            if let owned {
                if policy.enabled, screens.contains(where: { $0.uuid == owned.displayUUID && $0.active }) {
                    let lease = try await store.lock()
                    defer { withExtendedLifetime(lease) {} }
                    try store.clearOwnership()
                    policy.enable(false, now: now)
                    var paused = configuration
                    paused.automationEnabled = false
                    try store.save(paused)
                    self.configuration = paused
                    let detail = "Display was enabled outside ScreenBaton. Automation paused; use Pause & restore to acknowledge."
                    fault = detail
                    message = detail
                    publish()
                    return
                }
            }
            switch policy.decision(now: now, owned: owned != nil) {
            case .none:
                message = !policy.enabled ? "Paused" : owned != nil
                    ? "Switched away; shared display disconnected" : policy.armed
                    ? (present ? (presence.contains(false) ? "Automatic: partial USB group — see Diagnostics" : "Automatic: this Mac selected") : "USB disconnected, waiting for stability")
                    : (present ? "Waiting for stable USB" : "Waiting for saved USB device — check the KVM and port")
                publish()
            case .disconnect:
                disconnectTimes.removeAll { now - $0 > 30 }
                guard disconnectTimes.count < 6 else {
                    throw DeskError("Repeated display/USB oscillation detected. Automation paused.")
                }
                busy = true
                message = "Disconnecting shared display"
                publish()
                let generation = policy.generation
                let result = try await operations.disconnect(configuration) { [weak self] in
                    await self?.mayDisconnect(generation: generation) == true
                }
                busy = false
                if result == .offline {
                    markOffline()
                    return
                }
                if case .disconnected = result { disconnectTimes.append(now) }
                message = result == .disconnected ? "Switched away; shared display disconnected" : "Switch returned; disconnect cancelled"
                publish()
            case .restore:
                busy = true
                message = "Restoring shared display and layout"
                publish()
                try await operations.restore()
                busy = false
                message = "shared display and original layout restored"
                publish()
            }
        } catch {
            policy.enable(false, now: now)
            busy = true
            logFailure(error)
            var detail = String(describing: error)
            do { try await operations.restore() }
            catch { detail += " Recovery also failed: \(error)" }
            do {
                var paused = configuration
                paused.automationEnabled = false
                let lease = try await store.lock()
                defer { withExtendedLifetime(lease) {} }
                try store.save(paused)
                self.configuration = paused
            } catch { detail += " Could not persist paused state: \(error)" }
            fault = detail
            message = "Needs attention: \(detail)"
            busy = false
            publish()
        }
    }

    func currentStatus() -> SessionStatus { status() }

    private func mayDisconnect(generation: Int) -> Bool {
        policy.enabled && !sleeping && policy.generation == generation
    }

    func report(_ error: any Error) {
        message = "Action failed: \(error)"
        publish()
    }

    private func status() -> SessionStatus {
        SessionStatus(
            message: message, enabled: policy.enabled, armed: policy.armed, busy: busy,
            fault: fault != nil, configured: configuration != nil, offline: offline
        )
    }

    private func logFailure(_ error: any Error) {
        // DeskError messages describe operations. System errors may contain private paths.
        if let known = error as? DeskError {
            log.error("Switching stopped: \(known.description, privacy: .public)")
        } else {
            log.error("Switching stopped with system error \((error as NSError).code, privacy: .public)")
        }
    }

    private func record(_ description: String) {
        history.append(Date.now.formatted(date: .omitted, time: .standard) + "  " + description)
        if history.count > 50 { history.removeFirst() }
    }

    func diagnostics() async -> String {
        var rows = [message]
        do {
            if let configuration {
                let devices = try await desktop.devices()
                let states = try configuration.presence(in: devices)
                for (device, present) in zip(configuration.switches, states) {
                    rows.append("\(device.name) — \(present ? "connected" : "absent")")
                }
                let screens = try await desktop.screens()
                let active = screens.contains { $0.uuid == configuration.displayUUID && $0.active }
                rows.append("Shared display — " + (active ? "active" : "inactive"))
                rows.append("macOS build \(try await desktop.osBuild()) · saved \(configuration.osBuild)")
            }
        } catch { rows.append(String(describing: error)) }
        return (rows + ["", "Recent events (this launch)"] + history.reversed()).joined(separator: "\n")
    }

    private func publish() {
        if lastLoggedMessage != message {
            lastLoggedMessage = message
            record(message)
            if fault != nil || message.hasPrefix("Action failed") {
                log.error("Switching fault: \(self.message, privacy: .private)")
            } else {
                log.notice("\(self.message, privacy: .public)")
            }
        }
        update?(status())
    }
}
