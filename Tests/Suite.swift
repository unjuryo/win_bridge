import Foundation
@main struct Suite {
    @MainActor static func checkHUDStartup() async throws {
        let prefs = UserDefaults(suiteName:"local.wingames.test.\(UUID().uuidString)")!
        precondition(HUDStartup.enabled(in:prefs))
        prefs.register(defaults:[HUDStartup.key:false])
        precondition(!HUDStartup.enabled(in:prefs))
        var config = HUDConfig()
        config.metrics = ["avg","low","gpu","gpuTemp","cpu"]
        config.size = 26
        config.layout = "紧凑"
        config.accent = "白色"
        // No frame data yet. Enabled is sufficient to avoid duplicate launches.
        let waiting = HUDStatus(enabled:true,active:false,config:config,avg:nil,low:nil,values:[:])
        let stopped = HUDStatus(enabled:false,active:false,config:config,avg:nil,low:nil,values:[:])
        var calls:[HUDOptions?] = []
        try await HUDStartup.ensureEnabled(shouldStart:{false}) { _ in fatalError("disabled") }
        try await HUDStartup.ensureEnabled(shouldStart:{true}) { value in
            calls.append(value)
            return value == nil ? stopped : waiting
        }
        precondition(calls == [nil,waiting.options])
        calls.removeAll()
        try await HUDStartup.ensureEnabled(shouldStart:{true}) { value in
            calls.append(value)
            return waiting
        }
        precondition(calls == [nil])
        var connected = true
        try await HUDStartup.ensureEnabled(shouldStart:{connected}) { value in
            precondition(value == nil)
            connected = false
            return stopped
        }
        do {
            try await HUDStartup.ensureEnabled(shouldStart:{true}) { _ in stopped }
            fatalError("unconfirmed enable")
        } catch is Failure {}
        print("HUD startup, opt-out, layout retention and disconnect checks passed")
    }

