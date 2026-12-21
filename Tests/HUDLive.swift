import Foundation
@main struct HUDLive {
    static func main() async throws {
        guard let s = Settings.localProfile() else { throw Failure("缺少主机配置") }
        let original = try await HUDRemote.request(s)
        print("Before",original.enabled,original.active,original.avg ?? -1,original.low ?? -1,original.config.corner)
        if CommandLine.arguments.contains("--check-apply") {
            var next = original.options
            next.config.corner = original.config.corner == "左上" ? "右上" : "左上"
            do {
                let updated = try await HUDRemote.request(s,set:next)
                let observed = try await HUDRemote.request(s)
                guard updated.options == next,observed.options == next else { throw Failure("未确认新位置") }
                print("Confirmed",observed.config.corner,observed.active)
            } catch {
                _ = try await HUDRemote.request(s,set:original.options)
                throw error
            }
            _ = try await HUDRemote.request(s,set:original.options)
            let restored = try await HUDRemote.request(s)
            guard restored.options == original.options else { throw Failure("请核对恢复结果") }
            print("Restored",restored.config.corner,restored.active,restored.avg ?? -1,restored.low ?? -1)
        }
    }
}
