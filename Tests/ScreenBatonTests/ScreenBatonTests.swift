import Testing
import AppKit
import Foundation
@testable import ScreenBaton

@Test func menuBarIndicatorDistinguishesArmingPauseAndFaults() {
    let cases: [(enabled: Bool, armed: Bool, busy: Bool, fault: Bool, configured: Bool,
                 indicator: SessionStatus.Indicator)] = [
        (false, false, false, false, false, .unconfigured),
        (false, false, false, false, true, .paused),
        (true, false, false, false, true, .waiting),
        (true, true, false, false, true, .automatic),
        (false, true, false, false, true, .paused),
        (true, true, true, false, true, .working),
        (false, false, true, false, false, .working),
        (true, true, true, true, true, .fault),
        (false, false, false, true, false, .fault),
    ]
    for entry in cases {
        let status = SessionStatus(
            message: "Test", enabled: entry.enabled, armed: entry.armed,
            busy: entry.busy, fault: entry.fault, configured: entry.configured
        )
        #expect(status.indicator == entry.indicator)
    }
}

@MainActor
@Test func menuBarIconsRenderInBothAppearancesAndKeepTheCheckGreen() throws {
    let images = try SessionStatus.Indicator.allCases.map { ($0, try MenuBarIcon.image(for: $0)) }
    for name in [NSAppearance.Name.aqua, .darkAqua] {
        let appearance = try #require(NSAppearance(named: name))
        for (indicator, image) in images {
            let rendered = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 25, pixelsHigh: 18,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rendered))
            appearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
            }
            var hasVisiblePixels = false
            var hasGreenPixels = false
            var hasContrastingOutline = false
            for y in 0..<rendered.pixelsHigh {
                for x in 0..<rendered.pixelsWide {
                    let color = try #require(rendered.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    guard color.alphaComponent > 0.8 else { continue }
                    hasVisiblePixels = true
                    if x < rendered.pixelsWide * 15 / 25 {
                        let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                        let contrasts = name == .darkAqua ? brightness > 0.65 : brightness < 0.35
                        hasContrastingOutline = hasContrastingOutline || contrasts
                    }
                    if color.greenComponent > color.redComponent * 1.3,
                       color.greenComponent > color.blueComponent * 1.3 {
                        hasGreenPixels = true
                    }
                }
            }
            #expect(hasVisiblePixels)
            #expect(hasContrastingOutline)
            #expect(hasGreenPixels == (indicator == .automatic))
        }
    }
}

@Test func absenceAtStartupAndWakeNeverArms() {
    var policy = SwitchPolicy()
    policy.enable(true, now: 0)
    policy.observe(present: false, now: 0)
    #expect(policy.decision(now: 100, owned: false) == .none)
    policy.observe(present: true, now: 101)
    #expect(policy.decision(now: 104, owned: false) == .none)
    #expect(policy.armed)
    policy.reset(now: 110)
    policy.observe(present: false, now: 111)
    #expect(policy.decision(now: 120, owned: false) == .none)
}

@Test func normalCycleAndShortUSBGlitch() {
    var policy = SwitchPolicy()
    policy.enable(true, now: 0)
    policy.observe(present: true, now: 0)
    #expect(policy.decision(now: 4, owned: false) == .none)
    policy.observe(present: false, now: 5)
    #expect(policy.decision(now: 6, owned: false) == .none)
    policy.observe(present: true, now: 6)
    #expect(policy.decision(now: 8, owned: false) == .none)
    policy.observe(present: false, now: 10)
    #expect(policy.decision(now: 12, owned: false) == .disconnect)
    #expect(policy.decision(now: 10000, owned: true) == .none)
    policy.observe(present: true, now: 10001)
    #expect(policy.decision(now: 10003, owned: true) == .restore)
}

@Test func pauseRestoresAndInvalidatesPendingGeneration() {
    var policy = SwitchPolicy()
    policy.enable(true, now: 0)
    policy.observe(present: true, now: 0)
    _ = policy.decision(now: 4, owned: false)
    policy.observe(present: false, now: 5)
    let generation = policy.generation
    policy.enable(false, now: 6)
    #expect(policy.generation != generation)
    #expect(policy.decision(now: 7, owned: true) == .restore)
    #expect(policy.decision(now: 100, owned: false) == .none)
}

private let testScope = RecoveryScope(boot: "boot-A", login: "login-A")
private let switchDevice = USBDevice(
    name: "Test switch",
    identity: USBIdentity(vendor: 1, product: 2, serial: "switch-A", location: 10)
)
private let builtin = Screen(
    id: 1, uuid: "builtin", builtin: true, active: true, main: false, mirrored: false,
    x: 3440, y: 333, width: 1512, height: 982
)
private let external = Screen(
    id: 3, uuid: "external", builtin: false, active: true, main: true, mirrored: false,
    x: 0, y: 0, width: 3440, height: 1440
)
private let configuration = Configuration(
    displayUUID: external.uuid, usb: switchDevice, automationEnabled: true, osBuild: "test-OS"
)

