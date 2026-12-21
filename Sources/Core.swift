import Foundation

enum Power: String, Codable, CaseIterable {
    case disconnect = "仅断开", sleep = "睡眠", hibernate = "休眠", shutdown = "关机", restart = "重启"
    static let hostActions: [Power] = [.shutdown, .restart]
    func checkReply(_ reply: String) throws {
        let result = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if result == "BUSY" || result.hasPrefix("BUSY ") {
            throw Failure("主机负载保护已阻止" + rawValue + " · " + result)
        }
        guard result == "ACCEPTED" else { throw Failure("未收到明确回执 " + result.prefix(200)) }
    }
    var command: String {
        switch self {
        case .sleep: return "sleep"
        case .hibernate: return "hibernate"
        case .shutdown: return "shutdown"
        case .restart: return "restart"
        case .disconnect: return "status"
        }
    }
}
enum Phase: String {
    case idle = "待连接", checking = "检查主机与 Sunshine", waking = "等待 Windows 就绪"
    case launching = "连接 Moonlight", streaming = "视频流已建立", stopping = "正在断开", failed = "连接未完成"
    var busy: Bool { self != .idle && self != .failed }
    func onQuit(explicit: Bool, running: Bool, policy: Power) -> Power {
        explicit && running && self == .streaming && policy != .restart ? policy : .disconnect
    }
}
struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

struct Settings: Codable, Equatable {
    var direct = true, host = "192.168.250.2", mac = "", user = "", share = "WinBridge"
    var sshHost: String?
    var keyName: String?
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WinBridge")
    }
    static func localProfile() -> Settings? {
        guard let data = try? Data(contentsOf:folder.appendingPathComponent("profile.json")) else { return nil }
        return try? JSONDecoder().decode(Settings.self,from:data)
    }
    var desktop = "Desktop", steam = "Steam Big Picture"
    var resolution = "3840x2160", fps = 120, rate = 120, codec = "auto"
    var hdr = false, full = true, quality = true, policy = Power.sleep
    // Optional for compatibility with profiles created before 1.0.3.
    var forwardGamepads: Bool?
    // Older profiles use native Metal when no renderer was explicitly selected.
    var renderer: StreamRenderer?
    // Persisted by 1.2.0 for automatic display matching. Zero is a picker tag only.
    var maximumFPS: Bool?
    // Moonlight Qt 6.2.0 declares a 10–480 FPS range. This is a stream
    // request, independent of both desktop refresh rates.
    static let unlimitedFPS = 480
    static let unlimitedLabel = "无上限（\(unlimitedFPS) FPS）"
    static let autoLabel = "自动匹配刷新率"
    var matchesDisplays: Bool { maximumFPS == true }
    var usesIndependentMaxima: Bool { !matchesDisplays && fps == Self.unlimitedFPS }
    var managesRefresh: Bool { matchesDisplays || usesIndependentMaxima }
    var rateLabel: String {
        if matchesDisplays { return Self.autoLabel }
        return usesIndependentMaxima ? Self.unlimitedLabel : "\(fps) FPS"
    }
    var rateChoice:Int {
        get { matchesDisplays ? 0 : fps }
        set {
            maximumFPS = newValue == 0
            if newValue > 0 { fps = newValue }
        }
    }
    func clientEnvironment(_ base: [String:String]) -> [String:String] {
        guard forwardGamepads != true else { return base }
        var env = base
        for backend in ["HIDAPI","IOKIT","MFI"] {
            env["SDL_JOYSTICK_" + backend] = "0"
        }
        return env
    }
    var moon: String {
        let local = NSHomeDirectory() + "/Applications/Moonlight.app"
        return (FileManager.default.fileExists(atPath: local) ? local : "/Applications/Moonlight.app") + "/Contents/MacOS/Moonlight"
    }
    var octets: [UInt8] {
        let parts = host.components(separatedBy: ".")
        let bytes = parts.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map(String.init).joined(separator: ".") == host else { return [] }
        return bytes
    }
    var packet: Data? {
        let parts = mac.replacingOccurrences(of: "-", with: ":").components(separatedBy: ":")
        let bytes = parts.compactMap { $0.count == 2 && !$0.hasPrefix("+") ? UInt8($0, radix: 16) : nil }
        guard bytes.count == 6, bytes[0] & 1 == 0, bytes.contains(where: {$0 != 0}) else { return nil }
        return Data([UInt8](repeating: 255, count: 6) + Array(repeating: bytes, count: 16).flatMap { $0 })
    }
    func validate() throws {
        let ip = octets
        guard ip.count == 4, ip[0] == 10 || ip.starts(with: [192,168]) || (ip[0] == 172 && (16...31).contains(ip[1])),
              !direct || host == "192.168.250.2" else { throw Failure("请输入私网 IPv4。直连固定为 192.168.250.2。") }
        guard packet != nil else { throw Failure("请填写 Windows 有线网卡 MAC，例如 02:11:22:33:44:55") }
        guard user.isEmpty || user.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$"#, options: .regularExpression) != nil else { throw Failure("SSH 请使用简单的本地用户名") }
        if let management = sshHost, !management.isEmpty {
            guard let key = keyName, key.range(of:#"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,100}$"#,options:.regularExpression) != nil else {
                throw Failure("请填写 ~/.ssh 下的私钥文件名")
            }
            var check = self
            check.direct = false; check.host = management; check.sshHost = nil
            try check.validate()
        }
        guard !desktop.isEmpty, !steam.isEmpty, !desktop.hasPrefix("-"), !steam.hasPrefix("-"),
              !share.isEmpty, !share.contains("/"), share != ".." else { throw Failure("请检查共享名和应用名称") }
    }
    func args(_ game: Bool) -> [String] {
        ["stream", host, game ? steam : desktop, "--resolution", resolution, "--fps", String(fps),
         "--bitrate", String(rate * 1000), "--display-mode", full ? "borderless" : "windowed",
         "--video-codec", codec, "--video-decoder", "hardware", hdr ? "--hdr" : "--no-hdr",
         quality ? "--frame-pacing" : "--no-frame-pacing", quality ? "--vsync" : "--no-vsync",
         game ? "--no-absolute-mouse" : "--absolute-mouse", "--capture-system-keys", "never", "--no-quit-after", "--no-audio-on-host"]
    }
}

