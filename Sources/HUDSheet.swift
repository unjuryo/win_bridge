import SwiftUI

@MainActor
final class HUDModel:ObservableObject {
    @Published var draft = HUDOptions()
    @Published var live: HUDStatus?
    @Published var syncing = false
    @Published var saving = false
    @Published var trouble = ""
    @Published var success = false
    private var baseline: HUDOptions?
    private let profile: Settings?
    var loaded: Bool { baseline != nil }
    var changed: Bool { loaded && draft != baseline }
    var conflict: Bool { changed && live != nil && live?.options != baseline }

    init(_ profile:Settings?) { self.profile = profile }

    func refresh(reload:Bool = false) async {
        guard !saving, !syncing else { return }
        guard let profile else { trouble = "请先在主窗口保存 Windows 主机和独立 SSH 配置。";return }
        syncing = true
        defer { syncing = false }
        do {
            let value = try await HUDRemote.request(profile)
            guard !Task.isCancelled else { return }
            if !changed || reload || value.options == draft {
                baseline = value.options
                draft = value.options
            }
            live = value
            trouble = ""
        } catch {
            if !Task.isCancelled {
                trouble = error.localizedDescription
                live = nil
                success = false
            }
        }
    }

    func apply() async {
        guard let profile, loaded, !saving else { return }
        saving = true
        success = false
        defer {saving = false}
        do {
            while syncing { try await Task.sleep(for:.milliseconds(80)) }
            guard !conflict else { return }
            let value = try await HUDRemote.request(profile,set:draft)
            baseline = value.options
            draft = value.options
            live = value
            trouble = ""
            success = true
        } catch {
            trouble = error.localizedDescription
        }
    }
}

struct HUDSheet: View {
    @StateObject private var model: HUDModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @AppStorage(HUDStartup.key) private var autoEnableHUD = true
    init(profile:Settings?) { _model = StateObject(wrappedValue:HUDModel(profile)) }

