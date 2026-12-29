import SwiftUI
import AppKit

struct ChatPane: View {
    let initialSourceId: String?
    @EnvironmentObject var desk: Desk

    @State private var sources = [SourceRecord]()
    @State private var selectedSourceId = ""
    @State private var conversations = [ConversationItem]()
    @State private var selectedConv: ConversationItem?
    @State private var messages = [ChatMessageItem]()
    @State private var convQuery = ""
    @State private var msgQuery = ""
    @State private var kindFilter = "all"
    @State private var fmtHTML = true
    @State private var fmtTXT = true
    @State private var fmtCSV = true
    @State private var fmtJSONL = true
    @State private var busy = false
    @State private var progressText = ""
    @State private var errorText = ""
    @State private var statusText = ""
    @State private var confirmUnlock: SourceRecord?
    @State private var showExportSheet = false
    @State private var exportAll = false

    private var selectedSource: SourceRecord? {
        sources.first(where: { $0.sourceId == selectedSourceId })
    }

    private func label(for src: SourceRecord) -> String {
        let clientName = desk.clients.first(where: { $0.bundle == src.bundleId })?.name ?? src.bundleId
        return "\(clientName) · \(src.shortAccountName)"
    }

    private func appPath(for bundleId: String) -> String? {
        desk.clients.first(where: { $0.bundle == bundleId })?.path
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
                if let src = selectedSource, src.cache?.ready == true {
                    loadConversations()
                } else {
                    conversations = []
                    selectedConv = nil
                    messages = []
                }
            case .failure(let err):
                errorText = err.localizedDescription
            }
        }
    }

    func triggerUnlock(_ src: SourceRecord) {
        // If we already have a key, decrypt directly with zero confirmation popup.
        if src.keyAudit.hasKey {
            performUnlock(src)
        } else {
            confirmUnlock = src
        }
    }

    func performUnlock(_ src: SourceRecord) {
        busy = true
        errorText = ""
        progressText = src.keyAudit.hasKey ? "正在解密最新聊天记录…" : "正在授权并解密（若微信弹出登录确认，请点确认）…"
        let path = appPath(for: src.bundleId)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.unlock(sourceId: src.sourceId, appPath: path) }
            }.value
            busy = false
            progressText = ""
            switch result {
            case .success(let captured):
                let msg = captured ? "已完成授权并更新到最新聊天记录。" : "已更新到最新聊天记录。"
                statusText = msg
                desk.note(msg)
                reload()
            case .failure(let err):
                errorText = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    func loadConversations() {
        guard let src = selectedSource, src.cache?.ready == true else { return }
        let sid = src.sourceId, q = convQuery, k = kindFilter
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.conversations(sourceId: sid, query: q, kind: k) }
            }.value
            switch result {
            case .success(let list):
                conversations = list
                if let cur = selectedConv, let updated = list.first(where: { $0.username == cur.username }) {
                    loadMessages(for: updated)
                } else if let first = list.first {
                    loadMessages(for: first)
                } else {
                    selectedConv = nil
                    messages = []
                }
            case .failure(let err):
                errorText = err.localizedDescription
            }
        }
    }

    func loadMessages(for conv: ConversationItem) {
        selectedConv = conv
        guard let src = selectedSource else { return }
        let sid = src.sourceId, q = msgQuery
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.messages(sourceId: sid, username: conv.username, query: q, limit: 200) }
            }.value
            switch result {
            case .success(let rows):
                messages = rows
                errorText = ""
            case .failure(let err):
                errorText = err.localizedDescription
            }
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
        panel.prompt = "导出到此处"
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        busy = true
        progressText = "正在导出文件…"
        let sid = src.sourceId
        let user = exportAll ? nil : selectedConv?.username
        let q = msgQuery
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.exportMulti(sourceId: sid, username: user, formats: formats, outputDir: dir, query: q) }
            }.value
            busy = false
            progressText = ""
            switch result {
            case .success(let (count, latest, urls)):
                let msg = "已导出 \(count) 条记录 · 最新至 \(String(latest.prefix(16)).replacingOccurrences(of: "T", with: " "))"
                statusText = msg
                desk.note(msg)
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            case .failure(let err):
                errorText = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if !sources.isEmpty {
                    Picker("账号", selection: $selectedSourceId) {
                        ForEach(sources) { src in
                            Text(label(for: src)).tag(src.sourceId)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }
                if let src = selectedSource {
                    Text(src.cache?.ready == true ? "已解密" : src.keyAudit.displayLabel)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .foregroundStyle(src.cache?.ready == true ? Color.teal : Color.orange)
                        .background((src.cache?.ready == true ? Color.teal : Color.orange).opacity(0.12), in: Capsule())
                }
                Spacer()
                if let src = selectedSource {
                    Button {
                        triggerUnlock(src)
                    } label: {
                        Label(src.cache?.ready == true ? "更新记录" : "一键解密", systemImage: src.cache?.ready == true ? "arrow.clockwise" : "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
                Button {
                    exportAll = (selectedConv == nil)
                    showExportSheet = true
                } label: {
                    Label("导出…", systemImage: "square.and.arrow.up")
                }
                .disabled(busy || selectedSource?.cache?.ready != true)
            }

            if busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progressText).font(.callout).foregroundStyle(.secondary)
                }
            }
            if !errorText.isEmpty {
                Label(errorText, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else if !statusText.isEmpty {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }

            if sources.isEmpty {
                emptyBox(
                    title: "未找到本机微信账号",
                    subtitle: "请先在「系统设置 › 隐私与安全性 › 完全磁盘访问权限」中勾选 WeChat Desk，再重新打开。",
                    actionTitle: "重新扫描"
                ) { reload(keepSelection: false) }
            } else if let src = selectedSource, src.cache?.ready != true {
                emptyBox(
                    title: src.keyAudit.hasKey ? "点击即可读取聊天记录" : "首次查看需要一键解密",
                    subtitle: src.keyAudit.hasKey
                        ? "本机已保存该账号密钥，点击下方按钮即可读取最新记录。"
                        : "点击下方按钮后，工具会短暂重启 \(label(for: src)) 以获取访问密钥，另一个微信不受影响。",
                    actionTitle: "一键解密"
                ) { triggerUnlock(src) }
            } else {
                readerWorkspace
            }
        }
        .onAppear { reload(keepSelection: initialSourceId == nil) }
        .onChange(of: selectedSourceId) { _ in
            errorText = ""
            statusText = ""
            if selectedSource?.cache?.ready == true { loadConversations() }
            else { conversations = []; selectedConv = nil; messages = [] }
        }
        .alert("需要重启此微信一次",
               isPresented: Binding(get: { confirmUnlock != nil }, set: { if !$0 { confirmUnlock = nil } }),
               presenting: confirmUnlock) { src in
            Button("取消", role: .cancel) {}
            Button("继续解密") { performUnlock(src) }
        } message: { src in
            Text("工具会短暂退出并重新打开 \(label(for: src)) 以完成授权，原应用不会被修改，另一个正在运行的微信不受影响。")
        }
        .sheet(isPresented: $showExportSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("导出聊天记录").font(.headline)
                Picker("范围", selection: $exportAll) {
                    Text("当前会话" + (selectedConv.map { "（\($0.displayName)）" } ?? "")).tag(false)
                        .disabled(selectedConv == nil)
                    Text("此账号全部会话").tag(true)
                }
                .pickerStyle(.radioGroup)
                HStack(spacing: 14) {
                    Toggle("HTML", isOn: $fmtHTML)
                    Toggle("TXT", isOn: $fmtTXT)
                    Toggle("CSV", isOn: $fmtCSV)
                    Toggle("JSONL", isOn: $fmtJSONL)
                }
                .toggleStyle(.checkbox)
                Text("导出时会同时保存一份校验清单文件，方便核对记录来源与最新时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { showExportSheet = false }
                    Button("选择文件夹并导出") { runExport() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!(fmtHTML || fmtTXT || fmtCSV || fmtJSONL))
                }
            }
            .padding(22)
            .frame(width: 420)
        }
    }

    private func emptyBox(title: String, subtitle: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.open.desktopcomputer")
                .font(.system(size: 40))
                .foregroundStyle(.teal)
            Text(title).font(.title3.bold())
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(busy)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    private var readerWorkspace: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("搜索会话", text: $convQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { loadConversations() }
                Picker("", selection: $kindFilter) {
                    Text("全部").tag("all")
                    Text("好友").tag("friend")
                    Text("群聊").tag("group")
                    Text("公众号").tag("official")
                }
                .pickerStyle(.segmented)
                .onChange(of: kindFilter) { _ in loadConversations() }

                List(conversations, selection: Binding(
                    get: { selectedConv?.username },
                    set: { id in if let c = conversations.first(where: { $0.username == id }) { loadMessages(for: c) } }
                )) { conv in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(conv.displayName).font(.subheadline.bold()).lineLimit(1)
                            Spacer()
                            Text("\(conv.messageCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let latest = conv.latestTimeIso {
                            Text(String(latest.prefix(16)).replacingOccurrences(of: "T", with: " "))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(conv.username)
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 390)
            }
            .frame(width: 250)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let conv = selectedConv {
                        Text(conv.displayName).font(.headline)
                        Text("共 \(conv.messageCount) 条").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("搜索消息", text: $msgQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                        .onSubmit { if let c = selectedConv { loadMessages(for: c) } }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(messages) { m in
                            VStack(alignment: m.isSelf ? .trailing : .leading, spacing: 3) {
                                Text("\(m.sender) · \(String(m.time.prefix(19)).replacingOccurrences(of: "T", with: " "))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: m.text)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(m.isSelf ? Color.teal.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .frame(maxWidth: .infinity, alignment: m.isSelf ? .trailing : .leading)
                        }
                        if messages.isEmpty {
                            Text("没有匹配的消息。").font(.callout).foregroundStyle(.secondary).padding(.top, 40)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(10)
                }
                .frame(minHeight: 390)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
