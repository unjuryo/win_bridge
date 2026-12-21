import SwiftUI
import UserNotifications

struct DiagnosticsView: View {
    @ObservedObject var controller: Controller
    @Environment(\.dismiss) private var dismiss
    @AppStorage("notifyGpuLoss") private var notifications = false
    @State private var denied = false
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("串流诊断").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("仅在本机保留最近 12 次连接的摘要。帧率均来自 Moonlight，部分统计在断开后才会写入。")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("渲染设备丢失时发送本机通知",isOn:Binding(get:{notifications},set:{ enabled in
                denied = false
                guard enabled else {notifications = false; return}
                Task { @MainActor in
                    let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) ?? false
                    notifications = allowed
                    denied = !allowed
                }
            }))
            if denied { Text("请在系统设置的通知中允许 wingames。").foregroundStyle(.orange) }
            if !controller.archiveWarning.isEmpty {Text(controller.archiveWarning).foregroundStyle(.orange)}
            Divider()
            if controller.history.isEmpty {
                ContentUnavailableView("暂无连接记录",systemImage:"chart.xyaxis.line",description:Text("用 wingames 建立一次串流后，这里会显示诊断信息。"))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        ForEach(controller.history) { item in
                            VStack(alignment:.leading,spacing:6) {
                                HStack {
                                    Image(systemName:item.failed ? "exclamationmark.triangle.fill" : "display")
                                        .foregroundStyle(item.failed ? Color.orange : Color.secondary)
                                    Text(item.when.formatted(date:.abbreviated,time:.standard)).font(.headline)
                                    Spacer()
                                    Text(item.title).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(item.text).font(.callout.monospacedDigit()).lineSpacing(3).textSelection(.enabled)
                                if item.failed {
                                    Text("发生设备丢失。建议更换渲染器后手动连接。错误条数不代表独立故障次数。").font(.caption).foregroundStyle(.orange)
                                }
                            }.padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
                        }
                    }
                }
            }
        }.padding(20).frame(width:490,height:520)
    }
}

enum StreamAlerts {
    static func deviceLost() {
        guard UserDefaults.standard.bool(forKey:"notifyGpuLoss") else {return}
        let content=UNMutableNotificationContent()
        content.title="wingames · 渲染设备丢失"
        content.body="已请求断开本地串流，未发送主机电源命令。请查看串流诊断。"
        content.sound = .default
        let request=UNNotificationRequest(identifier:UUID().uuidString, content:content, trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }
}
