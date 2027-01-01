import SwiftUI
import AppKit

struct ChatPane: View {
    let initialSourceId: String?
    let initialUsername: String?
    @EnvironmentObject var desk: Desk
    @FocusState private var searchFocused: Bool

    @State private var sources = [SourceRecord]()
    @State private var selectedSourceId = ""
    @State private var store: LocalStore?
    @State private var conversations = [ConversationItem]()
    @State private var selectedConv: ConversationItem?
    @State private var messages = [ChatMessageItem]()
    @State private var convQuery = ""
    @State private var msgQuery = ""
    @State private var kindFilter = "all"
    @State private var pageLimit = 100
    @State private var fmtHTML = true
    @State private var fmtTXT = true
    @State private var fmtCSV = true
    @State private var fmtJSONL = true
    @State private var busy = false
    @State private var toast = ""
    @State private var confirmUnlock: SourceRecord?
    @State private var showExportSheet = false
    @State private var exportAll = false
    @State private var anonymizeAI = false
    @State private var renameSource: SourceRecord?
    @State private var renameText = ""
    @State private var searchTask: Task<Void, Never>?

    private var selectedSource: SourceRecord? {
        sources.first(where: { $0.sourceId == selectedSourceId })
    }

    private func label(for src: SourceRecord) -> String {
        let clientName = desk.clients.first(where: { $0.bundle == src.bundleId })?.name
        return src.friendlyName(customLabels: desk.accountLabels, clientName: clientName)
    }