    static func main() async throws {
        try await checkHUDStartup()
        precondition(Power.hostActions.map { $0.command } == ["shutdown", "restart"])
        for power in Power.hostActions {
            try power.checkReply("ACCEPTED\r\n")
            for bad in ["", "NOT ACCEPTED", "BUSY HOLD", "BUSY GPU 33%", "ACCEPTED\nerror"] {
                do { try power.checkReply(bad); fatalError("False confirmation") }
                catch { precondition(error.localizedDescription.contains(bad) || bad.isEmpty) }
            }
        }
        let ack = try await run("/bin/sh",["-c","echo ACCEPTED; exit 255"],allowPowerAck:true)
        try Power.shutdown.checkReply(ack)
        do { _ = try await run("/bin/sh",["-c","exit 255"],allowPowerAck:true); fatalError() } catch {}
        var s = Settings()
        let base = ["PATH":"/bin","SDL_JOYSTICK_HIDAPI":"1"]
        let legacy = try JSONDecoder().decode(Settings.self,from: JSONEncoder().encode(s))
        let env = legacy.clientEnvironment(base)
        precondition(env["PATH"] == "/bin" && ["HIDAPI","IOKIT","MFI"].allSatisfy { env["SDL_JOYSTICK_"+$0] == "0" })
        var enabled = legacy
        enabled.forwardGamepads = true
        precondition(enabled.clientEnvironment(base) == base)
        s.mac = "aa-bb-cc-dd-ee-ff"
        try s.validate()
        let packet = s.packet!
        precondition(packet.count == 102 && packet.prefix(6) == Data(repeating:255,count:6))
        for offset in stride(from:6,to:102,by:6) {
            precondition(packet[offset..<offset+6] == Data([170,187,204,221,238,255]))
        }
        for mac in ["","01:11:22:33:44:55","00:00:00:00:00:00","ff:ff:ff:ff:ff:ff","aa:00:00:00:00:zz"] {
            var copy = s; copy.mac = mac; precondition(copy.packet == nil)
        }
        for h in ["127.0.0.1","8.8.8.8","172.32.0.1","192.168.250.3","-oProxyCommand=echo", "192.168.250.002"] {
            var copy = s; copy.host = h; precondition((try? copy.validate()) == nil)
        }
        s.direct = false
        for h in ["172.16.1.1","10.1.1.2","192.168.50.2"] {
            s.host = h; try s.validate()
        }
        s.user = "-oProxyCommand=echo"
        precondition((try? s.validate()) == nil)
        let args = s.args(true)
        precondition(args[2] == "Steam Big Picture" && args.contains("--no-quit-after") && args.contains("120000") && args.contains("borderless"))
        precondition(s.args(false).contains("--absolute-mouse") && args.contains("--no-absolute-mouse"))
        precondition(args[args.firstIndex(of:"--capture-system-keys")! + 1] == "never")
        s.full = false; s.codec = "AV1"; s.hdr = true
        precondition(s.args(false).contains("windowed") && s.args(false).contains("--hdr"))
        let copy = try JSONDecoder().decode(Settings.self,from:JSONEncoder().encode(s))
        precondition(copy == s)
        for phase in [Phase.idle,.checking,.waking,.launching,.streaming,.stopping,.failed] {
            for p in Power.allCases {
                precondition(phase.onQuit(explicit:false,running:true,policy:p) == .disconnect)
                precondition(phase.onQuit(explicit:true,running:false,policy:p) == .disconnect)
                precondition(phase.onQuit(explicit:true,running:true,policy:p) == (phase == .streaming && p != .restart ? p : .disconnect))
            }
        }
        let modes=HostModes(width:3840,height:2160,hz:120,modes:["3840x2160":[60,90,120,144,165,240],"1920x1080":[60,120]])
        let hz = try modes.common("3840x2160",mac:[60,120,144,160])
        precondition(hz==144)
        let scaled = try modes.common("1920x1080",mac:[60,120,144,160])
        precondition(scaled==120)
        precondition((try? modes.common("3840x2160",mac:[75]))==nil)
        precondition((try? RefreshCommand.set("1080&foo",144,"bad").command) == nil)
        var testProfile = Settings()
        testProfile.rateChoice = 0
        precondition(testProfile.maximumFPS == true && testProfile.fps==120 && testProfile.rateChoice==0)
        precondition(testProfile.matchesDisplays && testProfile.rateLabel == "自动匹配刷新率")
        testProfile.codec = "HEVC"
        testProfile.rate = 500
        testProfile.rateChoice = Settings.unlimitedFPS
        let unlimited = try JSONDecoder().decode(Settings.self,from:JSONEncoder().encode(testProfile))
        precondition(unlimited.rateChoice == 480 && unlimited.usesIndependentMaxima && unlimited.managesRefresh && unlimited.rateLabel == "无上限（480 FPS）")
        let peak = try modes.targets(for:unlimited,mac:[60,120,144,160])
        precondition(peak == RefreshTargets(windowsHz:240,macHz:160,streamFPS:480))
        let disjoint = try modes.targets(for:unlimited,mac:[75])
        precondition(disjoint == RefreshTargets(windowsHz:240,macHz:75,streamFPS:480))
        var scaledProfile = unlimited
        scaledProfile.resolution = "1920x1080"
        let scaledPeak = try modes.targets(for:scaledProfile,mac:[160])
        precondition(scaledPeak == peak)
        precondition((try? modes.targets(for:unlimited,mac:[])) == nil)
        let absent = HostModes(width:3840,height:2160,hz:120,modes:[:])
        precondition((try? absent.targets(for:unlimited,mac:[160])) == nil)
        for game in [false, true] {
            let args = unlimited.args(game)
            precondition(args.filter { $0 == "--fps" }.count == 1)
            for (flag,value) in ["--fps":"480","--resolution":"3840x2160","--video-codec":"HEVC","--bitrate":"500000"] {
                precondition(args[args.firstIndex(of:flag)! + 1] == value)
            }
        }
        testProfile.rateChoice = 0
        precondition(testProfile.matchesDisplays && testProfile.rateChoice == 0)
        let same = try modes.targets(for:testProfile,mac:[120,144,160])
        precondition(same == RefreshTargets(windowsHz:144,macHz:144,streamFPS:144))
        testProfile.rateChoice = 400
        precondition(!testProfile.managesRefresh && testProfile.args(true).contains("400"))
        precondition((try? modes.targets(for:testProfile,mac:[160])) == nil)
        testProfile.rateChoice = 240
        precondition(!testProfile.matchesDisplays && testProfile.rateChoice == 240 && testProfile.args(false).contains("240"))
        testProfile.rateChoice = 144
        precondition(testProfile.maximumFPS == false && testProfile.fps==144)
        var hud = HUDOptions()
        let query = try HUDRemote.command(nil)
        precondition(query.hasSuffix("control.py\" status"))
        let valid = #"{"ok":true,"enabled":true,"active":true,"avg":238.7,"low":84.2,"values":{"avg":238.7,"gpu":0,"low":84.2,"cpu":null},"config":{"metrics":["avg","low","gpu","gpuTemp","gpuPower","vram","cpu","ram"],"layout":"分组","corner":"右上","margin":40,"size":32,"opacity":100,"window":10,"refresh":250,"accent":"薄荷绿"}}"#
        let parsed = try HUDRemote.parse(valid,expected:hud)
        precondition(parsed.options == hud && parsed.avg == 238.7)
        hud.enabled = false
        precondition((try? HUDRemote.parse(valid,expected:hud)) == nil)
        precondition((try? HUDRemote.parse("{}",expected:nil)) == nil)
        hud.config.metrics = ["bad & command"]
        precondition((try? HUDRemote.command(hud)) == nil)
        hud.config.metrics = []
        precondition((try? HUDRemote.command(hud)) == nil)
        hud.config.metrics = ["ram","gpu","avg"]
        let request = try HUDRemote.command(hud)
        let data = Data(base64Encoded:String(request.split(separator:" ").last!))!
        let sent = try JSONDecoder().decode(HUDOptions.self,from:data)
        precondition(!sent.enabled && sent.config.metrics == ["avg","gpu","ram"])
        precondition(parsed.metric("gpu") == 0 && parsed.metric("cpu") == nil)
        hud.config.refresh=1
        precondition((try? HUDRemote.command(hud)) == nil)
        let ok = try await run("/bin/echo",["OK"])
        precondition(ok == "OK\n")
        do { _ = try await run("/bin/sleep",["5"],timeout:0.1); fatalError() } catch {}
        print("Swift tests passed")
    }
}
