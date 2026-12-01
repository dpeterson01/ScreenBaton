import Darwin
import Foundation

final class OperationLease: Sendable {
    private let descriptor: Int32

    init(descriptor: Int32) { self.descriptor = descriptor }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

struct Store: Sendable {
    let root: URL

    static func standard() throws -> Store {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return Store(root: support.appendingPathComponent("ScreenBaton", isDirectory: true))
    }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    func lock() async throws -> OperationLease {
        try prepare()
        let descriptor = open(root.appendingPathComponent("operation.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw DeskError("Cannot open operation lock: errno \(errno)") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else {
                close(descriptor)
                throw DeskError("Another ScreenBaton process is busy; no display operation was performed.")
            }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { close(descriptor); throw error }
        }
        return OperationLease(descriptor: descriptor)
    }

    func configuration() throws -> Configuration? { try read("configuration.json") }
    func ownership() throws -> Ownership? { try read("ownership.json") }
    func save(_ value: Configuration) throws { try write(value, "configuration.json") }
    func save(_ value: Ownership) throws { try write(value, "ownership.json") }

    func clearOwnership() throws {
        let url = root.appendingPathComponent("ownership.json")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            try syncDirectory()
        }
    }

    private func read<T: Decodable>(_ name: String) throws -> T? {
        let url = root.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func write<T: Encodable>(_ value: T, _ name: String) throws {
        try prepare()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = root.appendingPathComponent(name)
        try encoder.encode(value).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        try handle.synchronize()
        try handle.close()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try syncDirectory()
    }

    private func syncDirectory() throws {
        let descriptor = open(root.path, O_RDONLY)
        guard descriptor >= 0 else { throw DeskError("Cannot open state directory for synchronization") }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw DeskError("Cannot synchronize saved recovery state") }
    }
}
