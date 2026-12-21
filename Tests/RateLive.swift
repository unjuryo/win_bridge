import Foundation
@main struct RateLive {
    @MainActor static func main() async throws {
        guard var s=Settings.localProfile() else {throw Failure("缺少本机配置")}
        s.rateChoice = CommandLine.arguments.contains("--unlimited") ? Settings.unlimitedFPS : 0
        let lease=try RefreshLease(s)
        let (host,plan)=try await lease.resolve()
        print("Mac",lease.macRates,"Host",host.modes[s.resolution] ?? [],plan.summary)
        if CommandLine.arguments.contains("--temporary-test") {
            do {
                let resolved=try await lease.prepare()
                let mac=try RefreshLease(s)
                print("Selected",resolved.fps,"Mac",mac.original.refreshRate)
                let active=try await RefreshCommand.query.execute(s)
                print("Active host",active.width,active.height,active.hz)
                guard active.hz == plan.windowsHz, Int(mac.original.refreshRate.rounded()) == plan.macHz,
                      resolved.fps == plan.streamFPS else { throw Failure("显示或串流档位不符") }
                if host.hz != plan.windowsHz {
                    let held=try await RefreshCommand.keep(lease.token).execute(s)
                    print("Renewed",held.hz)
                }
            } catch {try? await lease.restore();throw error}
            try await lease.restore()
            try await Task.sleep(for:.seconds(1))
            let end=try await RefreshCommand.query.execute(s)
            let after=try RefreshLease(s)
            print("Restored Mac",after.original.refreshRate,"Host",end.hz)
            guard end.hz == host.hz && after.original.ioDisplayModeID == lease.original.ioDisplayModeID else {throw Failure("刷新率恢复结果不符")}
        }
    }
}
