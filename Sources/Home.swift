import SwiftUI

struct Home: View {
    @ObservedObject var c:Controller
    @State private var showDiagnostics = false
    private var buttons: some View {
        HStack {
            Button("查看指南") { if let url = Bundle.main.url(forResource:"Guide",withExtension:"html") { NSWorkspace.shared.open(url) } }
            Button("诊断") { showDiagnostics = true }
                .sheet(isPresented:$showDiagnostics) { DiagnosticsView(controller:c) }
            Spacer()
            if c.phase.busy {
                if c.phase == .streaming && c.changed { Button("保存下次设置") { c.save(connect:false) } }
                Button("断开连接") { c.disconnect() }
                if c.phase == .streaming {
                    Button("返回串流") { c.start() }
                }
            } else {
                Button("检查 SSH") { c.action("status") }.disabled(c.changed)
                Button("保存") { c.save(connect:false) }.disabled(!c.changed)
                Button(c.changed ? "保存并连接" : "连接桌面") {
                    if c.changed { c.save(connect:true) } else { c.start() }
                }.buttonStyle(.borderedProminent)
            }
        }.disabled(c.phase == .stopping).padding(16)
    }
    private var video: some View {
        Section("Moonlight") {
            Button("打开 Moonlight 配对…") { NSWorkspace.shared.open(URL(fileURLWithPath:c.settings.moon).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()) }.disabled(c.phase.busy)
            TextField("桌面",text:$c.settings.desktop)
            TextField("Steam",text:$c.settings.steam)
            Picker("预设",selection:$c.settings.quality) { Text("画质优先").tag(true); Text("延迟优先").tag(false) }
                .onChange(of:c.settings.quality) { _,q in
                    c.settings.rate = q ? 120 : 60; c.settings.resolution = q ? "3840x2160" : "2560x1440"
                }
            Picker("分辨率",selection:$c.settings.resolution) { ForEach(["1920x1080","2560x1440","3840x2160"],id:\.self) { Text($0) } }
            Picker("帧率",selection:$c.settings.rateChoice) {
                Text(Settings.unlimitedLabel).tag(Settings.unlimitedFPS)
                Text(Settings.autoLabel).tag(0)
                ForEach([30,60,90,120,144,165,240,400],id:\.self) { Text("\($0) FPS").tag($0) }
            }
            if c.settings.managesRefresh {
                HStack {
                    Text(c.settings.usesIndependentMaxima
                         ? "两端各用最高刷新率，断开后恢复。\(Settings.unlimitedFPS) FPS 为请求值。"
                         : "两端使用相同的最高共同刷新率，断开后恢复。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("检测最高档") { c.checkMaximum() }.disabled(c.checkingRate || c.phase.busy)
                }
            }
            Stepper("码率  \(c.settings.rate) Mbps",value:$c.settings.rate,in:5...500,step:5)
            Picker("硬件解码",selection:$c.settings.codec) { ForEach(["auto","AV1","HEVC","H.264"],id:\.self) { Text($0) } }
            Picker("渲染器",selection:Binding(get:{ c.settings.renderer ?? .metal },set:{ c.settings.renderer = $0 })) {
                ForEach(StreamRenderer.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            Text("原生 Metal 可绕开 Vulkan 路径。发生设备丢失时会断开本地串流，保留 Windows 游戏。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Toggle("转发手柄（KVM 切换时建议关闭）", isOn: Binding(
                get: { c.settings.forwardGamepads ?? false },
                set: { c.settings.forwardGamepads = $0 }))
            Toggle("HDR",isOn:$c.settings.hdr)
            Toggle("全屏启动（⌃↑ 调度中心，⌃← → 切换空间）",isOn:$c.settings.full)
        }
    }
    private var videoSummary:String {
        c.settings.codec + " · " + c.settings.rateLabel + " · " + String(c.settings.rate) + " Mbps"
    }
    private var header: some View {
        HStack(spacing:14) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:58,height:58)
            VStack(alignment:.leading,spacing:4) {
                Text("wingames").font(.title2.bold())
                Text(videoSummary)
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(c.phase.rawValue)   ·   \(c.host)").foregroundStyle(.secondary)
            }
            Spacer()
            if c.phase.busy && c.phase != .streaming { ProgressView().controlSize(.small) }
            Button { c.showHUD() } label: {
                Label("性能监控…",systemImage:"waveform.path.ecg")
            }.controlSize(.large).disabled(c.phase == .stopping).help("配置全局性能浮层  ⌘F")
        }.padding(20)
    }
    var body: some View {
        VStack(spacing:0) {
            header
            Divider()
            HStack {
                Text("Windows 主机").foregroundStyle(.secondary)
                Spacer()
                ForEach(Power.hostActions, id: \.self) { power in
                    Button { c.requestPower(power) } label: {
                        Label(power.rawValue + "…", systemImage:power == .shutdown ? "power" : "arrow.clockwise")
                    }
                }
            }.disabled(c.phase == .stopping).padding(.horizontal,20).padding(.vertical,10)
            Divider()
            Form {
                Section("网络") {
                    Toggle("网线直连 · en0",isOn:$c.settings.direct)
                        .onChange(of:c.settings.direct) { _,direct in if direct { c.settings.host = "192.168.250.2" } }
                    TextField("主机 IPv4",text:$c.settings.host).disabled(c.settings.direct)
                    TextField("有线 MAC",text:$c.settings.mac,prompt:Text("02:11:22:33:44:55"))
                    TextField("SMB 共享名",text:$c.settings.share)
                }.disabled(c.phase.busy)
                Section("电源管理") {
                    TextField("SSH 用户",text:$c.settings.user,prompt:Text("留空仅使用串流"))
                    TextField("独立 SSH 地址",text:Binding(get:{c.settings.sshHost ?? ""},set:{c.settings.sshHost = $0}),prompt:Text("留空使用专用账户"))
                    if c.settings.sshHost?.isEmpty == false {
                        TextField("~/.ssh/ 密钥名",text:Binding(get:{c.settings.keyName ?? ""},set:{c.settings.keyName = $0}))
                    }
                    Picker("主动退出时",selection:$c.settings.policy) {
                        ForEach(Power.allCases.filter{$0 != .restart},id:\.self) { Text($0.rawValue) }
                    }
                    Text(c.settings.sshHost?.isEmpty == false ? "现有 SSH 账户 · 独立管理地址，串流仍走主机 IPv4" : "使用 ~/.ssh/winbridge 和系统钥匙串。未配置 SSH 时无法控制电源。").font(.caption).foregroundStyle(.secondary)
                }.disabled(c.phase.busy)
                video
            }.formStyle(.grouped).disabled(c.phase.busy && c.phase != .streaming)
            if !c.rendererWarning.isEmpty {
                Text(c.rendererWarning).font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            if !c.hudWarning.isEmpty {
                Text(c.hudWarning).font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            if !c.note.isEmpty { Text(c.note).textSelection(.enabled).lineLimit(5).padding(12).foregroundStyle(c.phase == .failed ? Color.orange : Color.primary) }
            Divider()
            buttons
        }.frame(width:500,height:660)
            .sheet(isPresented:$c.showingHUD) { HUDSheet(profile:c.hudProfile) }
    }
}

#if !WINDOW_TESTS
@main enum Entry { @MainActor static func main() {
let app = NSApplication.shared
let delegate = Controller()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
withExtendedLifetime(delegate) {} } }
#endif
