import SwiftUI
import AppKit

@main struct WeChatDeskApp: App {
    @StateObject private var desk = Desk()
    var body: some Scene {
        Window("WeChat Desk", id: "main") {
            Home().environmentObject(desk).onAppear { desk.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)
        .commands {
            CommandMenu("快捷") {
                Button("切换隐私打码") { desk.privacyMode.toggle() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
        MenuBarExtra("WeChat Desk", systemImage: "rectangle.stack") {
            QuickMenu().environmentObject(desk)
        }
    }
}

struct QuickMenu: View {
    @EnvironmentObject var desk: Desk
    @Environment(\.openWindow) var open
    var body: some View {
        Button("显示窗口") {
            open(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("一键多开") { desk.launchSelected() }
            .disabled(desk.busy || desk.selected.isEmpty)
        ForEach(desk.clients) { c in
            Button((desk.running.contains(c.path) ? "切换到 " : "启动 ") + c.name) { desk.launch([c]) }
                .disabled(desk.busy)
        }
        Divider()
        Button("隐私打码") { desk.privacyMode.toggle() }
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum Page: String, CaseIterable, Identifiable {
    case chat = "聊天", insights = "回顾", clients = "多开", merge = "合并", settings = "设置"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .insights: return "sparkles"
        case .clients: return "square.stack.3d.down.right.fill"
        case .merge: return "arrow.triangle.merge"
        case .settings: return "gearshape.fill"
        }
    }
}

struct Home: View {
    @EnvironmentObject var desk: Desk
    @State private var page: Page? = .chat
    @State private var jumpSourceId: String?
    @State private var jumpUsername: String?
    @State private var confirmClone = false
    @State private var cloneName = ""
    @State private var cloneNote = ""
    @State private var cloning = false
    @State private var confirmResign: Client?
    @State private var rename: Client?
    @State private var label = ""

    func createNextClone() {
        guard let baseApp = desk.clients.first?.path else {
            cloneNote = "请先添加原版微信"
            return
        }
        cloning = true
        cloneNote = "正在创建独立分身…"
        let customName = cloneName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { () -> String in
                    let (_, bid, dest) = try SourceInspector.nextCloneSlot()
                    let name = customName.isEmpty ? URL(fileURLWithPath: dest).deletingPathExtension().lastPathComponent : customName
                    return try SourceInspector.createClone(sourceApp: baseApp, destApp: dest, bundleId: bid, displayName: name)
                }
            }.value
            cloning = false
            switch res {
            case .success(let appPath):
                cloneNote = "已创建并签名"
                desk.scan()
                desk.note("已创建独立微信：\(URL(fileURLWithPath: appPath).lastPathComponent)")
            case .failure(let err):
                cloneNote = err.localizedDescription
            }
        }
    }

    func renewSignature(_ c: Client) {
        cloning = true
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.resignClone(appPath: c.path) }
            }.value
            cloning = false
            switch res {
            case .success:
                desk.refresh()
                desk.note("已续签 \(c.name)")
            case .failure(let err):
                cloneNote = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    var body: some View {
        ZStack {
            AmbientBackdrop()
            HStack(spacing: 0) {
                // Floating Liquid Glass Sidebar
                VStack(spacing: 6) {
                    Spacer().frame(height: 6)
                    ForEach(Page.allCases) { item in
                        let selected = page == item
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { page = item }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol)
                                    .font(.callout)
                                    .frame(width: 20)
                                    .foregroundStyle(selected ? .white : .secondary)
                                Text(item.rawValue)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : .primary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                selected ? Color.teal : Color.clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Label("本地离线", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(width: 150)
                .liquidCard(cornerRadius: 24)
                .padding(.leading, 14)
                .padding(.vertical, 14)

                // Main workspace
                Group {
                    switch page ?? .chat {
                    case .chat:
                        ChatPane(initialSourceId: jumpSourceId, initialUsername: jumpUsername)
                            .id("\(jumpSourceId ?? "")-\(jumpUsername ?? "")")
                    case .insights:
                        InsightsPane { sid, uname in
                            jumpSourceId = sid
                            jumpUsername = uname
                            page = .chat
                        }
                    case .clients:
                        clientsPage
                    case .merge:
                        MergePane()
                    case .settings:
                        HelpPane()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, 26)
        }
        .frame(minWidth: 880, minHeight: 580)
        .tint(.teal)
        .sheet(isPresented: $confirmClone) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新建独立微信").font(.headline)
                TextField("名称（可留空自动命名）", text: $cloneName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { confirmClone = false }
                    Button("创建并签名") {
                        confirmClone = false
                        createNextClone()
                    }.primaryGlassButton()
                }
            }.padding(22).frame(width: 340)
        }
        .alert("续签 \(confirmResign?.name ?? "")？",
               isPresented: Binding(get: { confirmResign != nil }, set: { if !$0 { confirmResign = nil } }),
               presenting: confirmResign) { c in
            Button("取消", role: .cancel) {}
            Button("续签") { renewSignature(c) }
        } message: { _ in
            Text("仅重新写入本机签名，不影响聊天数据。")
        }
        .sheet(item: $rename) { c in
            VStack(alignment: .leading, spacing: 14) {
                Text("备注名称").font(.headline)
                TextField("例如 工作号", text: $label).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { rename = nil }
                    Button("保存") {
                        if let i = desk.clients.firstIndex(where: { $0.id == c.id }) {
                            desk.clients[i].name = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
                        }
                        rename = nil
                    }.primaryGlassButton()
                }
            }.padding(22).frame(width: 320)
        }
    }

    private var clientsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("一键多开").font(.title2.bold())
                        Text("已选 \(desk.selected.count) · 运行中 \(desk.running.count)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        cloneName = ""
                        confirmClone = true
                    } label: {
                        Label("新建分身", systemImage: "plus.square.on.square")
                    }
                    .subtleGlassButton()
                    .disabled(cloning)

                    Button { desk.launchSelected() } label: {
                        Label("全部启动", systemImage: "play.fill")
                    }
                    .primaryGlassButton()
                    .controlSize(.large)
                    .disabled(desk.selected.isEmpty || desk.busy)
                }
                .padding(22)
                .liquidCard()

                if cloning || !cloneNote.isEmpty {
                    HStack(spacing: 8) {
                        if cloning { ProgressView().controlSize(.small) }
                        Text(cloneNote).font(.caption).foregroundStyle(.secondary)
                    }
                }

                ForEach(desk.clients) { c in
                    let running = desk.running.contains(c.path)
                    let record = desk.checks[c.id] ?? Check()
                    let isClone = c.bundle != "com.tencent.xinWeChat"
                    HStack(spacing: 14) {
                        Toggle("", isOn: Binding(get: { c.selected }, set: { val in
                            if let i = desk.clients.firstIndex(where: { $0.id == c.id }) { desk.clients[i].selected = val }
                        }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()

                        Image(nsImage: NSWorkspace.shared.icon(forFile: c.path))
                            .resizable()
                            .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(c.name).font(.headline)
                                if running {
                                    Circle().fill(Color.green).frame(width: 7, height: 7)
                                }
                            }
                            HStack(spacing: 8) {
                                if !record.version.isEmpty { Text(record.version) }
                                Text(record.status.rawValue)
                                    .foregroundStyle(record.status.ok ? Color.teal : Color.orange)
                            }
                            .font(.caption)
                        }
                        Spacer()
                        if isClone {
                            if record.status.ok {
                                Button("续签") { confirmResign = c }
                                    .subtleGlassButton()
                                    .disabled(cloning)
                            } else {
                                Button("续签") { confirmResign = c }
                                    .primaryGlassButton()
                                    .disabled(cloning)
                            }
                        }
                        Button(running ? "切换" : "启动") { desk.launch([c]) }
                            .subtleGlassButton()
                        Menu {
                            Button("备注名称…") { label = c.name; rename = c }
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
                            Divider()
                            Button("移除", role: .destructive) { desk.remove(c) }
                        } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    .padding(16)
                    .liquidCard(cornerRadius: 18)
                }
            }
            .padding(24)
        }
    }
}