private struct TemporaryStore {
    let store: Store
    init() throws {
        store = Store(root: FileManager.default.temporaryDirectory.appendingPathComponent("ScreenBatonTests-\(UUID())"))
        try store.prepare()
    }
    func cleanup() {
        do { try FileManager.default.removeItem(at: store.root) }
        catch { Issue.record("Could not clean test directory: \(error)") }
    }
}

private actor FakeDesktop: Desktop {
    var online = [external, builtin]
    var currentScope = testScope
    var usb: [USBDevice] = []
    var open = true
    var failAfterDisable = false
    var changes: [Bool] = []
    var storeToCheck: Store?

    func screens() -> [Screen] { online }
    func devices() -> [USBDevice] { usb }
    func scope() -> RecoveryScope { currentScope }
    func osBuild() -> String { "test-OS" }
    func lidOpen() -> Bool { open }
    func knownIDs() -> [UInt32] { [1, 3] }
    func setLayout(_ screens: [Screen]) { online = screens }
    func setEnabled(id: UInt32, enabled: Bool) throws {
        #expect(id == 3)
        if let storeToCheck { #expect(try storeToCheck.ownership() != nil) }
        changes.append(enabled)
        online = enabled ? [external, builtin] : [builtin]
        if !enabled && failAfterDisable { throw DeskError("Injected failure after OS side effect") }
    }
    func setup(
        online: [Screen]? = nil, scope: RecoveryScope? = nil, usb: [USBDevice]? = nil,
        open: Bool? = nil, failAfterDisable: Bool = false, store: Store? = nil
    ) {
        if let online { self.online = online }
        if let scope { currentScope = scope }
        if let usb { self.usb = usb }
        if let open { self.open = open }
        self.failAfterDisable = failAfterDisable
        storeToCheck = store
    }
}

@Test func startupNeedsSetupUntilConfigurationIsSaved() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    #expect(await session.currentStatus().indicator == .unconfigured)
    await desktop.setup(usb: [switchDevice])
    try await session.configure(display: external, usb: switchDevice)
    #expect(await session.currentStatus().enabled)
    try await session.suspendAndRestore()
    let reopened = SwitchSession(desktop: desktop, store: temp.store)
    await reopened.start { _ in }
    #expect(await reopened.currentStatus().indicator == .waiting)
    #expect(try temp.store.configuration()?.automationEnabled == true)
    #expect(await desktop.changes.isEmpty)
}

@Test func startupRecoveryFaultIsNotMistakenForFirstLaunch() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    _ = try await DisplayOperations(desktop: desktop, store: temp.store).disconnect(configuration)
    await desktop.setup(scope: RecoveryScope(boot: "boot-B", login: "login-A"))
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    #expect(await session.currentStatus().indicator == .fault)
    #expect(try temp.store.ownership() != nil)
    #expect(await desktop.changes == [false])
}

@Test func journalPrecedesDisableAndFreshProcessCanRestore() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    await desktop.setup(store: temp.store)
    let operations = DisplayOperations(desktop: desktop, store: temp.store)
    #expect(try await operations.disconnect(configuration) == .disconnected)
    #expect(try temp.store.ownership()?.phase == .disabled)
    let freshOperations = DisplayOperations(desktop: desktop, store: temp.store)
    #expect(try await freshOperations.restore())
    #expect(try temp.store.ownership() == nil)
    #expect(await desktop.changes == [false, true])
}

@Test func crashAfterDisplayChangeRetainsRecoverableIntent() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    await desktop.setup(failAfterDisable: true, store: temp.store)
    let operations = DisplayOperations(desktop: desktop, store: temp.store)
    await #expect(throws: DeskError.self) { try await operations.disconnect(configuration) }
    #expect(try temp.store.ownership()?.phase == .disabling)
    #expect(try await DisplayOperations(desktop: desktop, store: temp.store).restore())
    #expect(try temp.store.ownership() == nil)
}

@Test func foreignSessionCannotReplayCachedID() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    let operations = DisplayOperations(desktop: desktop, store: temp.store)
    _ = try await operations.disconnect(configuration)
    await desktop.setup(scope: RecoveryScope(boot: "boot-B", login: "login-A"))
    await #expect(throws: DeskError.self) { try await operations.restore() }
    #expect(await desktop.changes == [false])
    #expect(try temp.store.ownership() != nil)
}