    private var status: String {
        guard let live = model.live else { return model.syncing ? "正在读取主机" : "未连接" }
        if !live.enabled { return "已暂停" }
        return live.active ? "正在采集" : "等待性能数据"
    }
    private var tint: Color {
        switch model.draft.config.accent {
        case "天蓝":return Color(red:0.44,green:0.8,blue:1)
        case "琥珀":return Color(red:1,green:0.82,blue:0.48)
        case "白色":return .white
        default:return Color(red:0.39,green:0.96,blue:0.79)
        }
    }
    private func fps(_ value:Double?) -> String {
        value.map{String(format:"%.1f",$0)} ?? "—"
    }
    private var stats: some View {
        HStack(spacing:14) {
            Text("PC").foregroundStyle(tint)
            Divider().overlay(Color.white.opacity(0.2)).frame(height:22)
            Text("AVG").foregroundStyle(Color.white.opacity(0.75))
            Text(fps(model.live?.avg)).font(.title2.weight(.semibold)).monospacedDigit()
            Spacer()
            Text("1% LOW").foregroundStyle(Color.white.opacity(0.75))
            Text(fps(model.live?.low)).font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
        }.font(.callout.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal,19).frame(height:58)
            .background(Color(red:0.06,green:0.10,blue:0.14))
            .overlay(alignment:.leading) { Rectangle().fill(tint).frame(width:4) }
            .clipShape(RoundedRectangle(cornerRadius:10))
    }
    private func number(_ name:String,_ binding:Binding<Int>,_ choices:[Int],_ suffix:String) -> some View {
        Picker(name,selection:binding) {
            ForEach(choices,id:\.self) { Text(String($0)+suffix).tag($0) }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private func name(_ key:String)->String {
        ["avg":"平均 FPS","low":"1% Low","frameTime":"平均帧时间","gpu":"GPU 占用","gpuTemp":"GPU 温度",
         "gpuPower":"GPU 功耗","gpuClock":"核心频率","vram":"显存占用","memClock":"显存频率","fan":"风扇转速",
         "enc":"编码器占用","dec":"解码器占用","cpu":"CPU 占用","cpuClock":"CPU 频率估算","ram":"内存占用"][key] ?? key
    }
    private func value(_ key:String)->String {
        guard let v = model.live?.metric(key) else { return "—" }
        switch key {
        case "avg","low":return fps(v)
        case "frameTime":return String(format:"%.2f ms",v)
        case "gpuPower":return String(format:"%.0f W",v)
        case "gpuTemp":return String(format:"%.0f °C",v)
        case "gpuClock","memClock":return String(format:"%.0f MHz",v)
        case "cpuClock":return String(format:"≈ %.2f GHz",v/1000)
        case "vram","ram":
            if let total = model.live?.metric(key+"Total") {
                return String(format:"%.1f / %.1f GiB",v,total)
            }
            return String(format:"%.1f GiB",v)
        default:return String(format:"%.0f%%",v)
        }
    }
    private func include(_ key:String) -> Binding<Bool> {
        Binding(get: { model.draft.config.metrics.contains(key) },set: { yes in
            var set = Set(model.draft.config.metrics)
            if yes { set.insert(key) } else { set.remove(key) }
            model.draft.config.metrics = HUDConfig.fields.filter(set.contains)
        })
    }
    private func group(_ title:String,_ keys:ArraySlice<String>)-> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5,alignment:.leading),count:3),alignment:.leading,spacing:8) {
                ForEach(keys,id:\.self) { key in
                    VStack(alignment:.leading,spacing:1) {
                        Toggle(name(key),isOn:include(key)).toggleStyle(.checkbox)
                        Text(value(key)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .padding(.leading,19).lineLimit(1).minimumScaleFactor(0.86)
                    }
                }
            }
        }
    }
    private var metrics: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("已选 " + String(model.draft.config.metrics.count) + " / 15").foregroundStyle(.secondary)
                Spacer()
                Button("常用") {model.draft.config.metrics = HUDConfig.standard}
                Button("全部") {model.draft.config.metrics = HUDConfig.fields}
                Button("清空") {model.draft.config.metrics = []}
            }.controlSize(.small)
            group("前台应用 · 自动跟随",HUDConfig.fields[0..<3])
            Divider()
            group("NVIDIA GPU · 全局",HUDConfig.fields[3..<12])
            Divider()
            group("CPU 与内存 · 全局",HUDConfig.fields[12..<15])
        }
    }
    private var appearance: some View {
        VStack(alignment:.leading,spacing:17) {
            Picker("布局",selection:$model.draft.config.layout) {
                ForEach(HUDConfig.layouts,id:\.self) {Text($0).tag($0)}
            }.pickerStyle(.segmented)
            HStack {
                number("滚动窗口",$model.draft.config.window,HUDConfig.windows," 秒")
                Spacer()
                number("刷新间隔",$model.draft.config.refresh,HUDConfig.rates," ms")
            }
            Divider()
            HStack {
                Picker("显示位置",selection:$model.draft.config.corner) {
                    ForEach(HUDConfig.corners,id:\.self){Text($0).tag($0)}
                }.fixedSize()
                Spacer()
                number("边距",$model.draft.config.margin,HUDConfig.margins," px")
            }
            HStack {
                number("文字大小",$model.draft.config.size,HUDConfig.sizes," px")
                Spacer()
                number("文字不透明度",$model.draft.config.opacity,HUDConfig.opacities,"%")
            }
            Picker("强调色",selection:$model.draft.config.accent) {
                ForEach(HUDConfig.accents,id:\.self){Text($0).tag($0)}
            }.pickerStyle(.segmented)
            Text("浮层背景全透明。统计窗口用于 AVG、1% Low 和平均帧时间。GPU 与 CPU 每秒采样一次，浮层按刷新间隔更新。").font(.caption).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("性能监控",systemImage:"waveform.path.ecg").font(.title2.bold())
                Spacer()
                Circle().fill(model.live?.active == true ? Color.green : Color.secondary).frame(width:7,height:7)
                Text(status).foregroundStyle(.secondary)
                Button {
                    Task { await model.refresh(reload:true) }
                } label: { Image(systemName:"arrow.clockwise") }
                .buttonStyle(.borderless).help("重新读取 Windows 设置，放弃未应用的更改")
                .disabled(model.saving || model.syncing)
            }
            stats
            Toggle("每次连接串流时自动开启全局浮层",isOn:$autoEnableHUD)
                .toggleStyle(.checkbox)
                .help("立即保存在这台 Mac。手动暂停后，本次串流不会自动重开浮层。")
            HStack(spacing:16) {
                Toggle("全局浮层",isOn:$model.draft.enabled)
                    .toggleStyle(.switch).disabled(!model.loaded || model.saving)
                Picker("",selection:$tab) {
                    Text("监控指标").tag(0)
                    Text("布局与采样").tag(1)
                }.labelsHidden().pickerStyle(.segmented)
            }
            Group {
                if tab == 0 { metrics } else { appearance }
            }.frame(maxWidth:.infinity,minHeight:311,alignment:.topLeading).padding(13)
                .background(.quaternary.opacity(0.48),in:RoundedRectangle(cornerRadius:12))
                .disabled(!model.loaded || model.saving)
            Group {
                if model.conflict {
                    Text("Windows 端设置已变化，请点右上角刷新后再调整。").foregroundStyle(.orange)
                } else if !model.trouble.isEmpty {
                    Text(model.trouble).foregroundStyle(.orange)
                } else if model.saving {
                    Text("正在等待 Windows 确认…")
                } else if model.success && !model.changed {
                    Label("Windows 已确认应用，串流无需重连。",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                } else if model.draft.config.metrics.isEmpty {
                    Text("请至少选择一个监控指标。").foregroundStyle(.orange)
                } else if model.changed {
                    Text("有未应用的更改。关闭此面板将放弃更改。")
                } else {
                    Text("主机提交帧率可能包含帧生成。面板每 3 秒同步。CPU 温度不可用。")
                }
            }.font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:29,alignment:.leading)
            Divider()
            HStack {
                Button("恢复默认") { model.draft.config = HUDConfig() }
                    .disabled(!model.loaded || model.saving)
                Spacer()
                Button(model.changed ? "取消" : "完成") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(model.saving)
                Button("应用到 Windows") {
                    Task { await model.apply() }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!model.changed || model.saving || model.conflict || model.draft.config.metrics.isEmpty)
            }
        }.padding(18).frame(width:480)
            .background(Color(nsColor:.windowBackgroundColor))
            .interactiveDismissDisabled(model.saving)
            .task {
                await model.refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(3)) } catch { return }
                    guard model.live != nil, model.trouble.isEmpty else { continue }
                    await model.refresh()
                }
            }
    }
}