    private func appPath(for bundleId: String) -> String? {
        desk.clients.first(where: { $0.bundle == bundleId })?.path
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if toast == text { toast = "" }
        }
    }

    func reload(keepSelection: Bool = true) {
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.scan().0 }
            }.value
            switch result {
            case .success(let list):
                sources = list
                if let initId = initialSourceId, !keepSelection, list.contains(where: { $0.sourceId == initId }) {
                    selectedSourceId = initId
                } else if !list.contains(where: { $0.sourceId == selectedSourceId }) {
                    selectedSourceId = list.first(where: { $0.cache?.ready == true })?.sourceId
                        ?? list.first(where: { $0.keyAudit.hasKey })?.sourceId
                        ?? list.first?.sourceId
                        ?? ""
                }
                openStoreForSelection(jumpUsername: keepSelection ? nil : initialUsername)
            case .failure(let err):
                showToast(err.localizedDescription)
            }
        }
    }

    func openStoreForSelection(jumpUsername: String? = nil) {
        guard let src = selectedSource, let cdir = src.cache?.cacheDir, src.cache?.ready == true else {
            store = nil
            conversations = []
            selectedConv = nil
            messages = []
            return
        }
        store = LocalStore(cacheDir: URL(fileURLWithPath: cdir), accountId: src.accountId)
        loadConversations(jumpUsername: jumpUsername)
    }

    func loadConversations(jumpUsername: String? = nil) {
        guard let s = store else { return }
        let q = convQuery, k = kindFilter
        Task {
            let list = await Task.detached(priority: .userInitiated) {
                s.conversations(query: q, kind: k)
            }.value
            conversations = list
            if let jump = jumpUsername, let target = list.first(where: { $0.username == jump }) {
                selectConversation(target)
            } else if let cur = selectedConv, let updated = list.first(where: { $0.username == cur.username }) {
                selectConversation(updated, resetLimit: false)
            } else if let first = list.first {
                selectConversation(first)
            } else {
                selectedConv = nil
                messages = []
            }
        }
    }

    func selectConversation(_ conv: ConversationItem, resetLimit: Bool = true) {
        selectedConv = conv
        if resetLimit { pageLimit = 100 }
        guard let s = store else { return }
        let q = msgQuery, lim = pageLimit, uname = conv.username
        Task {
            let rows = await Task.detached(priority: .userInitiated) {
                s.messages(username: uname, query: q, limit: lim)
            }.value
            if selectedConv?.username == uname {
                messages = rows
            }
        }
    }

    func loadOlder() {
        guard let conv = selectedConv else { return }
        pageLimit += 120
        selectConversation(conv, resetLimit: false)
    }

    func triggerUnlock(_ src: SourceRecord) {
        if src.keyAudit.hasKey { performUnlock(src) }
        else { confirmUnlock = src }
    }

    func performUnlock(_ src: SourceRecord) {
        busy = true
        let path = appPath(for: src.bundleId)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.unlock(sourceId: src.sourceId, appPath: path) }
            }.value
            busy = false
            switch result {
            case .success(let captured):
                showToast(captured ? "已授权并同步最新记录" : "已同步最新记录")
                desk.note(captured ? "已完成授权" : "已更新记录")
                reload()
            case .failure(let err):
                showToast(err.localizedDescription)
                desk.note(err.localizedDescription)
            }
        }
    }

    func copyText(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(note)
    }

    func copyForAI(anonymize: Bool? = nil) {
        guard let conv = selectedConv, !messages.isEmpty else { return }
        let mask = anonymize ?? anonymizeAI
        let mdRaw = LocalStore.formatMarkdownForAI(conversation: conv.displayName, messages: messages, anonymize: mask)
        if mask {
            let pii = PIIPseudonymizer(sessionConsistent: true)
            let res = pii.redact(mdRaw)
            copyText(res.text, note: "已隐去 \(res.count) 处敏感信息并复制")
        } else {
            copyText(mdRaw, note: "已复制给 AI")
        }
    }

    func runExport() {
        guard let src = selectedSource else { return }
        var formats = [String]()
        if fmtHTML { formats.append("html") }
        if fmtTXT { formats.append("txt") }
        if fmtCSV { formats.append("csv") }
        if fmtJSONL { formats.append("jsonl") }
        guard !formats.isEmpty else { return }
        showExportSheet = false

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        busy = true
        let sid = src.sourceId, user = exportAll ? nil : selectedConv?.username, q = msgQuery
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.exportMulti(sourceId: sid, username: user, formats: formats, outputDir: dir, query: q) }
            }.value
            busy = false
            switch result {
            case .success(let (count, _, urls)):
                showToast("已导出 \(count) 条")
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            case .failure(let err):
                showToast(err.localizedDescription)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Floating glass top bar
            HStack(spacing: 10) {
                if !sources.isEmpty {
                    Menu {
                        ForEach(sources) { src in
                            Button {
                                selectedSourceId = src.sourceId
                            } label: {
                                Label(label(for: src), systemImage: src.sourceId == selectedSourceId ? "checkmark" : "person.crop.circle")
                            }
                        }
                        if let cur = selectedSource {
                            Divider()
                            Button("重命名当前账号…") {
                                renameText = label(for: cur)
                                renameSource = cur
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            MonogramAvatar(name: selectedSource.map(label(for:)) ?? "微", size: 26, masked: desk.privacyMode)
                            Text(selectedSource.map(label(for:)) ?? "选择账号")
                                .font(.subheadline.weight(.semibold))
                                .privacyMask(desk.privacyMode)
                            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .menuStyle(.borderlessButton)
                    .liquidCapsule()
                }

                Spacer()

                if !toast.isEmpty {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .liquidCapsule(interactive: false)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }

                Button { desk.privacyMode.toggle() } label: {
                    Image(systemName: desk.privacyMode ? "eye.slash.fill" : "eye")
                }
                .subtleGlassButton()
                .help("隐私打码 (⌘⇧P)")

                if let src = selectedSource {
                    Button { triggerUnlock(src) } label: {
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(src.cache?.ready == true ? "更新" : "一键解密", systemImage: src.cache?.ready == true ? "arrow.clockwise" : "lock.open.fill")
                        }
                    }
                    .primaryGlassButton()
                    .disabled(busy)
                }

                if selectedSource?.cache?.ready == true {
                    Button { copyForAI() } label: {
                        Image(systemName: "sparkles")
                    }
                    .subtleGlassButton()
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .help("复制给 AI (⌘⇧C)")
                    .disabled(selectedConv == nil || messages.isEmpty)

                    Button {
                        exportAll = (selectedConv == nil)
                        showExportSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .subtleGlassButton()
                    .help("导出")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if sources.isEmpty {
                centeredAction(icon: "lock.shield", title: "未发现本机微信", actionTitle: "重新扫描") {
                    reload(keepSelection: false)
                }
            } else if let src = selectedSource, src.cache?.ready != true {
                centeredAction(icon: "lock.open.desktopcomputer", title: label(for: src), actionTitle: busy ? "正在处理…" : "一键解密") {
                    triggerUnlock(src)
                }
            } else {
                chatWorkspace
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: toast)
        .onAppear { reload(keepSelection: initialSourceId == nil) }
        .onChange(of: selectedSourceId) { _ in openStoreForSelection() }
        .onChange(of: convQuery) { _ in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 160_000_000)
                if !Task.isCancelled { loadConversations() }
            }
        }
        .onChange(of: msgQuery) { _ in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 160_000_000)
                if !Task.isCancelled, let c = selectedConv { selectConversation(c) }
            }
        }
        .onChange(of: kindFilter) { _ in loadConversations() }
        .alert("需要重启一次以授权",
               isPresented: Binding(get: { confirmUnlock != nil }, set: { if !$0 { confirmUnlock = nil } }),
               presenting: confirmUnlock) { src in
            Button("取消", role: .cancel) {}
            Button("继续") { performUnlock(src) }
        } message: { src in
            Text("仅短暂重启 \(label(for: src))，另一个微信保持在线。")
        }
        .sheet(item: $renameSource) { src in
            VStack(alignment: .leading, spacing: 14) {
                Text("备注昵称").font(.headline)
                TextField("例如 工作号", text: $renameText).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { renameSource = nil }
                    Button("保存") {
                        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { desk.accountLabels.removeValue(forKey: src.sourceId) }
                        else { desk.accountLabels[src.sourceId] = trimmed }
                        renameSource = nil
                    }.primaryGlassButton()
                }
            }.padding(22).frame(width: 320)
        }
        .sheet(isPresented: $showExportSheet) {
            VStack(alignment: .leading, spacing: 16) {
                Text("导出").font(.headline)
                Picker("", selection: $exportAll) {
                    Text(selectedConv.map { $0.displayName } ?? "当前会话").tag(false).disabled(selectedConv == nil)
                    Text("全部会话").tag(true)
                }
                .pickerStyle(.segmented)
                HStack(spacing: 16) {
                    Toggle("HTML", isOn: $fmtHTML)
                    Toggle("TXT", isOn: $fmtTXT)
                    Toggle("CSV", isOn: $fmtCSV)
                    Toggle("JSONL", isOn: $fmtJSONL)
                }.toggleStyle(.checkbox)
                Toggle("复制给 AI 时自动脱敏", isOn: $anonymizeAI).toggleStyle(.switch)
                HStack {
                    Spacer()
                    Button("取消") { showExportSheet = false }
                    Button("选择位置") { runExport() }
                        .primaryGlassButton()
                        .disabled(!(fmtHTML || fmtTXT || fmtCSV || fmtJSONL))
                }
            }.padding(22).frame(width: 400)
        }
    }

    private func centeredAction(icon: String, title: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 44, weight: .light)).foregroundStyle(.teal)
            Text(title).font(.title2.weight(.semibold))
            Button(actionTitle, action: action)
                .primaryGlassButton()
                .controlSize(.large)
                .disabled(busy)
        }
        .padding(48)
        .liquidCard(cornerRadius: 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var chatWorkspace: some View {
        HStack(spacing: 14) {
            // Left floating glass conversation list
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    TextField("搜索", text: $convQuery).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.primary.opacity(0.05), in: Capsule())

                Picker("", selection: $kindFilter) {
                    Text("全部").tag("all")
                    Text("好友").tag("friend")
                    Text("群聊").tag("group")
                    Text("号").tag("official")
                }
                .pickerStyle(.segmented)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(conversations) { conv in
                            let active = conv.username == selectedConv?.username
                            Button { selectConversation(conv) } label: {
                                HStack(spacing: 10) {
                                    MonogramAvatar(name: conv.displayName, size: 38, masked: desk.privacyMode)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(conv.displayName)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                                .privacyMask(desk.privacyMode)
                                            Spacer()
                                            if let latest = conv.latestTimeIso {
                                                Text(String(latest.prefix(10)).suffix(5))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Text(conv.lastSummary ?? "\(conv.messageCount) 条")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .privacyMask(desk.privacyMode)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(active ? Color.teal.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(12)
            .frame(width: 274)
            .liquidCard(cornerRadius: 22)

            // Right floating glass bubble stream
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if let conv = selectedConv {
                        MonogramAvatar(name: conv.displayName, size: 30, masked: desk.privacyMode)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(conv.displayName)
                                .font(.headline)
                                .lineLimit(1)
                                .privacyMask(desk.privacyMode)
                            Text("\(conv.messageCount) 条")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                        TextField("搜索消息", text: $msgQuery)
                            .textFieldStyle(.plain)
                            .frame(width: 145)
                            .focused($searchFocused)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.primary.opacity(0.05), in: Capsule())

                    Button("") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().opacity(0.35)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if let conv = selectedConv, messages.count < conv.messageCount, msgQuery.isEmpty {
                                Button("加载更早") { loadOlder() }
                                    .subtleGlassButton()
                                    .controlSize(.small)
                                    .frame(maxWidth: .infinity)
                                    .padding(.bottom, 4)
                            }
                            ForEach(Array(messages.enumerated()), id: \.element.id) { idx, m in
                                let prevDay = idx > 0 ? String(messages[idx - 1].time.prefix(10)) : ""
                                let curDay = String(m.time.prefix(10))
                                if curDay != prevDay {
                                    datePill(InsightsEngine.dateDividerLabel(iso: m.time))
                                }
                                messageRow(m)
                                    .id(m.id)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: selectedConv?.username) { _ in
                        if let lastId = messages.last?.id {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                    .onChange(of: messages.last?.id) { lastId in
                        if let lastId, pageLimit <= 100 {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(lastId, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .liquidCard(cornerRadius: 22)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
    }

    private func datePill(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(.primary.opacity(0.05), in: Capsule())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    @ViewBuilder
    private func messageRow(_ m: ChatMessageItem) -> some View {
        let p = m.parsed
        if p?.style == .system {
            Text(m.text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .privacyMask(desk.privacyMode)
        } else {
            VStack(alignment: m.isSelf ? .trailing : .leading, spacing: 3) {
                Text("\(m.isSelf ? "我" : m.sender) · \(String(m.time.dropFirst(11).prefix(5)))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .privacyMask(desk.privacyMode && !m.isSelf)
                bubbleContent(m)
                    .contextMenu {
                        Button("复制正文") { copyText(m.text, note: "已复制") }
                        Button("脱敏复制整段给 AI") { copyForAI(anonymize: true) }
                    }
            }
            .frame(maxWidth: .infinity, alignment: m.isSelf ? .trailing : .leading)
        }
    }

    @ViewBuilder
    private func bubbleContent(_ m: ChatMessageItem) -> some View {
        let fill = m.isSelf
            ? LinearGradient(colors: [Color.teal.opacity(0.32), Color.cyan.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [Color.primary.opacity(0.07), Color.primary.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        if let p = m.parsed, p.style == .quote {
            VStack(alignment: .leading, spacing: 6) {
                if !p.subtitle.isEmpty {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.teal.opacity(0.7)).frame(width: 3)
                        Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Text(verbatim: p.title.isEmpty ? m.text : p.title).textSelection(.enabled)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(fill, in: shape)
            .privacyMask(desk.privacyMode)
        } else if let p = m.parsed, [.link, .file, .forward, .miniProgram, .transfer, .redPacket].contains(p.style) {
            let tint: Color = p.style == .redPacket ? .orange : (p.style == .transfer ? .green : .teal)
            HStack(spacing: 10) {
                Image(systemName: p.badge)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    if !p.subtitle.isEmpty {
                        Text(p.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: 340, alignment: .leading)
            .background(fill, in: shape)
            .privacyMask(desk.privacyMode)
        } else if let p = m.parsed, p.style == .media {
            Label(p.title, systemImage: p.badge)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.primary.opacity(0.05), in: shape)
                .privacyMask(desk.privacyMode)
        } else {
            Text(verbatim: m.text)
                .textSelection(.enabled)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(fill, in: shape)
                .privacyMask(desk.privacyMode)
        }
    }
}
