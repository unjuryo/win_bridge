import Foundation
import Darwin

@main struct RendererLeaseTests {
    static func main() {
        do { try run() }
        catch {
            fputs("Renderer lease tests failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func run() throws {
        let args = CommandLine.arguments
        let child = args.count == 4
        let id = child ? UUID(uuidString: args[2])! : UUID()
        let domain = "local.wingames.RendererLeaseTests." + id.uuidString
        let folder = child ? URL(fileURLWithPath: args[3]) :
            FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let record = folder.appendingPathComponent("renderer-lease.json")
        let app = domain as CFString
        guard CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw Failure("当前环境无法同步独立测试偏好域，请在允许 CFPreferences 的终端运行。")
        }
        func sync() {
            precondition(CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        }
        func set(_ value: AnyObject?, key: String = "renderer") {
            CFPreferencesSetValue(key as CFString, value, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            sync()
        }
        func get(_ key: String = "renderer") -> AnyObject? {
            sync()
            return CFPreferencesCopyValue(key as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        func recover() throws { try RendererLease.recover(domain: domain, folder: folder) }
        let lease = RendererLease(domain: domain, folder: folder)
        if child {
            if args[1] == "crash" {
                try lease.apply(.displayLayer)
                withExtendedLifetime(lease) { _exit(0) }
            }
            try recover()
            precondition(get() as? Int == 2)
            do {
                try lease.apply(.vulkan)
                fatalError("A competing process acquired the lease")
            } catch is Failure {}
            return
        }
        func runChild(_ action: String) throws {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: args[0])
            child.arguments = [action, id.uuidString, folder.path]
            try child.run()
            child.waitUntilExit()
            precondition(child.terminationStatus == 0)
        }
        defer {
            set(nil)
            set(nil, key: "unrelated")
            try? FileManager.default.removeItem(at: folder)
        }
        precondition(get() == nil)
        set("untouched" as NSString, key: "unrelated")
        try lease.apply(.metal)
        precondition(get() as? Int == 2)
        precondition(FileManager.default.fileExists(atPath: record.path))
        try runChild("compete")
        try lease.restore()
        precondition(get() == nil)
        try lease.restore()

        set(0 as NSNumber)
        try lease.apply(.inherited)
        precondition(get() as? Int == 0)
        precondition(!FileManager.default.fileExists(atPath: record.path))
        try lease.restore()
        try lease.apply(.vulkan)
        precondition(get() as? Int == 1)
        try lease.restore()
        precondition(get() as? Int == 0)

        try lease.apply(.metal)
        set(1 as NSNumber)
        try lease.restore()
        precondition(get() as? Int == 1)
        try runChild("crash")
        precondition(get() as? Int == 3)
        try recover()
        precondition(get() as? Int == 1)
        try runChild("crash")
        set(nil)
        try recover()
        precondition(get() == nil)
        precondition(get("unrelated") as? String == "untouched")
        precondition(!FileManager.default.fileExists(atPath: record.path))
        print("Renderer lease tests passed")
    }
}
