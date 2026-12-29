import SwiftUI
import AppKit
import ServiceManagement

@main struct WeChatDeskApp: App {
    @StateObject private var desk = Desk()
    var body: some Scene {
        Window("WeChat Desk", id:"main") {
            Home().environmentObject(desk).onAppear { desk.start() }
        }.defaultSize(width:960,height:620)
        MenuBarExtra("WeChat Desk",systemImage:"rectangle.stack") {
            QuickMenu().environmentObject(desk)
        }
    }
}

struct QuickMenu: View {
    @EnvironmentObject var desk: Desk
    @Environment(\.openWindow) var open
    var body: some View {
        Button("显示 WeChat Desk") {
            open(id:"main")
            NSApp.activate(ignoringOtherApps:true)
        }
        Divider()
        Button("启动所选客户端") { desk.launchSelected() }
            .disabled(desk.busy || desk.selected.isEmpty)
        ForEach(desk.clients) { c in
            Button((desk.running.contains(c.path) ? "切换到 " : "启动 ") + c.name) { desk.launch([c]) }
                .disabled(desk.busy)
        }
        Divider()
        Button("退出 WeChat Desk") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum Page: String, CaseIterable, Identifiable {
    case clients = "客户端", decrypt = "解密中心", reader = "聊天阅读", archive = "离线备份", automation = "自动运行", history = "活动记录"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .clients: return "rectangle.stack"
        case .decrypt: return "key.fill"
        case .reader: return "bubble.left.and.bubble.right"
        case .archive: return "tray.full"
        case .automation: return "clock"
        case .history: return "list.bullet.rectangle"
        }
    }
}

