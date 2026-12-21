import Foundation
import CoreGraphics

struct RefreshTargets: Equatable {
    let windowsHz:Int, macHz:Int, streamFPS:Int
    var summary:String { "Windows \(windowsHz) Hz · Mac \(macHz) Hz · 请求 \(streamFPS) FPS" }
}

struct HostModes:Decodable {
    let width:Int, height:Int, hz:Int, modes:[String:[Int]]
    func common(_ resolution:String,mac:[Int]) throws -> Int {
        let source = "\(width)x\(height)"
        let stream = Set(modes[resolution] ?? [])
        // Sunshine scales the desktop if its resolution differs from the video.
        let rates = Set(modes[source] ?? []).intersection(stream).intersection(mac)
        guard let rate = rates.filter({(10...480).contains($0)}).max() else {
            throw Failure("两端没有共同的刷新率档位，请检查显示器或选择固定帧率。")
        }
        return rate
    }
    func targets(for profile:Settings, mac:[Int]) throws -> RefreshTargets {
        if profile.usesIndependentMaxima {
            // Sunshine can scale the captured desktop. Only its active resolution
            // constrains the Windows mode, never the client's display timings.
            guard let source = modes["\(width)x\(height)"]?.filter({(10...480).contains($0)}).max(),
                  let output = mac.filter({ $0 >= 10 }).max() else {
                throw Failure("无法取得两端在当前分辨率下的最高刷新率。")
            }
            return RefreshTargets(windowsHz:source, macHz:output, streamFPS:Settings.unlimitedFPS)
        }
        guard profile.matchesDisplays else {throw Failure("固定帧率无需切换显示模式。")}
        let hz = try common(profile.resolution,mac:mac)
        return RefreshTargets(windowsHz:hz, macHz:hz, streamFPS:hz)
    }
}

enum RefreshCommand {
    case query, set(String,Int,String), keep(String), restore(String)
    var command:String {
        get throws {
            let base = #"python -I "%LOCALAPPDATA%\WinBridge\FrameHUD\modes.py" "#
            func token(_ s:String) throws -> String {
                guard s.count == 32, s.allSatisfy({ "0123456789abcdef".contains($0) }) else {throw Failure("无效的会话标识。")}
                return s
            }
            switch self {
            case .query: return base+"query"
            case let .set(resolution,fps,id):
                guard ["3840x2160","2560x1440","1920x1080"].contains(resolution),(10...480).contains(fps) else {
                    throw Failure("监视器或串流模式不支持自动切换。")
                }
                return try base+"set \(resolution) \(fps) "+token(id)
            case let .keep(id):return try base+"keep "+token(id)
            case let .restore(id):return try base+"restore "+token(id)
            }
        }
    }
    func execute(_ profile:Settings) async throws -> HostModes {
        struct Ack:Decodable { let ok:Bool; let error:String? }
        let args = try await Link.managementArguments(profile)
        let remote = try command
        let reply:String
        do { reply = try await run("/usr/bin/ssh",args+[remote],timeout:18) }
        catch { throw Failure("无法查询 Windows 刷新率，请检查独立 SSH 和主机端组件，或改用固定帧率。") }
        let data = Data(reply.trimmingCharacters(in:.whitespacesAndNewlines).utf8)
        guard let ack = try? JSONDecoder().decode(Ack.self,from:data) else {throw Failure("主机刷新率回执无效。")}
        guard ack.ok,let host = try? JSONDecoder().decode(HostModes.self,from:data) else {
            throw Failure(ack.error ?? "未取得 Windows 的活动显示模式。")
        }
        return host
    }
}

