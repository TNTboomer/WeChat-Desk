import SwiftUI
import AppKit
import ServiceManagement

@main struct WeChatDeskApp: App {
    @StateObject private var desk = Desk()
    var body: some Scene {
        Window("WeChat Desk", id:"main") {
            Home().environmentObject(desk).onAppear { desk.start() }
        }.defaultSize(width:1000,height:660)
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
        Button("一键启动所选") { desk.launchSelected() }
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
    case reader = "聊天记录", clients = "客户端", archive = "离线文件", automation = "定时启动", help = "使用说明"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .reader: return "bubble.left.and.bubble.right"
        case .clients: return "rectangle.stack"
        case .archive: return "tray.full"
        case .automation: return "clock"
        case .help: return "questionmark.circle"
        }
    }
}

struct Home: View {
    @EnvironmentObject var desk: Desk
    @State private var page: Page? = .reader
    @State private var readingClient: Client?
    @State private var confirm: Client?
    @State private var rename: Client?
    @State private var label = ""
    var body: some View {
        NavigationSplitView {
            List(selection:$page) {
                ForEach(Page.allCases) { item in
                    Label(item.rawValue,systemImage:item.symbol).tag(item)
                }
            }.listStyle(.sidebar)
            .safeAreaInset(edge:.bottom) {
                Label("仅在本机运行",systemImage:"lock").font(.caption).foregroundStyle(.secondary).padding()
            }.navigationSplitViewColumnWidth(min:148,ideal:172,max:210)
        } detail: {
            VStack(spacing:0) {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        switch page ?? .reader {
                        case .reader: ChatPane(initialSourceId: nil)
                        case .clients: clientsPage
                        case .archive: ArchivePane(client:readingClient).id(readingClient?.id)
                        case .automation: automation
                        case .help: HelpPane()
                        }
                    }.padding(24).frame(maxWidth:920,alignment:.leading).frame(maxWidth:.infinity)
                }
                Divider()
                HStack {
                    if desk.busy || desk.inspecting { ProgressView().controlSize(.small) }
                    Text(desk.message).lineLimit(1).help(desk.message)
                    Spacer()
                    Button("使用说明") { page = .help }.buttonStyle(.link)
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,20).frame(height:42)
            }.navigationTitle(page?.rawValue ?? "WeChat Desk")
            .toolbar {
                ToolbarItemGroup {
                    Button { desk.refresh() } label: { Label("检查状态",systemImage:"arrow.clockwise") }
                        .help("重新检查应用状态").disabled(desk.inspecting)
                    Button { desk.choose() } label: { Label("添加微信",systemImage:"plus") }
                        .help("添加已安装的微信应用").disabled(desk.busy)
                }
            }
        }.frame(minWidth:820,minHeight:540).tint(.teal)
        .alert("再打开一个实例？",isPresented:Binding(get:{ confirm != nil },set:{ if !$0 { confirm=nil } }),presenting:confirm) { c in
            Button("取消",role:.cancel) {}
            Button("打开") { desk.launch([c],newInstance:true) }
        } message: { _ in
            Text("同一应用多开可能会共享数据，建议使用独立的第二个微信应用。")
        }
        .sheet(item:$rename) { c in
            VStack(alignment:.leading,spacing:15) {
                Text("设置备注名称").font(.headline)
                TextField("例如 工作号",text:$label).textFieldStyle(.roundedBorder)
                Text("仅更改在本应用中的显示名称。").font(.callout).foregroundStyle(.secondary)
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
            }.padding(24).frame(width:360)
        }
    }
    private var clientsPage: some View {
        Group {
            HStack(spacing:16) {
                Image(systemName:"rectangle.stack.fill").font(.system(size:30)).foregroundStyle(.teal)
                VStack(alignment:.leading,spacing:5) {
                    Text("一键多开微信").font(.title2.bold())
                    Text("已选 \(desk.selected.count) 个  ·  运行中 \(desk.running.count) 个").foregroundStyle(.secondary)
                }
                Spacer()
                Button { desk.launchSelected() } label: { Label(desk.selected.count > 1 ? "全部启动" : "启动所选",systemImage:"play.fill") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(desk.selected.isEmpty || desk.busy).keyboardShortcut(.return,modifiers:[.command,.shift])
            }.padding(20).background(LinearGradient(colors:[.teal.opacity(0.16),.cyan.opacity(0.05)],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:16))
            HStack {
                Text("已识别的应用").font(.headline)
                Spacer()
                Button("重新扫描") { desk.scan() }.disabled(desk.busy)
                Button("手动添加…") { desk.choose() }.disabled(desk.busy)
            }
            if desk.clients.isEmpty {
                Text("尚未发现微信应用，可点击「手动添加…」选择。").foregroundStyle(.secondary)
            }
            ForEach(desk.clients) { c in row(c) }
        }
    }
    private func row(_ c: Client) -> some View {
        let running = desk.running.contains(c.path)
        let record = desk.checks[c.id] ?? Check()
        return HStack(spacing:13) {
            Toggle("选择 \(c.name)",isOn:Binding(get:{ c.selected },set:{ value in
                if let i=desk.clients.firstIndex(where:{ $0.id == c.id }) { desk.clients[i].selected=value }
            })).toggleStyle(.checkbox).labelsHidden().disabled(desk.busy)
            Image(nsImage:NSWorkspace.shared.icon(forFile:c.path)).resizable().frame(width:44,height:44)
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(c.name).font(.headline).lineLimit(1)
                    Text(running ? "运行中" : "未启动").font(.caption).foregroundColor(running ? .green : .secondary)
                }
                Text(c.bundle).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack {
                    Text(record.version)
                    Text(record.status.rawValue).foregroundColor(record.status == .signed ? .teal : record.status == .checking ? .secondary : .orange)
                }.font(.caption)
            }
            Spacer()
            Button("看记录") { page = .reader }
            Button(running ? "切换" : "启动") { desk.launch([c]) }.disabled(desk.busy)
            Menu {
                Button("设置备注…") { label=c.name; rename=c }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
                if running { Button("另开实例…") { confirm=c } }
                Divider()
                Button("从列表移除",role:.destructive) { desk.remove(c) }
            } label: { Image(systemName:"ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(desk.busy)
        }.padding(15).background(.background,in:RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(.secondary.opacity(0.16)))
    }
    private var time: Binding<Date> {
        Binding(get:{ Calendar.current.date(bySettingHour:desk.minute/60,minute:desk.minute%60,second:0,of:Date()) ?? Date() },
                set:{ let p=Calendar.current.dateComponents([.hour,.minute],from:$0)
                    desk.minute=(p.hour ?? 0)*60+(p.minute ?? 0) })
    }
    private var automation: some View {
        Group {
            Text("定时启动").font(.title.bold())
            GroupBox {
                VStack(alignment:.leading,spacing:16) {
                    Toggle("登录 Mac 时打开 WeChat Desk",isOn:Binding(get:{ desk.login == .enabled || desk.login == .requiresApproval },set:{ desk.setLogin($0) }))
                    if desk.login == .requiresApproval {
                        Button("打开系统设置，允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    Divider()
                    Toggle("打开时自动启动所选微信",isOn:$desk.openSelected)
                    Divider()
                    HStack {
                        Toggle("每天定时启动",isOn:$desk.daily)
                        Spacer()
                        DatePicker("启动时间",selection:time,displayedComponents:.hourAndMinute).labelsHidden().disabled(!desk.daily)
                    }
                }.toggleStyle(.switch).padding(15)
            }
            Text("当前勾选：\(desk.selected.isEmpty ? "无" : desk.selected.map(\.name).joined(separator:"、"))")
                .foregroundStyle(.secondary)
        }
    }
}
