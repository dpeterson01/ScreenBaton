import Foundation

/// Observes USB presence only. It cannot change displays or save configuration.
struct SwitchDetection {
    private struct Track {
        let device: USBDevice
        var observed = true
        var changedAt: TimeInterval
        var stable = true
        var cycles = 0
        var ambiguous = false
    }

    private var firstQualifiedAt: TimeInterval?
    private var tracks: [Track]
    let settle: TimeInterval

    init(devices: [USBDevice], now: TimeInterval, settle: TimeInterval = 1.5) {
        self.settle = settle
        tracks = devices.map { device in
            Track(device: device, changedAt: now,
                  ambiguous: devices.filter { device.identity.matches($0.identity) }.count != 1)
        }
    }

    mutating func observe(_ devices: [USBDevice], now: TimeInterval) {
        for index in tracks.indices {
            let matches = devices.filter { tracks[index].device.identity.matches($0.identity) }
            // A duplicate serial cannot identify a unique device, even if it later disappears.
            if matches.count > 1 { tracks[index].ambiguous = true }
            let present = matches.count == 1
            if present != tracks[index].observed {
                tracks[index].observed = present
                tracks[index].changedAt = now
            }
            guard now - tracks[index].changedAt >= settle,
                  present != tracks[index].stable else { continue }
            tracks[index].stable = present
            if present { tracks[index].cycles += 1 }
        }
        if candidates.isEmpty {
            firstQualifiedAt = nil
        } else if firstQualifiedAt == nil {
            firstQualifiedAt = now
        }
    }

    // Downstream devices can enumerate several seconds after their parent hub.
    func resultsReady(now: TimeInterval) -> Bool {
        guard let firstQualifiedAt else { return false }
        return now - firstQualifiedAt >= 3
    }

    var candidates: [USBDevice] {
        tracks.filter { !$0.ambiguous && $0.cycles >= 2 && $0.stable && $0.observed }
            .map(\.device)
    }

    var completedCycles: Int {
        tracks.filter { !$0.ambiguous }.map(\.cycles).max() ?? 0
    }

    var isAway: Bool {
        tracks.contains { !$0.ambiguous && !$0.stable }
    }
}
