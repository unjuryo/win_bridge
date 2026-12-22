import Foundation

struct HUDConfig: Codable, Equatable {
    static let fields = ["avg","low","frameTime","gpu","gpuTemp","gpuPower","gpuClock","vram","memClock","fan","enc","dec","cpu","cpuClock","ram"]
    static let standard = ["avg","low","gpu","gpuTemp","gpuPower","vram","cpu","ram"]
    static let layouts = ["紧凑","分组","纵向"]
    static let corners = ["左上","右上","左下","右下"]
    static let accents = ["薄荷绿","天蓝","琥珀","白色"]
    static let margins = [8,16,24,40,64,96,144,216], sizes = [18,22,26,32,38,46,54]
    static let opacities = [55,70,80,86,95,100], windows = [3,5,10,15,30,60], rates = [250,500,1000]
    var metrics = standard, layout = "分组"
    var corner = "右上", margin = 40, size = 32, opacity = 100
    var window = 10, refresh = 250, accent = "薄荷绿"
    func normalized() throws -> Self {
        var v = self
        let picked = Set(metrics)
        guard !metrics.isEmpty, picked.count == metrics.count, picked.isSubset(of:Set(Self.fields)),
              Self.layouts.contains(layout) else { throw Failure("请至少选中一个支持的指标。") }
        v.metrics = Self.fields.filter(picked.contains)
        guard Self.corners.contains(corner), Self.accents.contains(accent), Self.margins.contains(margin),
              Self.sizes.contains(size), Self.opacities.contains(opacity), Self.windows.contains(window),
              Self.rates.contains(refresh) else { throw Failure("浮层设置超出支持范围，请检查两端版本。") }
        return v
    }
}
struct HUDOptions: Codable, Equatable {
    var enabled = true
    var config = HUDConfig()
    func normalized() throws -> Self {
        try Self(enabled:enabled, config:config.normalized())
    }
}
struct HUDStatus: Decodable {
    let enabled: Bool
    let active: Bool
    let config: HUDConfig
    let avg: Double?
    let low: Double?
    let values: [String:Double?]
    func metric(_ key:String) -> Double? {
        guard let v = values[key] ?? nil, v.isFinite, v >= 0 else { return nil }
        return v
    }
    var options: HUDOptions { HUDOptions(enabled:enabled,config:config) }
}

enum HUDStartup {
    static let key = "autoEnableHUD"
    static func enabled(in defaults:UserDefaults = .standard) -> Bool {
        defaults.object(forKey:key) as? Bool ?? true
    }

    // A session can be enabled before its first samples arrive. Never replace
    // a custom layout with the Mac defaults, even if the host has no readings.
    @MainActor static func ensureEnabled(
        shouldStart: () -> Bool,
        request: (HUDOptions?) async throws -> HUDStatus
    ) async throws {
        guard !Task.isCancelled, shouldStart() else { return }
        let current = try await request(nil)
        guard !current.enabled, !Task.isCancelled, shouldStart() else { return }
        var wanted = current.options
        wanted.enabled = true
        let confirmed = try await request(wanted)
        guard confirmed.options == wanted else { throw Failure("Windows 未确认开启原有浮层。") }
    }
}

enum HUDRemote {
    private struct Response: Decodable { let ok: Bool; let error: String? }
    static func command(_ set: HUDOptions?) throws -> String {
        let tool = #"python -I "%LOCALAPPDATA%\WinBridge\FrameHUD\control.py" "#
        guard let set else { return tool + "status" }
        // Only a typed payload reaches the fixed endpoint. User strings never become shell code.
        let data = try JSONEncoder().encode(set.normalized())
        return tool + "apply " + data.base64EncodedString()
    }
    static func parse(_ text:String, expected:HUDOptions?) throws -> HUDStatus {
        let decoder = JSONDecoder()
        let data = Data(text.trimmingCharacters(in:.whitespacesAndNewlines).utf8)
        guard let reply = try? decoder.decode(Response.self,from:data) else {
            throw Failure("没有收到有效的浮层回执，请检查 Windows 端的 FrameHUD。")
        }
        guard reply.ok else { throw Failure(reply.error ?? "Windows 未确认浮层操作。") }
        guard let status = try? decoder.decode(HUDStatus.self,from:data),
              (try? status.config.normalized()) == status.config,
              status.active == (status.enabled && status.values.values.contains(where: { $0 != nil })),
              status.avg.map({$0.isFinite && $0 > 0}) ?? true,
              status.low.map({$0.isFinite && $0 > 0 && status.active}) ?? true else {
            throw Failure("Windows 端返回的监控参数无效。")
        }
        if let expected, try expected.normalized() != status.options {
            throw Failure("浮层实际设置与提交值不一致，请重新读取。")
        }
        return status
    }
    static func request(_ profile:Settings, set:HUDOptions? = nil) async throws -> HUDStatus {
        let args = try await Link.managementArguments(profile)
        let cmd = try command(set)
        try Task.checkCancellation()
        let text:String
        do {
            text = try await run("/usr/bin/ssh", args+[cmd], timeout:set == nil ? 11 : 22)
        } catch {
            throw Failure("无法读取主机回执，请确认 Windows 已登录、SSH 可用且已安装新版 FrameHUD。")
        }
        return try parse(text,expected:set)
    }
}
