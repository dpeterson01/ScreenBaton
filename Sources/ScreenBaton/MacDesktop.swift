import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit

actor MacDesktop: Desktop {
    private typealias Enable = @convention(c) (CGDisplayConfigRef?, UInt32, Bool) -> CGError
    private typealias Known = @convention(c) (
        UInt32, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?
    ) -> CGError

    private func checked(_ result: CGError, _ operation: String) throws {
        guard result == .success else {
            throw DeskError("\(operation) failed (CGError \(result.rawValue)).")
        }
    }

    private func symbol(_ name: String) throws -> UnsafeMutableRawPointer {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {
            throw DeskError("Unsupported macOS: private function \(name) is unavailable.")
        }
        return pointer
    }

    func screens() throws -> [Screen] {
        var ids = [UInt32](repeating: 0, count: 64)
        var count: UInt32 = 0
        try checked(CGGetOnlineDisplayList(64, &ids, &count), "Read displays")
        guard count < 64 else { throw DeskError("Display enumeration may be truncated.") }
        return try ids.prefix(Int(count)).map { id in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
                throw DeskError("Online display \(id) has no stable identity.")
            }
            let bounds = CGDisplayBounds(id)
            return Screen(
                id: id, uuid: CFUUIDCreateString(nil, uuid) as String,
                builtin: CGDisplayIsBuiltin(id) != 0, active: CGDisplayIsActive(id) != 0,
                main: CGDisplayIsMain(id) != 0,
                mirrored: CGDisplayIsInMirrorSet(id) != 0,
                x: Int32(bounds.origin.x), y: Int32(bounds.origin.y),
                width: Int(bounds.width), height: Int(bounds.height)
            )
        }
    }

    func knownIDs() throws -> [UInt32] {
        _ = try screens()
        _ = try symbol("CGSConfigureDisplayEnabled")
        let list = unsafeBitCast(try symbol("CGSGetDisplayList"), to: Known.self)
        var ids = [UInt32](repeating: 0, count: 64)
        var count: UInt32 = 0
        try checked(list(64, &ids, &count), "Read disabled-display registry")
        guard count < 64 else { throw DeskError("Known display enumeration may be truncated.") }
        return Array(ids.prefix(Int(count)))
    }

    func scope() throws -> RecoveryScope {
        _ = try screens()
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let login = session["CGSSessionUniqueSessionUUID"] as? String, !login.isEmpty else {
            throw DeskError("Cannot identify the current login session; recovery is unsafe.")
        }
        return RecoveryScope(boot: try sysctlString("kern.bootsessionuuid"), login: login)
    }

    func osBuild() throws -> String { try sysctlString("kern.osversion") }

    private func sysctlString(_ key: String) throws -> String {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else {
            throw DeskError("Cannot read \(key).")
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0,
              let value = String(bytes: buffer.prefix(while: { $0 != 0 }), encoding: .utf8),
              !value.isEmpty else { throw DeskError("Invalid system value for \(key).") }
        return value
    }

    func lidOpen() throws -> Bool {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard entry != 0 else { throw DeskError("Cannot observe the MacBook lid.") }
        defer { IOObjectRelease(entry) }
        guard let closed = IORegistryEntryCreateCFProperty(
            entry, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? Bool else {
            throw DeskError("Lid state unknown; automatic disconnect is unavailable.")
        }
        return !closed
    }

    func devices() throws -> [USBDevice] {
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator
        )
        guard result == KERN_SUCCESS else { throw DeskError("Cannot enumerate USB devices: \(result)") }
        defer { IOObjectRelease(iterator) }
        var values: [USBDevice] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            func property(_ key: String) -> CFTypeRef? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }
            guard let vendor = property("idVendor") as? Int,
                  let product = property("idProduct") as? Int,
                  let location = property("locationID") as? Int else {
                throw DeskError("USB device \(entry) has incomplete identity fields.")
            }
            let name = property("USB Product Name") as? String ?? "USB \(vendor):\(product)"
            let rawSerial = property("USB Serial Number") as? String
            let serial = rawSerial.flatMap { $0.isEmpty ? nil : $0 }
            values.append(USBDevice(
                name: name,
                identity: USBIdentity(vendor: vendor, product: product, serial: serial, location: location)
            ))
        }
        return values.sorted { $0.name < $1.name }
    }

    func setEnabled(id: UInt32, enabled: Bool) throws {
        let change = unsafeBitCast(try symbol("CGSConfigureDisplayEnabled"), to: Enable.self)
        var config: CGDisplayConfigRef?
        try checked(CGBeginDisplayConfiguration(&config), "Begin display change")
        do {
            try checked(change(config, id, enabled), "Set display enabled=\(enabled)")
        } catch {
            let result = CGCancelDisplayConfiguration(config)
            if result != .success { NSLog("ScreenBaton: cancel failed: %d", result.rawValue) }
            throw error
        }
        try checked(CGCompleteDisplayConfiguration(config, .forSession), "Apply display change")
    }

    func setLayout(_ saved: [Screen]) throws {
        let current = try screens()
        var resolved: [(UInt32, Screen)] = []
        for screen in saved {
            let matches = current.filter { $0.uuid == screen.uuid }
            guard matches.count == 1, let actual = matches.first else {
                throw DeskError("Display is back, but a saved layout target is unavailable.")
            }
            resolved.append((actual.id, screen))
        }
        var config: CGDisplayConfigRef?
        try checked(CGBeginDisplayConfiguration(&config), "Begin layout restore")
        do {
            for (id, screen) in resolved {
                try checked(CGConfigureDisplayOrigin(config, id, screen.x, screen.y), "Restore display position")
            }
        } catch {
            let result = CGCancelDisplayConfiguration(config)
            if result != .success { NSLog("ScreenBaton: cancel layout failed: %d", result.rawValue) }
            throw error
        }
        try checked(CGCompleteDisplayConfiguration(config, .forSession), "Apply display layout")
    }
}