struct Home: View {
    @EnvironmentObject var desk: Desk
    @State private var page: Page? = .clients
    @State private var readingClient: Client?
    @State private var activeSourceId: String?
    @State private var confirm: Client?
    @State private var rename: Client?
    @State private var label = ""
    var body: some View {
        NavigationSplitView {
            List(selection:$page) {
                Section("工作台") {
                    ForEach(Page.allCases) { item in
                        Label(item.rawValue,systemImage:item.symbol).tag(item)
                    }
                }
            }.listStyle(.sidebar)
            .safeAreaInset(edge:.bottom) {
                Label("仅在本机运行",systemImage:"lock").font(.caption).foregroundStyle(.secondary).padding()
            }.navigationSplitViewColumnWidth(min:155,ideal:184,max:225)
        } detail: {
            VStack(spacing:0) {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        switch page ?? .clients {
                        case .clients: clientsPage
                        case .decrypt: DecryptPane { src in activeSourceId = src.sourceId; page = .reader }
                        case .reader: ChatPane(initialSourceId: activeSourceId)
                        case .automation: automation
                        case .archive: ArchivePane(client:readingClient).id(readingClient?.id)
                        case .history: history
                        }
                    }.padding(24).frame(maxWidth:840,alignment:.leading).frame(maxWidth:.infinity)
                }
                Divider()
                HStack {
                    if desk.busy || desk.inspecting { ProgressView().controlSize(.small) }
                    Text(desk.message).lineLimit(2).help(desk.message)
                    Spacer()
                    Button("查看记录") { page = .history }.buttonStyle(.link)
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,20).frame(height:46)
            }.navigationTitle(page?.rawValue ?? "WeChat Desk")
            .toolbar {
                ToolbarItemGroup {
                    Button { desk.refresh() } label: { Label("检查签名",systemImage:"arrow.clockwise") }
                        .help("重新检查签名").disabled(desk.inspecting)
                    Button { desk.choose() } label: { Label("添加应用",systemImage:"plus") }
                        .help("选择已安装的客户端").disabled(desk.busy)
                }
            }
        }.frame(minWidth:790,minHeight:500).tint(.teal)
        .alert("请求另开一个实例？",isPresented:Binding(get:{ confirm != nil },set:{ if !$0 { confirm=nil } }),presenting:confirm) { c in
            Button("取消",role:.cancel) {}
            Button("请求打开") { desk.launch([c],newInstance:true) }
        } message: { _ in
            Text("同一应用的实例可能共享账号数据，也可能自行退出。需要保持隔离时，请使用两个已配置独立存储的客户端。")
        }
        .sheet(item:$rename) { c in
            VStack(alignment:.leading,spacing:15) {
                Text("设置本机备注").font(.headline)
                TextField("例如 工作号",text:$label).textFieldStyle(.roundedBorder)
                Text("仅更改此处的显示名称，不修改应用或微信账号。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { rename=nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        if let i=desk.clients.firstIndex(where:{ $0.id == c.id }) {
                            desk.clients[i].name=String(label.trimmingCharacters(in:.whitespacesAndNewlines).prefix(32))
                        }
                        rename=nil
                    }.keyboardShortcut(.defaultAction).disabled(label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width:380)
        }
    }
    private var clientsPage: some View {
        Group {
            HStack(spacing:16) {
                Image(systemName:"rectangle.stack.fill").font(.system(size:32)).foregroundStyle(.teal)
                VStack(alignment:.leading,spacing:6) {
                    Text("一起打开工作和个人微信").font(.title2.bold())
                    Text("已选 \(desk.selected.count) 个  ·  运行中 \(desk.running.count) 个").foregroundStyle(.secondary)
                }
                Spacer()
                Button { desk.launchSelected() } label: { Label(desk.selected.count > 1 ? "一键启动 \(desk.selected.count) 个" : "启动所选",systemImage:"play.fill") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(desk.selected.isEmpty || desk.busy).keyboardShortcut(.return,modifiers:[.command,.shift])
            }.padding(21).background(LinearGradient(colors:[.teal.opacity(0.17),.cyan.opacity(0.05)],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:18))
            if desk.clients.count < 2 {
                Text("双开需要安装两份标识不同的微信。已安装？点「手动添加」选择第二份应用。").foregroundStyle(.secondary)
            }
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text("解密、读取与导出").font(.headline)
                    Text("多签名多微信 & 同签名多账号独立管理：按目标 PID 抓取密钥、一键解密、气泡预览及 JSONL/CSV/TXT/HTML 导出。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
                Button("解密中心") { page = .decrypt }.buttonStyle(.borderedProminent)
                Button("聊天阅读") { page = .reader }
                Button("离线备份") { readingClient=nil; page = .archive }
            }.padding(14).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            HStack {
                Text("已添加的应用").font(.headline)
                Spacer()
                Button("扫描应用程序") { desk.scan() }.disabled(desk.busy)
                Button("手动添加…") { desk.choose() }.disabled(desk.busy)
            }
            if desk.clients.isEmpty {
                Text("尚未添加客户端。用右上角的加号选择已安装的微信应用。").foregroundStyle(.secondary)
            }
            ForEach(desk.clients) { c in row(c) }
            Text("勾选的应用会参与一键启动和定时任务，已运行的会跳过。运行状态仅代表应用进程。请在各客户端内确认账号和存储隔离。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let time=desk.lastChecked {
                Label("上次检查  " + time.formatted(date:.omitted,time:.shortened),systemImage:"checkmark.shield").foregroundStyle(.secondary).font(.caption)
            }
        }
    }
    private func row(_ c: Client) -> some View {
        let running = desk.running.contains(c.path)
        let record = desk.checks[c.id] ?? Check()
        return HStack(spacing:13) {
            Toggle("选择 \(c.name)",isOn:Binding(get:{ c.selected },set:{ value in
                if let i=desk.clients.firstIndex(where:{ $0.id == c.id }) { desk.clients[i].selected=value }
            })).toggleStyle(.checkbox).labelsHidden().disabled(desk.busy)
            Image(nsImage:NSWorkspace.shared.icon(forFile:c.path)).resizable().frame(width:46,height:46)
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(c.name).font(.headline).lineLimit(1)
                    Text(running ? "运行中" : "未启动").font(.caption).foregroundColor(running ? .green : .secondary)
                }
                Text(c.bundle).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    Text(record.version)
                    Text(record.status.rawValue).foregroundColor(record.status == .signed ? .teal : record.status == .checking ? .secondary : .orange)
                }.font(.caption).help(record.signer)
            }
            Spacer()
            Button("记录") {
                if desk.backupPaths[c.id] == nil { desk.chooseBackup(for:c) }
                if desk.backupPaths[c.id] != nil { readingClient=c; page = .archive }
            }.disabled(desk.exporting)
            Button(running ? "切换" : "启动") { desk.launch([c]) }.disabled(desk.busy)
            Menu {
                Button("选择记录文件或备份目录…") { desk.chooseBackup(for:c) }
                Button("设置备注…") { label=c.name; rename=c }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
                if running { Button("请求新实例…") { confirm=c } }
                Divider()
                Button("从列表移除",role:.destructive) { desk.remove(c) }
            } label: { Image(systemName:"ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(desk.busy)
        }.padding(16).background(.background,in:RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(.secondary.opacity(0.18))).help(c.path)
    }
    private var time: Binding<Date> {
        Binding(get:{ Calendar.current.date(bySettingHour:desk.minute/60,minute:desk.minute%60,second:0,of:Date()) ?? Date() },
                set:{ let p=Calendar.current.dateComponents([.hour,.minute],from:$0)
                    desk.minute=(p.hour ?? 0)*60+(p.minute ?? 0) })
    }
    private var automation: some View {
        Group {
            Text("自动运行").font(.largeTitle.bold())
            GroupBox {
                VStack(alignment:.leading,spacing:16) {
                    Toggle("登录 Mac 时打开 WeChat Desk",isOn:Binding(get:{ desk.login == .enabled || desk.login == .requiresApproval },set:{ desk.setLogin($0) }))
                    if desk.login == .requiresApproval {
                        Button("打开系统设置，允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    Divider()
                    Toggle("打开 WeChat Desk 时启动所选客户端",isOn:$desk.openSelected)
                    Divider()
                    HStack {
                        Toggle("每天启动所选客户端",isOn:$desk.daily)
                        Spacer()
                        DatePicker("启动时间",selection:time,displayedComponents:.hourAndMinute).labelsHidden().disabled(!desk.daily)
                    }
                }.toggleStyle(.switch).padding(15)
            }
            Text("当前选择").font(.headline)
            Text(desk.selected.isEmpty ? "尚未选择客户端" : desk.selected.map(\.name).joined(separator:"、"))
            Text("按本机时间运行。请保持工具在菜单栏运行，Mac 睡眠或退出时错过的任务不会补跑。每 30 分钟以及启动应用前检查签名，验证失败会跳过该应用。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    private var history: some View {
        Group {
            HStack {
                Text("本次运行").font(.title.bold())
                Spacer()
                Button("在访达中显示日志") {
                    NSWorkspace.shared.activateFileViewerSelecting([DeskLog.fileURL])
                }
                Button("清空") { desk.log.removeAll(); desk.message="已清空记录" }
            }
            Text("内存保留最近 35 条；持久化元数据日志（不含聊天正文与密钥）保存于 \(DeskLog.fileURL.path)。")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            ForEach(Array(desk.log.enumerated()),id:\.offset) { _,entry in
                Text(entry).monospacedDigit().textSelection(.enabled)
                Divider()
            }
        }
    }
}