@Test func cachedIDCollisionIsRejected() throws {
    let ownership = Ownership(
        displayUUID: external.uuid, runtimeID: external.id,
        scope: testScope, layout: [external, builtin], phase: .disabled
    )
    let other = Screen(
        id: 3, uuid: "different-display", builtin: false, active: true, main: true,
        mirrored: false, x: 0, y: 0, width: 1920, height: 1080
    )
    #expect(throws: DeskError.self) {
        try ownership.cachedRecoveryID(currentScope: testScope, online: [other, builtin], knownIDs: [1, 3])
    }
}

@Test func closedLidRefusesWithoutClaimingDisplay() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    await desktop.setup(open: false)
    await #expect(throws: DeskError.self) {
        try await DisplayOperations(desktop: desktop, store: temp.store).disconnect(configuration)
    }
    #expect(await desktop.changes.isEmpty)
    #expect(try temp.store.ownership() == nil)
}

@Test func switchReturnOrCancelledPermissionPreventsDisable() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    let operations = DisplayOperations(desktop: desktop, store: temp.store)
    await desktop.setup(usb: [switchDevice])
    #expect(try await operations.disconnect(configuration) == .superseded)
    await desktop.setup(usb: [])
    #expect(try await operations.disconnect(configuration, permitted: { false }) == .superseded)
    #expect(await desktop.changes.isEmpty)
    #expect(try temp.store.ownership() == nil)
}

@Test func manualRestorePausesPersistedAutomation() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    try temp.store.save(configuration)
    let desktop = FakeDesktop()
    let operations = DisplayOperations(desktop: desktop, store: temp.store)
    _ = try await operations.disconnect(configuration)
    #expect(try await operations.restore(pauseAutomation: true))
    #expect(try temp.store.configuration()?.automationEnabled == false)
}

@Test func serialIdentitySurvivesPortChangeButFallbackDoesNot() {
    let moved = USBIdentity(vendor: 1, product: 2, serial: "switch-A", location: 99)
    #expect(switchDevice.identity.matches(moved))
    let portBound = USBIdentity(vendor: 1, product: 2, serial: nil, location: 10)
    #expect(!portBound.matches(moved))
    #expect(!switchDevice.identity.matches(USBIdentity(vendor: 1, product: 2, serial: "another", location: 10)))
}

@MainActor
@Test func setupCancellationStopsDetectionWithoutChangingDisplaysOrSettings() async throws {
    _ = NSApplication.shared
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    try temp.store.save(configuration)
    let desktop = FakeDesktop()
    await desktop.setup(usb: [switchDevice])
    let setup = SetupController(
        desktop: desktop, screens: [external], devices: [switchDevice], saved: configuration
    )
    let window = try #require(setup.window)
    let content = try #require(window.contentView)
    func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
    let views = descendants(content)
    let detect = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == "Detect switch…" })
    detect.performClick(nil)
    await Task.yield()
    #expect(setup.windowShouldClose(window) == false)
    await Task.yield()
    #expect(!window.isVisible)
    #expect(await desktop.changes.isEmpty)
    #expect(try temp.store.configuration()?.automationEnabled == true)
    #expect(try temp.store.ownership() == nil)
}

@MainActor
@Test func setupHasNoImplicitUSBSelectionAndFitsItsWindow() throws {
    _ = NSApplication.shared
    let setup = SetupController(
        desktop: FakeDesktop(), screens: [external], devices: [switchDevice], saved: nil
    )
    let content = try #require(setup.window?.contentView)
    content.layoutSubtreeIfNeeded()
    let stack = try #require(content.subviews.first as? NSStackView)
    let save = try #require(stack.arrangedSubviews.last as? NSStackView)
        .arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Save" }
    #expect(save?.isEnabled == false)
    #expect(stack.frame.minX >= 0)
    #expect(stack.frame.maxX <= content.bounds.width)
    #expect(stack.frame.minY >= 0)
    #expect(stack.frame.maxY <= content.bounds.height)
}

@Test func temporaryPauseResumesUnlessExplicitlyPaused() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    try temp.store.save(configuration)
    let desktop = FakeDesktop()
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    try await session.suspendAndRestore()
    #expect(!(await session.currentStatus().enabled))
    #expect(try temp.store.configuration()?.automationEnabled == true)
    await session.resumeAfterSetup()
    #expect(await session.currentStatus().indicator == .waiting)
    try await session.suspendAndRestore()
    try await DisplayOperations(desktop: desktop, store: temp.store).restore(pauseAutomation: true)
    await session.resumeAfterSetup()
    #expect(await session.currentStatus().indicator == .paused)
    #expect(try temp.store.configuration()?.usb == switchDevice)
    #expect(await desktop.changes.isEmpty)
}

