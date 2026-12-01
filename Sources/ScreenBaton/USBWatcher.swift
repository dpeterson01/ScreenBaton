import Foundation
import IOKit

@MainActor
final class USBWatcher {
    private var port: IONotificationPortRef?
    private var arrivals: io_iterator_t = 0
    private var removals: io_iterator_t = 0
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }

    func start() throws {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            throw DeskError("Cannot create USB notification port.")
        }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else {
                NSLog("ScreenBaton: USB notification has no observer context")
                return
            }
            let watcher = Unmanaged<USBWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                watcher.drain(iterator)
                watcher.changed()
            }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let arrivalResult = IOServiceAddMatchingNotification(
            port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"),
            callback, context, &arrivals
        )
        guard arrivalResult == KERN_SUCCESS else {
            stop()
            throw DeskError("Cannot observe USB arrivals: \(arrivalResult)")
        }
        drain(arrivals)
        let removalResult = IOServiceAddMatchingNotification(
            port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"),
            callback, context, &removals
        )
        guard removalResult == KERN_SUCCESS else {
            stop()
            throw DeskError("Cannot observe USB removals: \(removalResult)")
        }
        drain(removals)
    }

    private func drain(_ iterator: io_iterator_t) {
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { return }
            IOObjectRelease(entry)
        }
    }

    func stop() {
        if let port { IONotificationPortSetDispatchQueue(port, nil) }
        if arrivals != 0 { IOObjectRelease(arrivals); arrivals = 0 }
        if removals != 0 { IOObjectRelease(removals); removals = 0 }
        if let port { IONotificationPortDestroy(port); self.port = nil }
    }
}
