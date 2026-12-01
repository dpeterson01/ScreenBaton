import Foundation

actor SwitchSession {
    private let desktop: any Desktop
    private let store: Store
    private let operations: DisplayOperations
    private var configuration: Configuration?
    private var policy = SwitchPolicy()
    private var busy = false
    private var polling = false
    private var sleeping = false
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
                guard try await desktop.osBuild() == configuration.osBuild else {
                    throw DeskError("macOS build changed. Automation is off; reconfigure after a manual compatibility test.")
                }
                policy.enable(configuration.automationEnabled, now: now)
                message = restored ? "Recovered previous display session" : "Observing switch"
            } else {
                message = "Choose Configure to select the shared display and USB switch"
            }
        } catch { fault = String(describing: error); message = "Needs attention: \(error)" }
        busy = false
        publish()
    }

    func configure(display: Screen, usb: USBDevice) async throws {
        try await pauseAndRestore()
        guard !display.builtin else { throw DeskError("Choose an external display.") }
        let value = try await Configuration(
            displayUUID: display.uuid, usb: usb, automationEnabled: false, osBuild: desktop.osBuild()
        )
        let lease = try await store.lock()
        defer { withExtendedLifetime(lease) {} }
        try store.save(value)
        configuration = value
        fault = nil
        message = "Configured; automation is off"
        publish()
    }

    func setAutomatic(_ enabled: Bool) async throws {
        guard var configuration else { throw DeskError("Configure the display and switch first.") }
        if enabled {
            guard fault == nil else { throw DeskError("Resolve the displayed fault or reconfigure before enabling.") }
            guard try await desktop.osBuild() == configuration.osBuild else {
                throw DeskError("macOS build changed; reconfigure and re-test first.")
            }
            guard try await operations.usbPresent(configuration) else {
                throw DeskError("Select this Mac with the hardware button before enabling automation.")
            }
        }
        configuration.automationEnabled = enabled
        policy.enable(enabled, now: now)
        let lease = try await store.lock()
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
            fault = nil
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

    func systemSleep(_ sleeping: Bool) {
        self.sleeping = sleeping
        policy.reset(now: now)
        message = sleeping ? "Sleeping; disconnect suppressed" : "Waking; observing before arming"
        publish()
    }

    func poll() async {
        guard let configuration, !sleeping, !polling else { return }
        polling = true
        defer { polling = false }
        do {
            if let stored = try store.configuration(), !stored.automationEnabled, policy.enabled {
                self.configuration = stored
                policy.enable(false, now: now)
            }
            let present = try await operations.usbPresent(configuration)
            policy.observe(present: present, now: now)
            guard !busy, fault == nil else { publish(); return }
            let owned = try store.ownership()
            if let owned {
                let screens = try await desktop.screens()
                guard !busy else { return }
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
                    ? "Automatic: this Mac selected" : "Observing; waiting for a stable selected switch"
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
                if case .disconnected = result { disconnectTimes.append(now) }
                busy = false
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
            fault: fault != nil, configured: configuration != nil
        )
    }

    private func publish() { update?(status()) }
}