@MainActor final class RefreshLease {
    let profile:Settings
    let token=UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
    let display:CGDirectDisplayID
    let original:CGDisplayMode
    let modes:[CGDisplayMode]
    private(set) var targets:RefreshTargets?
    private var applied:CGDisplayMode?
    private var remoteOwned=false
    private var timer:Task<Void,Never>?
    init(_ profile:Settings) throws {
        self.profile = profile
        let id = CGMainDisplayID()
        display = id
        guard let current = CGDisplayCopyDisplayMode(id),
              let all = CGDisplayCopyAllDisplayModes(id,[kCGDisplayShowDuplicateLowResolutionModes:true] as CFDictionary) as? [CGDisplayMode] else {
            throw Failure("未能读取 Mac 主显示器。")
        }
        original = current
        modes = all.filter {
            $0.width == current.width && $0.height == current.height &&
            $0.pixelWidth == current.pixelWidth && $0.pixelHeight == current.pixelHeight &&
            $0.refreshRate >= 10 && $0.isUsableForDesktopGUI()
        }
    }
    var macRates:[Int] { Array(Set(modes.map{Int($0.refreshRate.rounded())})).sorted() }
    func resolve() async throws -> (HostModes,RefreshTargets) {
        let host = try await RefreshCommand.query.execute(profile)
        return (host,try host.targets(for:profile,mac:macRates))
    }
    private func setMac(_ mode:CGDisplayMode) throws {
        var cfg:CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success else { throw Failure("无法准备 Mac 显示配置。") }
        guard CGConfigureDisplayWithDisplayMode(cfg,display,mode,nil) == .success else {
            CGCancelDisplayConfiguration(cfg); throw Failure("Mac 无法应用选定的刷新率。")
        }
        guard CGCompleteDisplayConfiguration(cfg,.forAppOnly) == .success else { throw Failure("Mac 未接受刷新率变更。") }
    }
    func prepare() async throws -> Settings {
        let (host,plan) = try await resolve()
        try Task.checkCancellation()
        guard let mode = modes.first(where:{Int($0.refreshRate.rounded()) == plan.macHz}) else { throw Failure("没有兼容的 Mac 显示模式。") }
        if host.hz != plan.windowsHz {
            remoteOwned = true
            let verified = try await RefreshCommand.set("\(host.width)x\(host.height)",plan.windowsHz,token).execute(profile)
            guard verified.hz == plan.windowsHz, verified.width == host.width, verified.height == host.height else {
                throw Failure("Windows 没有切换到 \(plan.windowsHz) Hz，已取消自动连接。")
            }
        }
        try Task.checkCancellation()
        guard CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == original.ioDisplayModeID else {
            throw Failure("主显示器刚刚发生变化，请重新连接。")
        }
        if Int(original.refreshRate.rounded()) != plan.macHz {
            try setMac(mode)
            applied = mode
            try await Task.sleep(for:.milliseconds(800))
        }
        guard let actual = CGDisplayCopyDisplayMode(display), Int(actual.refreshRate.rounded()) == plan.macHz else {
            throw Failure("Mac 未确认切换到 \(plan.macHz) Hz。")
        }
        var selected = profile
        selected.fps = plan.streamFPS
        selected.maximumFPS = nil
        targets = plan
        return selected
    }
    func renew(_ onFailure:@escaping @MainActor (String)->Void) {
        guard remoteOwned else { return }
        timer = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(12)) } catch { return }
                guard let self, self.remoteOwned else {return}
                do {
                    let current = try await RefreshCommand.keep(self.token).execute(self.profile)
                    guard !Task.isCancelled else {return}
                    if current.hz != self.targets?.windowsHz {onFailure("Windows 刷新率已改变。");return}
                    misses = 0
                } catch {
                    if Task.isCancelled {return}
                    misses += 1
                    if misses >= 2 {onFailure("无法继续确认 Windows 刷新率，请检查主机显示设置。")}
                }
            }
        }
    }
    func restore() async throws {
        timer?.cancel()
        timer=nil
        var localError:Error?
        if let changed = applied,CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == changed.ioDisplayModeID {
            do {try setMac(original)} catch {localError = error}
        }
        applied=nil
        if remoteOwned {
            _ = try await RefreshCommand.restore(token).execute(profile)
            remoteOwned=false
        }
        if let localError {throw localError}
    }
}
