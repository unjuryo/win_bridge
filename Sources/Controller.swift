import SwiftUI
import Carbon
import UserNotifications

@MainActor final class Controller: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    @Published var settings = Settings()
    @Published var showingHUD = false
    var hudProfile: Settings? { saved }
    @Published var phase = Phase.idle
    @Published var note = ""
    @Published var host = "未检测"
    var changed: Bool { saved != settings }
    private var saved: Settings?
    @Published var checkingRate = false
    @Published private(set) var history:[SessionSummary] = []
    @Published private(set) var archiveWarning = ""
    @Published private(set) var rendererWarning = ""
    private var rendererLease: RendererLease?
    #if WINDOW_TESTS
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    lazy var archive = SessionArchive(folder:scratch)
    let testDomain = "local.wingames.tests." + UUID().uuidString
    #else
    private let archive = SessionArchive()
    #endif
    private var lease:RefreshLease?
    private var restoring:Task<Void,Never>?
    private var client: Process?
    private var job: Task<Void,Never>?
    private var hudStartup: Task<Void,Never>?
    @Published private(set) var hudWarning = ""
    private var panel: NSWindow!
    private var item: NSStatusItem!
    private var hotKey: EventHotKeyRef?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        saved = UserDefaults.standard.data(forKey: "profile").flatMap { try? JSONDecoder().decode(Settings.self,from:$0) } ?? Settings.localProfile()
        if let saved { settings = saved }
        history = archive.load()
        #if !WINDOW_TESTS
        UNUserNotificationCenter.current().delegate = self
        do { try RendererLease.recover() }
        catch { rendererWarning = "上一次的渲染器偏好无法恢复。请检查是否还有 wingames 实例。" }
        #endif
        panel = NSWindow(contentRect: NSRect(x:0,y:0,width:500,height:600),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false
        panel.title = "wingames"
        panel.contentView = NSHostingView(rootView: Home(c:self))
        panel.center()
        panel.delegate = self
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName:"display",accessibilityDescription:"wingames")
        item.menu = NSMenu()
        item.menu?.delegate = self
        let bar = NSMenu(), app = NSMenu(), edit = NSMenu()
        bar.addItem(withTitle:"wingames",action:nil,keyEquivalent:"").submenu = app
        app.addItem(withTitle:"设置…",action:#selector(configure),keyEquivalent:",").target = self
        app.addItem(withTitle:"性能监控…",action:#selector(showHUD),keyEquivalent:"f").target = self
        app.addItem(.separator())
        addHostActions(to:app)
        app.addItem(.separator())
        app.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        app.addItem(withTitle:"退出 wingames",action:#selector(quit),keyEquivalent:"q").target = self
        bar.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu = edit
        for (name,key,action) in [("剪切","x","cut:"),("复制","c","copy:"),("粘贴","v","paste:"),("全选","a","selectAll:")] {
            edit.addItem(withTitle:name,action:Selector(action),keyEquivalent:key)
        }
        NSApp.mainMenu = bar
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _,_,_ in
            Task { @MainActor in (NSApp.delegate as? Controller)?.shortcut() }
            return noErr
        },1,&event,nil,nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(syncKeys),name:NSWorkspace.didActivateApplicationNotification,object:nil)
        show()
        if CommandLine.arguments.contains("--frame-hud") { showHUD() }
        else if CommandLine.arguments.contains("--connect-desktop") { start() }
    }
    private var foreground: Bool {
        guard let client, client.isRunning else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == client.processIdentifier
    }
    @objc func syncKeys() {
        if foreground && hotKey == nil {
            if RegisterEventHotKey(UInt32(kVK_ANSI_Q), UInt32(cmdKey), EventHotKeyID(signature:0x57425247,id:1), GetApplicationEventTarget(),0,&hotKey) != noErr {
                note = "⌘Q 注册失败，请用菜单栏退出 wingames"
            }
        } else if !foreground, let key = hotKey { UnregisterEventHotKey(key); hotKey = nil }
    }
    func shortcut() { if foreground { quit() } }
    func show() {
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc func configure() { show() }
    @objc func showHUD() {
        guard !quitting, phase != .stopping else { return }
        show()
        showingHUD = true
    }
    func windowWillClose(_ notification: Notification) { disconnect() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard lease != nil || restoring != nil else {return .terminateNow}
        stopClient()
        Task {
            await restoring?.value
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { stopClient() }
    func checkMaximum() {
        guard !checkingRate, let saved else {note = "请先保存主机配置。";return}
        checkingRate = true
        var profile = saved
        profile.resolution = settings.resolution
        profile.rateChoice = settings.rateChoice
        note = "正在读取两端显示模式…"
        Task {
            defer {checkingRate = false}
            do {
                let plan = try RefreshLease(profile)
                let (_,targets) = try await plan.resolve()
                if (phase == .idle || phase == .failed), settings.rateChoice == profile.rateChoice,
                   settings.resolution == profile.resolution {
                    note = targets.summary + "。仅检测，未切换。"
                }
            } catch { note = error.localizedDescription }
        }
    }
    private func endRefresh() {
        guard let active = lease else {return}
        lease = nil
        restoring = Task {
            defer {restoring = nil}
            do {try await active.restore()}
            catch { note = "未确认刷新率恢复，请检查两端显示设置。" }
        }
    }
    private func addHostActions(to menu:NSMenu) {
        for power in Power.hostActions {
            let row = menu.addItem(withTitle:"Windows 主机" + power.rawValue + "…",action:#selector(hostAction(_:)),keyEquivalent:"")
            row.target = self
            row.representedObject = power.rawValue
        }
    }
    func applicationDockMenu(_ sender:NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle:"性能监控…",action:#selector(showHUD),keyEquivalent:"").target = self
        menu.addItem(.separator())
        addHostActions(to:menu)
        return menu
    }
    @objc private func hostAction(_ sender:NSMenuItem) {
        guard let value = sender.representedObject as? String, let power = Power(rawValue:value) else { return }
        requestPower(power)
    }
    func requestPower(_ p:Power) {
        guard !quitting, phase != .stopping, p != .disconnect else { return }
        guard let saved, !saved.user.isEmpty else {
            note = "请先保存 SSH 用户和主机配置"
            configure()
            return
        }
        guard !changed || phase == .streaming else { note = "请先保存配置再操作主机"; show(); return }
        guard confirm(p) else { return }
        phase = .stopping
        note = p == .shutdown ? "正在准备 Windows 正常关机…" : "正在检查主机负载…"
        show()
        Task { await performPower(p, saved, exitAfter:false) }
    }
    private func performPower(_ power:Power, _ profile:Settings, exitAfter:Bool) async {
        do {
            if exitAfter {
                let link = try await Link.resolve(profile)
                guard await link.sunshine(profile), client?.isRunning == true, phase == .streaming else {
                    throw Failure("连接已失效，未发送电源命令")
                }
                phase = .stopping
            }
            try await sendPower(power, profile)
            host = "已接受" + power.rawValue + "请求"
            note = "Windows 已接受" + power.rawValue + "请求，尚未确认完成。"
        } catch {
            if exitAfter {
                stopClient()
                if power != .shutdown {
                    quitting = false
                    fail("未确认\(power.rawValue)，不会重试。\(error.localizedDescription)")
                    return
                }
            }
            if power == .shutdown {
                // An SSH disconnect is not proof that Windows powered off.
                // Do not reopen the window or resend the command on quit.
                host = "主机状态待核实"
                note = "没有收到关机确认，请核对 Windows 状态。未重复发送请求。"
                NSLog("wingames: no confirmed shutdown acknowledgement; no retry")
            } else {
                host = "未确认" + power.rawValue
                note = error.localizedDescription + "（未自动重试）"
            }
        }
        if exitAfter { NSApp.terminate(nil); return }
        phase = .idle
    }
    private func sendPower(_ power:Power, _ profile:Settings) async throws {
        let stream = client
        stopClient()
        if let stream {
            for _ in 0..<40 {
                if !stream.isRunning { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            guard !stream.isRunning else { throw Failure("串流仍在运行，未发送电源命令") }
        }
        await restoring?.value
        let result = try await Link.ssh(profile, power.command)
        try power.checkReply(result)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ name:String,_ code:Int) {
            let row = menu.addItem(withTitle:name,action:code < 0 ? nil : #selector(selectItem(_:)),keyEquivalent:"")
            row.tag = code
            row.target = self
        }
        add(host + " · " + phase.rawValue,-1)
        add("性能监控…",8)
        for (i,title) in ["Windows 桌面","Steam 大屏幕","仅唤醒","断开连接","打开共享目录","检查 SSH 与主机","设置…"].enumerated() { add(title,i) }
        menu.addItem(.separator())
        for (i,p) in Power.allCases.enumerated() where p == .sleep || p == .hibernate { add(p.rawValue + "…",10+i) }
        addHostActions(to:menu)
        menu.addItem(.separator())
        add("退出 wingames",7)
        if let saved, !phase.busy {
            Task {
                guard let link = try? await Link.resolve(saved) else { host = "路由不可用"; return }
                let ready = await link.sunshine(saved)
                if !phase.busy {
                    host = ready ? "Sunshine 在线" : "服务未响应"
                    menu.items.first?.title = host + " · " + phase.rawValue
                }
            }
        }
    }
    @objc func selectItem(_ sender:NSMenuItem) {
        switch sender.tag {
        case 0,1: start(sender.tag == 1)
        case 2: action("wake")
        case 3: disconnect()
        case 4: action("share")
        case 5: action("status")
        case 6: configure()
        case 7: quit()
        case 8: showHUD()
        default:
            guard Power.allCases.indices.contains(sender.tag-10) else { return }
            requestPower(Power.allCases[sender.tag-10])
        }
    }
    func confirm(_ p:Power) -> Bool {
        let a = NSAlert()
        a.messageText = "确定让 Windows 主机\(p.rawValue)？"
        a.informativeText = p == .shutdown
            ? "请先保存游戏和文件。确认后会断开串流并请求 Windows 正常关机，不检查负载、不强制关闭应用。未保存的工作可能阻止关机。"
            : "请先保存工作。确认后会先断开受管串流，再检查后台负载。若触发保护，主机将保持运行。"
        a.addButton(withTitle:"取消")
        a.addButton(withTitle:p == .shutdown ? "安全关机" : p.rawValue)
        NSApp.activate(ignoringOtherApps:true)
        return a.runModal() == .alertSecondButtonReturn
    }
    func save(connect:Bool) {
        do {
            try settings.validate()
            UserDefaults.standard.set(try JSONEncoder().encode(settings),forKey:"profile")
            saved = settings
            note = phase == .streaming ? "已保存，下次连接时生效。" : "已保存。首次使用请先在 Moonlight 中配对。"
            if connect { start() }
        } catch { note = error.localizedDescription }
    }
    func action(_ command:String) {
        guard let s = saved, !quitting else { configure(); return }
        guard phase != .stopping, ["share","wake","status"].contains(command) else { return }
        Task {
            do {
                if command == "share" {
                    _ = try await Link.resolve(s)
                    var url = URLComponents()
                    url.scheme = "smb"; url.host = s.host; url.path = "/" + s.share
                    guard let path = url.url, NSWorkspace.shared.open(path) else { throw Failure("无法打开共享目录") }
                    return
                }
                if command == "wake" { let link = try await Link.resolve(s); try link.wake(s); note = "已向 \(link.broadcast) 发送唤醒包" }
                else {
                    let reply = try await Link.ssh(s,"status")
                    guard phase != .stopping else { return }
                    note = reply.hasPrefix("BUSY") ? "睡眠、休眠和重启受负载保护。安全关机不检查负载。\n" + reply : reply
                    host = "SSH 在线"
                }
            } catch { note = error.localizedDescription }
            show()
        }
    }
    func start(_ game:Bool = false) {
        guard !quitting, phase != .stopping else { return }
        if let p = client, p.isRunning {
            NSRunningApplication(processIdentifier:p.processIdentifier)?.activate(options:[.activateAllWindows])
            return
        }
        guard !phase.busy, let s = saved else { show(); return }
        phase = .checking; note = ""; show()
        job = Task {
            do {
                guard FileManager.default.isExecutableFile(atPath:s.moon) else { throw Failure("请先安装 Moonlight 6.2.0") }
                for app in NSRunningApplication.runningApplications(withBundleIdentifier:"com.moonlight-stream.Moonlight") {
                    let args = try? await run("/bin/ps",["-ww","-p",String(app.processIdentifier),"-o","command="])
                    try Task.checkCancellation()
                    if args?.contains(" stream " + s.host + " ") == true {
                        phase = .idle
                        note = "已激活现有外部会话，不接管电源管理"
                        panel.orderOut(nil)
                        app.activate(options:[.activateAllWindows])
                        return
                    }
                }
                let link = try await Link.resolve(s)
                var ready = await link.sunshine(s)
                try Task.checkCancellation()
                if !ready {
                    let alive = (try? await run("/sbin/ping",["-n","-c","1","-W","800",s.host])) != nil
                    try Task.checkCancellation()
                    host = alive ? "主机在线" : "等待网络接口"
                    phase = .waking
                    for i in 1...45 {
                        if !alive && [1, 3, 6, 11].contains(i) {
                            do {
                                try link.wake(s)
                                host = "已发送 WOL"
                            } catch {
                                host = "唤醒包发送失败，继续检查主机"
                            }
                        }
                        note = "\(link.device) · 等待 Sunshine  \(i)/45"
                        try await Task.sleep(for:.seconds(2))
                        ready = await link.sunshine(s)
                        try Task.checkCancellation()
                        if ready { break }
                    }
                }
                guard ready else { throw Failure("Sunshine 超时。检查 WOL、电源、TCP 47989 和防火墙。") }
                _ = try await Link.resolve(s)
                try Task.checkCancellation()
                host = "Sunshine 在线"; phase = .launching; note = "等待视频协商，请确认已配对"
                await restoring?.value
                try Task.checkCancellation()
                if s.managesRefresh {
                    note = s.usesIndependentMaxima ? "正在读取两端各自的最高刷新率…" : "正在协商两端最高共同刷新率…"
                    let plan = try RefreshLease(s)
                    do {
                        let selected = try await plan.prepare()
                        try Task.checkCancellation()
                        try launch(selected,game,rates:plan.targets)
                        lease = plan
                        plan.renew { [weak self] message in self?.note = message }
                    } catch {
                        try? await plan.restore()
                        throw error
                    }
                } else { try launch(s,game) }
            } catch {
                if !Task.isCancelled { fail(error.localizedDescription) }
            }
        }
    }
    func fail(_ message:String) { phase = .failed; note = message; show() }
    private func restoreRenderer() {
        guard let held = rendererLease else {return}
        do {
            try held.restore()
            rendererLease = nil
            rendererWarning = ""
        } catch {
            rendererWarning = "无法确认 Moonlight 渲染器偏好已恢复。请检查设置后重试。"
        }
    }

    private func remember(_ session:UUID, _ log:SessionLog, _ request:Settings, _ rates:RefreshTargets?) {
        let row = SessionSummary(id:session,time:log.started,request:request,diagnostics:log.diagnostics,modes:rates)
        history.removeAll { $0.id == session }
        history.append(row)
        history = Array(history.sorted { $0.when > $1.when }.prefix(12))
        do { try archive.save(history); archiveWarning = "" }
        catch { archiveWarning = "本次摘要仅保留在内存，请检查本地存储权限。" }
    }

    func launch(_ s:Settings,_ game:Bool, rates:RefreshTargets? = nil) throws {
        let p = Process(), pipe = Pipe(), session = UUID(), log = SessionLog()
        let renderer = s.renderer ?? .metal
        #if WINDOW_TESTS
        let held = RendererLease(domain:testDomain,folder:scratch)
        p.executableURL = scratch.appendingPathComponent("test-player")
        #else
        let held = RendererLease()
        p.executableURL = URL(fileURLWithPath:s.moon)
        #endif
        p.arguments = s.args(game)
        p.environment = s.clientEnvironment(ProcessInfo.processInfo.environment)
        p.standardError = pipe
        p.terminationHandler = { process in
            Task { @MainActor in
                log.finish()
                self.remember(session,log,s,rates)
                guard self.client === process else { return }
                self.restoreRenderer()
                self.cancelHUDStartup()
                self.client = nil
                self.syncKeys()
                self.endRefresh()
                if log.diagnostics.hasDeviceLoss {
                    self.deviceFailure()
                } else if self.phase == .launching {
                    self.fail("Moonlight 未建立视频流。检查配对、应用名和解码设置。")
                } else {
                    self.phase = .idle
                    self.host = "待检测"
                    self.note = "串流已结束，未发送电源命令。可在「诊断」中查看摘要。"
                }
            }
        }
        restoreRenderer()
        guard rendererLease == nil else { throw Failure(rendererWarning) }
        try held.apply(renderer)
        rendererLease = held
        do { try p.run() } catch { restoreRenderer(); throw error }
        client = p
        note = "请求 \(s.fps) FPS · \(renderer.title)，等待协商…"
        syncKeys()

        // The release client announces its log on stderr. Drain the pipe even
        // after learning the filename so diagnostics cannot block Moonlight.
        let handle=pipe.fileHandleForReading
        Task.detached(priority:.utility) {
            var prefix=Data(), announced=false
            var bytes = [UInt8](repeating:0,count:4096)
            while true {
                // Read a short, flushed announcement immediately, even when
                // Moonlight keeps stderr open and doesn't write anything else.
                let count = Darwin.read(handle.fileDescriptor,&bytes,4096)
                if count < 0 && errno == EINTR {continue}
                guard count > 0 else {break}
                guard !announced, prefix.count < 8192 else {continue}
                prefix.append(contentsOf:bytes.prefix(count))
                if let path = SessionLog.announcedPath(prefix) {
                    announced=true
                    prefix.removeAll()
                    Task { @MainActor [weak self] in
                        await self?.monitor(p,session:session,path:path,log:log,settings:s,rates:rates)
                    }
                }
            }
        }
        Task {
            try? await Task.sleep(for:.seconds(50))
            guard client === p else {return}
            restoreRenderer()
            if phase == .launching {
                stopClient()
                fail("未在 50 秒内检测到视频协商。检查 Moonlight 日志和配对。")
            }
        }
    }

    private func monitor(_ p:Process,session:UUID,path:String,log:SessionLog,settings s:Settings,rates:RefreshTargets?) async {
        var attached=false, lastStatus=""
        while client === p, p.isRunning {
            if !attached { attached=log.attach(path) }
            if attached && log.poll() {
                let info = log.diagnostics
                guard client === p else {return}
                if info.hasDeviceLoss {
                    remember(session,log,s,rates)
                    deviceFailure()
                    return
                }
                // Never restore on the hardware probe, which can use a different renderer.
                if info.stream != nil && info.renderer != nil {restoreRenderer()}
                if let video=info.stream, phase == .launching || phase == .streaming {
                    let modes = rates.map { "Windows \($0.windowsHz) Hz · Mac \($0.macHz) Hz\n" } ?? ""
                    var status=modes + video + " · " + (info.renderer ?? "等待渲染器") + " · ⌃⌥⇧X 切换全屏"
                    if !video.hasSuffix("x\(s.fps)") { status += " · 与请求的 \(s.fps) FPS 不一致" }
                    if (s.renderer ?? .metal) == .metal, let actual=info.renderer, actual != "Metal" {
                        status += "\n原生 Metal 未生效，请查看诊断。"
                    }
                    if status != lastStatus {
                        let firstStream = phase == .launching
                        phase = .streaming
                        note = status
                        lastStatus = status
                        remember(session,log,s,rates)
                        if firstStream { startHUDIfNeeded(s, player:p) }
                    }
                }
            }
            try? await Task.sleep(for:.milliseconds(350))
        }
    }

    private func cancelHUDStartup() {
        hudStartup?.cancel()
        hudStartup = nil
        hudWarning = ""
    }

    private func startHUDIfNeeded(_ profile:Settings, player:Process) {
        cancelHUDStartup()
        guard HUDStartup.enabled(), !profile.user.isEmpty,
              profile.sshHost?.isEmpty == false, profile.keyName?.isEmpty == false else { return }
        hudStartup = Task { [weak self] in
            do {
                try await HUDStartup.ensureEnabled(shouldStart: {
                    self?.client === player && player.isRunning && self?.phase == .streaming && HUDStartup.enabled()
                }, request: { try await HUDRemote.request(profile,set:$0) })
            } catch {
                guard !Task.isCancelled, self?.client === player, player.isRunning else { return }
                self?.hudWarning = "未能确认全局浮层已开启。请在「性能监控」检查 Windows 连接。"
            }
        }
    }

    private func deviceFailure() {
        // This path must never call quit() or issue a Windows power command.
        stopClient()
        StreamAlerts.deviceLost()
        fail("检测到 GPU 渲染设备丢失，已请求断开本地串流。未发送电源命令。请查看「诊断」，更换渲染器后手动连接。")
    }
    func stopClient() {
        job?.cancel()
        cancelHUDStartup()
        restoreRenderer()
        endRefresh()
        let old = client
        client = nil
        syncKeys()
        if let old, old.isRunning {
            old.terminate()
            DispatchQueue.global().asyncAfter(deadline:.now()+3) {
                if old.isRunning { old.terminate() }
            }
        }
    }
    func disconnect() {
        guard !quitting, phase != .stopping else { return }
        stopClient(); phase = .idle; note = "仅断开，主机保持运行"
    }
    @objc func quit() {
        guard !quitting, phase != .stopping else { return }
        let policy = phase.onQuit(explicit:true,running:client?.isRunning == true,policy:saved?.policy ?? .disconnect)
        guard policy != .disconnect, let s = saved, !s.user.isEmpty else { stopClient(); NSApp.terminate(nil); return }
        if policy == .shutdown && !confirm(policy) { return }
        quitting = true
        Task { await performPower(policy, s, exitAfter:true) }
    }
}

extension Controller: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,
                                            willPresent notification:UNNotification,
                                            withCompletionHandler completion:@escaping (UNNotificationPresentationOptions)->Void) {
        completion([.banner,.sound])
    }
}
