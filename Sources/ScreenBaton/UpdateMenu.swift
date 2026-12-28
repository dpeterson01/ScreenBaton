import AppKit
#if canImport(Sparkle)
import Sparkle
#endif

struct PublishedRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    struct Asset: Decodable { let name: String }
    let assets: [Asset]

    static func components(_ tag: String) -> [Int]? {
        let raw = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let numbers = raw.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == raw else { return nil }
        return numbers
    }

    func upgrade(from installed: String) throws -> String? {
        guard !draft, !prerelease, let remote = Self.components(tag_name),
              let local = Self.components(installed) else { throw DeskError("Invalid release version") }
        guard local.lexicographicallyPrecedes(remote) else { return nil }
        guard assets.contains(where: { $0.name == "appcast.xml" }) else {
            throw DeskError("Missing update feed")
        }
        return remote.map(String.init).joined(separator: ".")
    }
}

@MainActor
final class UpdateMenu: NSObject {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    private let row = NSMenuItem()
    private let manual = NSMenuItem(title: "Check for Updates…", action: #selector(check), keyEquivalent: "")
    private let install = NSMenuItem(title: "Install Update…", action: #selector(applyUpdate), keyEquivalent: "")
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    #if canImport(Sparkle)
    private lazy var updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    func attach(to menu: NSMenu) {
        menu.addItem(.separator())
        row.isEnabled = false
        manual.target = self
        install.target = self
        for item in [row, manual, install] { menu.addItem(item) }
        display()
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        let last = defaults.object(forKey: "lastUpdateAttempt") as? Date ?? .distantPast
        if Date.now.timeIntervalSince(last) >= 86400 || last > Date.now { fetchRelease(manualRequest: false) }
    }

    private func display() {
        let next = defaults.string(forKey: "availableVersion")
        let newer = next.flatMap { PublishedRelease.components($0) }.map {
            (PublishedRelease.components(version) ?? []).lexicographicallyPrecedes($0)
        } ?? false
        install.isHidden = !newer
        install.title = "Install ScreenBaton \(next ?? "")…"
        let status = newer ? "Update available" : defaults.string(forKey: "updateResult") ?? "Not checked"
        row.title = "ScreenBaton \(version) — \(status)"
    }

    @objc private func check() { fetchRelease(manualRequest: true) }

    private func fetchRelease(manualRequest: Bool) {
        guard manual.isEnabled else { return }
        manual.isEnabled = false
        defaults.set(Date.now, forKey: "lastUpdateAttempt")
        row.title = "ScreenBaton \(version) — Checking…"
        Task {
            defer {
                manual.isEnabled = true
                if manualRequest {
                    let alert = NSAlert()
                    alert.messageText = row.title
                    if !install.isHidden {
                        alert.addButton(withTitle: install.title)
                        alert.addButton(withTitle: "Later")
                    }
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn && !install.isHidden { applyUpdate() }
                }
            }
            do {
                let url = URL(string: "https://api.github.com/repos/dpeterson01/ScreenBaton/releases/latest")!
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("ScreenBaton", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode
                guard code == 200 || code == 404 else { throw DeskError("Release service unavailable") }
                let next = code == 404 ? nil : try JSONDecoder().decode(PublishedRelease.self, from: data).upgrade(from: version)
                defaults.set(next, forKey: "availableVersion")
                defaults.set(code == 404 ? "No releases published" : "Up to date", forKey: "updateResult")
                display()
            } catch {
                defaults.set("Check failed", forKey: "updateResult")
                row.title = "ScreenBaton \(version) — Check failed"
            }
        }
    }

    @objc private func applyUpdate() {
        #if canImport(Sparkle)
        updater.checkForUpdates(nil)
        #else
        NSWorkspace.shared.open(URL(string: "https://github.com/dpeterson01/ScreenBaton/releases")!)
        #endif
    }
}
