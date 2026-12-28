import Testing
@testable import ScreenBaton

private func device(_ name: String, serial: String? = nil, location: Int = 1) -> USBDevice {
    USBDevice(name: name, identity: USBIdentity(vendor: 1, product: 2, serial: serial, location: location))
}

private func cycle(_ detection: inout SwitchDetection, remaining: [USBDevice], returned: [USBDevice], at time: Double) {
    detection.observe(remaining, now: time)
    detection.observe(remaining, now: time + 2)
    detection.observe(returned, now: time + 4)
    detection.observe(returned, now: time + 6)
}

@Test func detectionRequiresTwoStableCyclesAndExcludesPermanentLAN() {
    let dock = device("Dock", serial: "dock")
    let lan = device("LAN", serial: "lan")
    var detection = SwitchDetection(devices: [dock, lan], now: 0)
    detection.observe([dock, lan], now: 100)
    #expect(detection.candidates.isEmpty)
    cycle(&detection, remaining: [lan], returned: [dock, lan], at: 101)
    #expect(detection.completedCycles == 1)
    #expect(detection.candidates.isEmpty)
    cycle(&detection, remaining: [lan], returned: [dock, lan], at: 110)
    #expect(detection.candidates == [dock])
    #expect(!detection.isAway)
}

@Test func detectionIgnoresBriefUSBGlitchesAndUnstableReturns() {
    let dock = device("Dock", serial: "dock")
    var detection = SwitchDetection(devices: [dock], now: 0)
    detection.observe([], now: 1)
    detection.observe([dock], now: 2)
    detection.observe([dock], now: 4)
    #expect(detection.completedCycles == 0)
    detection.observe([], now: 5)
    detection.observe([], now: 7)
    #expect(detection.isAway)
    detection.observe([dock], now: 8)
    detection.observe([], now: 9)
    #expect(detection.completedCycles == 0)
    detection.observe([dock], now: 10)
    detection.observe([dock], now: 12)
    #expect(detection.completedCycles == 1)
}

@Test func detectionKeepsMultipleCandidatesAndRequiresBothCyclesPerDevice() {
    let dock = device("Dock", serial: "dock")
    let hub = device("Hub", serial: "hub")
    let intermittent = device("One-cycle device", serial: "other")
    let all = [dock, hub, intermittent]
    var detection = SwitchDetection(devices: all, now: 0)
    cycle(&detection, remaining: [], returned: all, at: 1)
    cycle(&detection, remaining: [intermittent], returned: all, at: 10)
    #expect(detection.candidates == [dock, hub])
    detection.observe([hub, intermittent], now: 20)
    #expect(detection.candidates == [hub]) // Never recommend a currently absent device.
}

@Test func detectionUsesRuntimeIdentityRulesAndIgnoresNewDevices() {
    let serialDock = device("Dock", serial: "dock")
    let portBound = device("Port-bound", location: 2)
    let movedDock = device("Renamed", serial: "dock", location: 99)
    let movedPortBound = device("Port-bound", location: 3)
    let newcomer = device("New arrival", serial: "new")
    var detection = SwitchDetection(devices: [serialDock, portBound], now: 0)
    for time in [1.0, 10.0] {
        cycle(&detection, remaining: [], returned: [movedDock, movedPortBound, newcomer], at: time)
    }
    #expect(detection.candidates == [serialDock])
}

@Test func detectionRejectsDuplicateIdentitiesAtBaselineOrDuringCapture() {
    let dock = device("Dock", serial: "duplicate")
    let duplicate = device("Other dock", serial: "duplicate", location: 2)
    var baselineCollision = SwitchDetection(devices: [dock, duplicate], now: 0)
    var laterCollision = SwitchDetection(devices: [dock], now: 0)
    laterCollision.observe([dock, duplicate], now: 0.5)
    for time in [1.0, 10.0] {
        cycle(&baselineCollision, remaining: [], returned: [dock], at: time)
        cycle(&laterCollision, remaining: [], returned: [dock], at: time)
    }
    #expect(baselineCollision.candidates.isEmpty)
    #expect(laterCollision.candidates.isEmpty)
}

@Test func detectionRestartDiscardsPreviousEvidence() {
    let dock = device("Dock", serial: "dock")
    var detection = SwitchDetection(devices: [dock], now: 0)
    cycle(&detection, remaining: [], returned: [dock], at: 1)
    detection = SwitchDetection(devices: [dock], now: 10)
    cycle(&detection, remaining: [], returned: [dock], at: 11)
    #expect(detection.candidates.isEmpty)
    #expect(detection.completedCycles == 1)
    var empty = SwitchDetection(devices: [], now: 0)
    cycle(&empty, remaining: [], returned: [dock], at: 1)
    #expect(empty.candidates.isEmpty)
}

@Test func detectionWaitsForDockBehindFasterHub() {
    let hub = device("Hub", serial: "hub")
    let dock = device("Dock", serial: "dock")
    let all = [hub, dock]
    var detection = SwitchDetection(devices: all, now: 0)
    cycle(&detection, remaining: [], returned: all, at: 1)
    cycle(&detection, remaining: [], returned: [hub], at: 10)
    #expect(!detection.resultsReady(now: 16))
    detection.observe(all, now: 17)
    detection.observe(all, now: 19)
    #expect(detection.resultsReady(now: 19))
    #expect(detection.candidates == all)
}
