import SwiftUI
import AppKit

@main struct WeChatDeskApp: App {
    @StateObject private var desk = Desk()

    var body: some Scene {
        Window("WeChat Desk", id: "main") {
            Home()
                .environmentObject(desk)
                .onAppear { desk.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandMenu("快捷") {
                Button("切换隐私打码") { desk.privacyMode.toggle() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("切换演示模式") { desk.demoMode.toggle() }
            }
        }

        Settings {
            HelpPane()
                .environmentObject(desk)
                .frame(minWidth: 580, minHeight: 500)
        }

        MenuBarExtra("WeChat Desk", systemImage: desk.aiGate.circuitBreakerTripped ? "hand.raised.fill" : "rectangle.stack") {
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
        Button(desk.aiGate.circuitBreakerTripped ? "恢复 AI 连接" : "AI 一键熔断") {
            if desk.aiGate.circuitBreakerTripped {
                desk.aiGate.resetCircuitBreaker()
            } else {
                desk.aiGate.tripCircuitBreaker()
            }
            desk.objectWillChange.send()
        }
        Button("隐私打码") { desk.privacyMode.toggle() }
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum Page: String, CaseIterable, Identifiable {
    case conversations = "对话"
    case memory = "记忆"
    case clones = "分身"
    case aiGate = "AI 闸门"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .conversations: return "bubble.left.and.bubble.right.fill"
        case .memory: return "sparkles"
        case .clones: return "square.stack.3d.down.right.fill"
        case .aiGate: return "lock.shield.fill"
        }
    }
}

struct Home: View {
    @EnvironmentObject var desk: Desk
    @State private var page: Page = .conversations
    @State private var jumpSourceId: String?
    @State private var jumpUsername: String?
    @State private var showMergeSheet = false
    @State private var showCommandK = false
    @State private var cmdQuery = ""
    @State private var confirmClone = false
    @State private var cloneName = ""
    @State private var cloneNote = ""
    @State private var cloning = false
    @State private var confirmResign: Client?
    @State private var rename: Client?
    @State private var label = ""

    private var demoArchive: DemoArchive {
        SyntheticArchiveGenerator.generate(messageCount: 5000)
    }

    func createNextClone() {
        guard let baseApp = desk.clients.first?.path else {
            cloneNote = "请先添加官方微信"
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
                desk.note("已创建独立分身：\(URL(fileURLWithPath: appPath).lastPathComponent)")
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
                // Minimal 4-tab floating Liquid Glass sidebar
                VStack(spacing: 6) {
                    Spacer().frame(height: 6)
                    ForEach(Array(Page.allCases.enumerated()), id: \.element.id) { idx, item in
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
                        .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                    }

                    Spacer()

                    // Command-K global search trigger
                    Button {
                        showCommandK = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.caption)
                            Text("搜索").font(.caption)
                            Spacer()
                            Text("⌘K").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("k", modifiers: .command)

                    // Unified data source capsule (bottom-left)
                    Menu {
                        Button("导入与合并历史备份…") { showMergeSheet = true }
                        Toggle("演示模式（模拟数据）", isOn: $desk.demoMode)
                        Divider()
                        Button("打开偏好设置…") {
                            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(desk.demoMode ? Color.indigo : Color.teal)
                                .frame(width: 7, height: 7)
                            Text(desk.demoMode ? "演示档案" : "本地金库")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(width: 162)
                .liquidCard(cornerRadius: 24)
                .padding(.leading, 14)
                .padding(.vertical, 14)

                // Main workspace
                Group {
                    if desk.demoMode && page == .conversations {
                        demoConversationsView
                    } else {
                        switch page {
                        case .conversations:
                            ChatPane(initialSourceId: jumpSourceId, initialUsername: jumpUsername)
                                .id("\(jumpSourceId ?? "")-\(jumpUsername ?? "")")
                        case .memory:
                            InsightsPane { sid, uname in
                                jumpSourceId = sid
                                jumpUsername = uname
                                page = .conversations
                            }
                        case .clones:
                            clientsPage
                        case .aiGate:
                            AIGatewayPane()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, 26)
        }
        .frame(minWidth: 900, minHeight: 600)
        .tint(.teal)
        .sheet(isPresented: $showMergeSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("导入与合并历史备份").font(.headline)
                    Spacer()
                    Button("关闭") { showMergeSheet = false }.subtleGlassButton()
                }
                .padding([.top, .horizontal], 18)
                MergePane()
            }
            .frame(minWidth: 740, minHeight: 540)
        }
        .sheet(isPresented: $showCommandK) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索记忆，例如：西湖 type:link since:30d", text: $cmdQuery)
                        .textFieldStyle(.plain)
                        .font(.title3)
                }
                .padding(12)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                let parsed = MemoryQuery.parse(cmdQuery)
                HStack(spacing: 8) {
                    if let f = parsed.fromContact { tag("联系人: \(f)") }
                    if let c = parsed.inChat { tag("会话: \(c)") }
                    if let t = parsed.typeFilter { tag("类型: \(t)") }
                    if parsed.sinceUnix != nil { tag("已限定时间窗") }
                    Spacer()
                    Button("关闭") { showCommandK = false }.subtleGlassButton()
                }
                let demoMatches = demoArchive.messages.filter {
                    let q = parsed.keywords.joined(separator: " ").lowercased()
                    return q.isEmpty || $0.body.lowercased().contains(q)
                }.prefix(8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(demoMatches)) { m in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.chatName).font(.caption.bold())
                                    Text(m.body).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .padding(20)
            .frame(width: 560, height: 380)
        }
        .sheet(isPresented: $confirmClone) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新建独立分身").font(.headline)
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
            Text("仅使用本机持久签名重新校验，不影响聊天数据。")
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

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(.teal)
            .background(Color.teal.opacity(0.14), in: Capsule())
    }

    private var demoConversationsView: some View {
        let demo = demoArchive
        return VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("演示档案（5,000 条模拟对话）").font(.title3.bold())
                    Text("完全合成数据，不含任何真实聊天记录").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("退出演示") { desk.demoMode = false }.subtleGlassButton()
            }
            .padding(18)
            .liquidCard()

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(demo.messages.prefix(60)) { m in
                        HStack(spacing: 12) {
                            MonogramAvatar(name: m.chatName, size: 34, masked: desk.privacyMode)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.chatName).font(.subheadline.bold())
                                    Text("· \(m.senderName)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Text(m.body).font(.callout).foregroundStyle(.primary)
                                if !m.subtitle.isEmpty {
                                    Text(m.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .padding(12)
            .liquidCard(cornerRadius: 22)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
    }

    private var clientsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("分身工作台").font(.title2.bold())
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
                                if running { Circle().fill(Color.green).frame(width: 7, height: 7) }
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