// Only short-lived system utilities with bounded output run here.
func run(_ tool: String, _ args: [String], timeout: Double = 5, allowPowerAck: Bool = false, input: Data? = nil) async throws -> String {
    try await Task.detached {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let stdin = Pipe()
        if input != nil { p.standardInput = stdin } else { p.standardInput = FileHandle.nullDevice }
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf:input)
            try? stdin.fileHandleForWriting.close()
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // Power transitions can break the SSH transport before the system call returns.
        if allowPowerAck, output.trimmingCharacters(in:.whitespacesAndNewlines) == "ACCEPTED",
           p.terminationStatus == 255 || p.terminationReason == .uncaughtSignal { return "ACCEPTED" }
        guard p.terminationStatus == 0 else { throw Failure(String(output.prefix(360)).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return output
    }.value
}

struct Link {
    let device: String, address: String, broadcast: String
    static func resolve(_ s: Settings) async throws -> Link {
        try s.validate()
        let route = try await run("/sbin/route", ["-n","get",s.host])
        let dev = route.components(separatedBy: "interface: ").last?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard dev.hasPrefix("en"), !route.contains("GATEWAY"), !s.direct || dev == "en0" else {
            throw Failure("路由未直达目标，请检查网线、静态地址或 VPN。当前接口 " + dev)
        }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { throw Failure("无法读取接口") }
        defer { freeifaddrs(first) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = ptr.pointee
            guard String(cString: item.ifa_name) == dev, let a = item.ifa_addr, a.pointee.sa_family == AF_INET,
                  let m = item.ifa_netmask else { continue }
            func number(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            }
            let ip = number(a), mask = number(m), target = inet_addr(s.host), b = ip | ~mask
            guard ip & mask == target & mask, ip != target, target != b, target != ip & mask,
                  !s.direct || (ip == inet_addr("192.168.250.1") && mask == inet_addr("255.255.255.0")) else { continue }
            func label(_ n: UInt32) -> String { withUnsafeBytes(of: n) { $0.map(String.init).joined(separator: ".") } }
            return Link(device: dev, address: label(ip), broadcast: label(b))
        }
        throw Failure("目标必须在本地子网。直连需要 en0 为 192.168.250.1/24。")
    }
    func wake(_ s: Settings) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw Failure("无法创建 UDP 套接字") }
        defer { close(fd) }
        var one: Int32 = 1, idx = if_nametoindex(device)
        guard setsockopt(fd,SOL_SOCKET,SO_BROADCAST,&one,4) == 0,
              setsockopt(fd,IPPROTO_IP,IP_BOUND_IF,&idx,4) == 0, let packet = s.packet else { throw Failure("无法绑定有线或局域网接口") }
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(9).bigEndian
        dest.sin_addr.s_addr = inet_addr(broadcast)
        let count = withUnsafePointer(to: &dest) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                packet.withUnsafeBytes { sendto(fd,$0.baseAddress,$0.count,0,sa,16) }
            }
        }
        guard count == 102 else { throw Failure("唤醒包发送失败") }
    }
    func sunshine(_ s: Settings) async -> Bool {
        let xml = try? await run("/usr/bin/curl",["-q","--noproxy","*","--interface",address,"-fsS","--max-time","2","http://\(s.host):47989/serverinfo"])
        return xml?.contains("<state>SUNSHINE_SERVER_") == true
    }
    static func sshOptions(_ s: Settings) throws -> [String] {
        guard !s.user.isEmpty else { throw Failure("请先配置 SSH 用户、密钥和主机公钥") }
        try s.validate()
        return ["-F","/dev/null","-o","UseKeychain=yes","-o","IdentitiesOnly=yes","-o","BatchMode=yes",
                    "-o","StrictHostKeyChecking=yes","-o","HostKeyAlgorithms=ssh-ed25519",
                    "-o","ConnectTimeout=4","-o","ServerAliveInterval=3","-o","ServerAliveCountMax=2","-l",s.user]
    }
    static func managementArguments(_ s: Settings) async throws -> [String] {
        let options = try sshOptions(s)
        guard let host = s.sshHost, !host.isEmpty, let key = s.keyName else {
            throw Failure("帧率监控需要已保存的独立 SSH 地址和密钥。")
        }
        var management = s
        management.direct = false; management.host = host; management.sshHost = nil
        let route = try await Link.resolve(management)
        let known = Settings.folder.appendingPathComponent("known_hosts").path
        return options + ["-b",route.address,"-i",NSHomeDirectory()+"/.ssh/"+key,
                          "-o","UserKnownHostsFile=\"\(known)\"",host]
    }
    static func ssh(_ s: Settings, _ command: String) async throws -> String {
        guard Power.allCases.map(\.command).contains(command) else { throw Failure("无效的电源命令") }
        var args = try sshOptions(s)
        var input: Data?
        if s.sshHost?.isEmpty == false {
            args = try await managementArguments(s)
            guard let url = Bundle.main.url(forResource:"Power",withExtension:"ps1") else { throw Failure("缺少 Power.ps1") }
            let body = try String(contentsOf:url,encoding:.utf8)
                .replacingOccurrences(of:"$PSScriptRoot",with:"'C:\\ProgramData\\WinBridge'")
                .replacingOccurrences(of:"$env:SSH_ORIGINAL_COMMAND",with:"'\(command)'")
            input = Data(("& {\n$ProgressPreference='SilentlyContinue'\n" + body + "\n}\n\n").utf8)
            args.append("powershell.exe -NoProfile -NonInteractive -Command -")
        } else {
            let address = try await Link.resolve(s).address
            args += ["-b",address,"-i",NSHomeDirectory()+"/.ssh/winbridge",s.host,command]
        }
        let reply = try await run("/usr/bin/ssh",args,timeout:20,allowPowerAck:command != "status",input:input)
        guard !reply.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw Failure("SSH 未返回状态") }
        return reply
    }
}
