import Foundation

enum DisconnectResult: Equatable, Sendable { case disconnected, superseded }

struct DisplayOperations: Sendable {
    let desktop: any Desktop
    let store: Store

    func usbPresent(_ configuration: Configuration) async throws -> Bool {
        let matches = try await desktop.devices().filter {
            configuration.usb.identity.matches($0.identity)
        }
        guard matches.count <= 1 else {
            throw DeskError("Multiple USB devices match the switch. Automation is paused.")
        }
        return matches.count == 1
    }

    func disconnect(
        _ configuration: Configuration,
        permitted: @Sendable () async -> Bool = { true }
    ) async throws -> DisconnectResult {
        let lease = try await store.lock()
        defer { withExtendedLifetime(lease) {} }
        guard try store.ownership() == nil else {
            throw DeskError("An unresolved recovery record already exists.")
        }
        guard try await desktop.osBuild() == configuration.osBuild else {
            throw DeskError("macOS changed. Reconfigure and re-test before enabling automation.")
        }
        let screens = try await desktop.screens()
        let matches = screens.filter { $0.uuid == configuration.displayUUID }
        guard matches.count == 1, let target = matches.first, !target.builtin, target.active,
              !screens.contains(where: \.mirrored),
              screens.contains(where: { $0.builtin && $0.active && $0.width > 0 && $0.height > 0 }),
              try await desktop.lidOpen() else {
            throw DeskError("Disconnect refused: the selected external and an open, usable built-in display are required; mirroring is unsupported.")
        }
        let scope = try await desktop.scope()
        guard try await !usbPresent(configuration) else { return .superseded }
        guard await permitted() else { return .superseded }
        let ownership = Ownership(
            displayUUID: target.uuid, runtimeID: target.id, scope: scope,
            layout: screens, phase: .disabling
        )
        try store.save(ownership)
        try await desktop.setEnabled(id: target.id, enabled: false)
        try await verify(enabled: false, uuid: target.uuid)
        var completed = ownership
        completed.phase = .disabled
        try store.save(completed)
        return .disconnected
    }

    @discardableResult
    func restore(pauseAutomation: Bool = false) async throws -> Bool {
        let lease = try await store.lock()
        defer { withExtendedLifetime(lease) {} }
        if pauseAutomation, var configuration = try store.configuration() {
            configuration.automationEnabled = false
            try store.save(configuration)
        }
        guard var ownership = try store.ownership() else { return false }
        let online = try await desktop.screens()
        let matches = online.filter { $0.uuid == ownership.displayUUID }
        guard matches.count <= 1 else { throw DeskError("Ambiguous display UUID; recovery refused.") }
        let scope = try await desktop.scope()
        if matches.count == 1, scope != ownership.scope {
            try store.clearOwnership()
            return true
        }
        let id: UInt32
        if let current = matches.first {
            guard !current.builtin else { throw DeskError("Recovery target is unexpectedly built-in.") }
            id = current.id
        } else {
            id = try await ownership.cachedRecoveryID(
                currentScope: scope, online: online, knownIDs: desktop.knownIDs()
            )
        }
        ownership.phase = .restoring
        try store.save(ownership)
        if matches.first?.active != true {
            try await desktop.setEnabled(id: id, enabled: true)
        }
        try await verify(enabled: true, uuid: ownership.displayUUID)
        try await desktop.setLayout(ownership.layout)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        repeat {
            let actual = try await desktop.screens()
            let restored = ownership.layout.allSatisfy { saved in
                actual.contains {
                    $0.uuid == saved.uuid && $0.active && $0.x == saved.x && $0.y == saved.y
                        && $0.main == saved.main && $0.width == saved.width && $0.height == saved.height
                }
            }
            if restored {
                try store.clearOwnership()
                return true
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw DeskError("Display is back, but its original arrangement, primary selection, or dimensions did not restore. Recovery record retained.")
    }

    private func verify(enabled: Bool, uuid: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        repeat {
            let matches = try await desktop.screens().filter { $0.uuid == uuid }
            if enabled, matches.count == 1, let target = matches.first,
               target.active, target.width > 0, target.height > 0 { return }
            if !enabled, matches.isEmpty { return }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw DeskError("Display \(enabled ? "restore" : "disconnect") did not verify; automatic control stopped.")
    }
}