@Test func explicitPauseSurvivesQuitAndRelaunch() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    try temp.store.save(configuration)
    let desktop = FakeDesktop()
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    try await session.pauseAndRestore()
    try await session.suspendAndRestore()
    let reopened = SwitchSession(desktop: desktop, store: temp.store)
    await reopened.start { _ in }
    #expect(await reopened.currentStatus().indicator == .paused)
    #expect(try temp.store.configuration()?.displayUUID == external.uuid)
}

@Test func groupedUSBOnlyDisconnectsAfterAllLeave() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    let hub = USBDevice(name: "Hub", identity: USBIdentity(vendor: 2, product: 3, serial: nil, location: 11))
    var group = configuration
    group.additionalUSB = [hub]
    try temp.store.save(group)
    let saved = try #require(try temp.store.configuration())
    let ops = DisplayOperations(desktop: desktop, store: temp.store)
    for single in [hub, switchDevice] {
        await desktop.setup(usb: [single])
        #expect(try await ops.usbPresent(saved))
        #expect(try await ops.disconnect(saved) == .superseded)
    }
    await desktop.setup(usb: [])
    #expect(try await !ops.usbPresent(saved))
    #expect(await desktop.changes.isEmpty)
    #expect(throws: DeskError.self) { try saved.presence(in: [hub, hub]) }
}

@Test func updatedOSWaitsForHardwareAndPreservesPreferences() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    var old = configuration
    old.osBuild = "older"
    old.automationEnabled = false
    try temp.store.save(old)
    let desktop = FakeDesktop()
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    #expect(await session.currentStatus().fault)
    #expect(try temp.store.configuration()?.osBuild == "older")
    await desktop.setup(usb: [switchDevice])
    try await session.retryValidation()
    #expect(try temp.store.configuration()?.osBuild == "test-OS")
    #expect(await session.currentStatus().indicator == .paused)
    let report = await session.diagnostics()
    #expect(report.contains("Test switch — connected"))
    #expect(report.contains("validated after macOS update"))
    #expect(!report.contains("switch-A"))
    #expect(await desktop.changes.isEmpty)
}

@Test func updatesRequireANewerStableReleaseWithFeed() throws {
    let release = PublishedRelease(tag_name: "v0.10.0", draft: false, prerelease: false, assets: [.init(name: "appcast.xml")])
    #expect(try release.upgrade(from: "0.9.9") == "0.10.0")
    #expect(try release.upgrade(from: "0.10.0") == nil)
    #expect(try release.upgrade(from: "1.0.0") == nil)
    #expect(PublishedRelease.components("v1.0.0-beta") == nil)
    let incomplete = PublishedRelease(tag_name: "v1.0.0", draft: false, prerelease: false, assets: [])
    #expect(throws: DeskError.self) { try incomplete.upgrade(from: "0.2.0") }
}

@Test func unplugDisarmsAndReconnectRequiresFreshUSBPresence() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    try temp.store.save(configuration)
    let desktop = FakeDesktop()
    await desktop.setup(usb: [switchDevice])
    let session = SwitchSession(desktop: desktop, store: temp.store)
    await session.start { _ in }
    await session.poll()
    try await Task.sleep(for: .milliseconds(3100))
    await session.poll()
    #expect(await session.currentStatus().armed)
    await desktop.setup(online: [builtin], usb: [])
    await session.poll()
    #expect(await session.currentStatus().indicator == .offline)
    #expect(!(await session.currentStatus().armed))
    #expect(try temp.store.configuration()?.automationEnabled == true)
    let reopened = SwitchSession(desktop: desktop, store: temp.store)
    await reopened.start { _ in }
    await reopened.poll()
    #expect(await reopened.currentStatus().indicator == .offline)
    await desktop.setup(online: [builtin, external])
    await session.poll()
    #expect(await session.currentStatus().indicator == .waiting)
    await desktop.setup(usb: [switchDevice])
    await session.poll()
    try await Task.sleep(for: .milliseconds(3100))
    await session.poll()
    #expect(await session.currentStatus().indicator == .automatic)
    #expect(await desktop.changes.isEmpty)
    #expect(try temp.store.ownership() == nil)
}

@Test func displayGoneAtDisconnectDoesNotCreateRecoveryIntent() async throws {
    let temp = try TemporaryStore()
    defer { temp.cleanup() }
    let desktop = FakeDesktop()
    await desktop.setup(online: [builtin])
    let result = try await DisplayOperations(desktop: desktop, store: temp.store).disconnect(configuration)
    #expect(result == .offline)
    #expect(try temp.store.ownership() == nil)
    #expect(await desktop.changes.isEmpty)
}
