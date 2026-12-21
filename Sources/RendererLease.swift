import Foundation
import Darwin

enum StreamRenderer: String, Codable, CaseIterable {
    case metal, inherited, vulkan, displayLayer

    var title: String {
        switch self {
        case .metal: return "原生 Metal"
        case .inherited: return "沿用 Moonlight"
        case .vulkan: return "Vulkan"
        case .displayLayer: return "AV 显示层"
        }
    }

    // Moonlight Qt 6.2.0, StreamingPreferences::RendererSelection
    fileprivate var number: Int? {
        switch self {
        case .inherited: return nil
        case .vulkan: return 1
        case .metal: return 2
        case .displayLayer: return 3
        }
    }
}

/// Moonlight's CLI has no renderer switch. Hold the lock through client setup.
final class RendererLease {
    private struct Backup: Codable {
        let ownerPID: Int32
        let domain: String
        let applied: Int
        let original: Data?  // nil means the key was absent, not an explicit Auto
    }

    private let domain: String
    private let folder: URL
    private let key = "renderer" as CFString
    private var backup: URL { folder.appendingPathComponent("renderer-lease.json") }
    private var lockFD: Int32 = -1

    init(domain: String = "com.moonlight-stream.Moonlight", folder: URL = Settings.folder) {
        self.domain = domain
        self.folder = folder
    }

    static func recover(domain: String = "com.moonlight-stream.Moonlight", folder: URL = Settings.folder) throws {
        let lease = RendererLease(domain: domain, folder: folder)
        guard FileManager.default.fileExists(atPath: lease.backup.path) else { return }
        // The kernel releases the lock on a crash. A PID alone may be reused.
        guard try lease.acquire() else { return }
        try lease.restore()
    }

    func apply(_ renderer: StreamRenderer) throws {
        guard lockFD < 0, try acquire() else {
            throw Failure("另一个 wingames 会话正在设置 Moonlight 渲染器。")
        }
        do {
            try restoreBackup()
            guard let value = renderer.number else { return }
            let original = try read()
            let target = try encode(NSNumber(value: value))
            guard original != target else { return }
            let record = Backup(ownerPID: getpid(), domain: domain, applied: value, original: original)
            try JSONEncoder().encode(record).write(to: backup, options: .atomic)
            guard try read() == original else {
                // No write yet. Even a concurrent edit to our target belongs to the user.
                try FileManager.default.removeItem(at: backup)
                throw Failure("Moonlight 渲染器设置刚刚变化，请重新连接。")
            }
            do {
                try write(target)
            } catch {
                try restoreBackup()
                throw error
            }
        } catch {
            release()
            throw error
        }
    }

    func restore() throws {
        guard lockFD >= 0 else { return }
        defer { release() }
        try restoreBackup()
    }

    deinit { try? restore() }

    private func acquire() throws -> Bool {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("renderer-lease.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure("无法打开渲染器设置锁。") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let busy = errno == EWOULDBLOCK
            close(fd)
            if busy { return false }
            throw Failure("无法锁定渲染器设置。")
        }
        lockFD = fd
        return true
    }

    private func release() {
        close(lockFD)
        lockFD = -1
    }

    private func restoreBackup() throws {
        guard FileManager.default.fileExists(atPath: backup.path) else { return }
        let record = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: backup))
        guard record.domain == domain, record.ownerPID > 0, (1...3).contains(record.applied) else {
            throw Failure("Moonlight 渲染器备份无效，已保留原文件。")
        }
        // A later change made in Moonlight wins over our saved preference.
        if try read() == encode(NSNumber(value: record.applied)) {
            try write(record.original)
        }
        try FileManager.default.removeItem(at: backup)
    }

    private func encode(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    private func read() throws -> Data? {
        let app = domain as CFString
        guard CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw Failure("无法同步 Moonlight 渲染器偏好设置。")
        }
        return try CFPreferencesCopyValue(key, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost).map(encode)
    }

    private func write(_ data: Data?) throws {
        let value = try data.map { try PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as AnyObject }
        CFPreferencesSetValue(key, value, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard try read() == data else { throw Failure("Moonlight 渲染器设置未生效。") }
    }
}
