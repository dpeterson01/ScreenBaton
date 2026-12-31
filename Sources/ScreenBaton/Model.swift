import Foundation

struct DeskError: Error, LocalizedError, CustomStringConvertible, Sendable {
    let description: String
    var errorDescription: String? { description }
    init(_ message: String) { description = message }
}

struct RecoveryScope: Codable, Equatable, Sendable {
    let boot: String
    let login: String
}

struct Screen: Codable, Equatable, Sendable {
    let id: UInt32
    let uuid: String
    let builtin: Bool
    let active: Bool
    let main: Bool
    let mirrored: Bool
    let x: Int32
    let y: Int32
    let width: Int
    let height: Int

    var label: String { "\(builtin ? "Built-in" : "External") \(width)x\(height)" }
}

struct USBIdentity: Codable, Equatable, Sendable {
    let vendor: Int
    let product: Int
    let serial: String?
    let location: Int

    func matches(_ other: USBIdentity) -> Bool {
        guard vendor == other.vendor, product == other.product else { return false }
        if let serial { return serial == other.serial }
        return location == other.location
    }
}

struct USBDevice: Codable, Equatable, Sendable {
    let name: String
    let identity: USBIdentity
}

struct Configuration: Codable, Sendable {
    let displayUUID: String
    let usb: USBDevice
    var automationEnabled: Bool
    var osBuild: String
    var additionalUSB: [USBDevice]? = nil
    var switches: [USBDevice] { [usb] + (additionalUSB ?? []) }

    func presence(in devices: [USBDevice]) throws -> [Bool] {
        var used = Set<Int>()
        return try switches.map { saved in
            let matches = devices.indices.filter { saved.identity.matches(devices[$0].identity) }
            guard matches.count <= 1 else { throw DeskError("Ambiguous USB identity. Check setup.") }
            guard let index = matches.first else { return false }
            guard used.insert(index).inserted else { throw DeskError("Overlapping USB identities. Check setup.") }
            return true
        }
    }
}

enum JournalPhase: String, Codable, Sendable {
    case disabling, disabled, restoring
}

struct Ownership: Codable, Sendable {
    let displayUUID: String
    let runtimeID: UInt32
    let scope: RecoveryScope
    let layout: [Screen]
    var phase: JournalPhase

    func cachedRecoveryID(
        currentScope: RecoveryScope, online: [Screen], knownIDs: [UInt32]
    ) throws -> UInt32 {
        guard scope == currentScope else {
            throw DeskError("Recovery belongs to a different boot/login session. No cached ID was used.")
        }
        guard !online.contains(where: { $0.id == runtimeID }),
              knownIDs.contains(runtimeID),
              layout.contains(where: { $0.id == runtimeID && $0.uuid == displayUUID && !$0.builtin }) else {
            throw DeskError("Recorded display ID is missing or has a conflicting identity. Recovery stopped.")
        }
        return runtimeID
    }
}

enum Decision: Equatable, Sendable {
    case none, disconnect, restore
}

struct SwitchPolicy: Sendable {
    private(set) var enabled = false
    private(set) var armed = false
    private(set) var present: Bool?
    private(set) var generation = 0
    private var changedAt: TimeInterval = 0
    private var inhibitUntil: TimeInterval = 0
    let settle: TimeInterval

    init(settle: TimeInterval = 1.5) { self.settle = settle }

    mutating func enable(_ value: Bool, now: TimeInterval) {
        enabled = value
        reset(now: now)
    }

    mutating func reset(now: TimeInterval) {
        armed = false
        present = nil
        changedAt = now
        inhibitUntil = now + 3
        generation += 1
    }

    mutating func observe(present value: Bool, now: TimeInterval) {
        if present != value {
            present = value
            changedAt = now
            generation += 1
        }
    }

    mutating func decision(now: TimeInterval, owned: Bool) -> Decision {
        if !enabled { return owned ? .restore : .none }
        guard let present, now - changedAt >= settle else { return .none }
        if present {
            if now >= inhibitUntil { armed = true }
            return owned ? .restore : .none
        }
        guard now >= inhibitUntil, armed else { return .none }
        return owned ? .none : .disconnect
    }
}

protocol Desktop: Sendable {
    func screens() async throws -> [Screen]
    func devices() async throws -> [USBDevice]
    func scope() async throws -> RecoveryScope
    func osBuild() async throws -> String
    func lidOpen() async throws -> Bool
    func knownIDs() async throws -> [UInt32]
    func setEnabled(id: UInt32, enabled: Bool) async throws
    func setLayout(_ screens: [Screen]) async throws
}

struct SessionStatus: Sendable {
    enum Indicator: CaseIterable, Sendable {
        case unconfigured, paused, offline, waiting, automatic, working, fault
    }

    let message: String
    let enabled: Bool
    let armed: Bool
    let busy: Bool
    let fault: Bool
    let configured: Bool

    var offline = false

    var indicator: Indicator {
        if fault { return .fault }
        if busy { return .working }
        if !configured { return .unconfigured }
        if !enabled { return .paused }
        if offline { return .offline }
        return armed ? .automatic : .waiting
    }
}
