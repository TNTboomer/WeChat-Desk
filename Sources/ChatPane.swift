import SwiftUI
import AppKit

struct ChatPane: View {
    let initialSourceId: String?
    @EnvironmentObject var desk: Desk

    @State private var readySources = [SourceRecord]()
    @State private var selectedSourceId = ""
    @State private var conversations = [ConversationItem]()
    @State private var selectedConv: ConversationItem?
    @State private var messages = [ChatMessageItem]()
    @State private var convQuery = ""
    @State private var msgQuery = ""
    @State private var kindFilter = "all"
    @State private var fmtJSONL = true
    @State private var fmtCSV = true
    @State private var fmtTXT = true
    @State private var fmtHTML = true
    @State private var busy = false
    @State private var status = ""

    var selectedSource: SourceRecord? {
        readySources.first(where: { $0.sourceId == selectedSourceId })
    }

    func loadReadySources() {
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.scan().0.filter { $0.cache?.ready == true } }
            }.value
            switch result {
            case .success(let list):
                readySources = list
                if let initId = initialSourceId, list.contains(where: { $0.sourceId == initId }) {
                    selectedSourceId = initId
                } else if selectedSourceId.isEmpty, let first = list.first {
                    selectedSourceId = first.sourceId
                }
                if !selectedSourceId.isEmpty { loadConversations() }
                else { status = "尚无已解密缓存。请先在「解密中心」完成密钥抓取或导入并解密。" }
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    func loadConversations() {
        guard !selectedSourceId.isEmpty else { return }
        let sid = selectedSourceId, q = convQuery, k = kindFilter
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.conversations(sourceId: sid, query: q, kind: k) }
            }.value
            busy = false
            switch result {
            case .success(let list):
                conversations = list
                selectedConv = nil
                messages = []
                status = "已加载 \(list.count) 个会话。"
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    func loadMessages(for conv: ConversationItem) {
        selectedConv = conv
        let sid = selectedSourceId, q = msgQuery
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.messages(sourceId: sid, username: conv.username, query: q, limit: 200) }
            }.value
            busy = false
            switch result {
            case .success(let rows):
                messages = rows
                status = "\(conv.displayName)：显示最近 \(rows.count) / 共 \(conv.messageCount) 条。"
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    func exportSelected(allConversations: Bool) {
        guard !selectedSourceId.isEmpty else { return }
        var formats = [String]()
        if fmtJSONL { formats.append("jsonl") }
        if fmtCSV { formats.append("csv") }
        if fmtTXT { formats.append("txt") }
        if fmtHTML { formats.append("html") }
        guard !formats.isEmpty else { status = "请至少勾选一种导出格式。"; return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        let sid = selectedSourceId
        let targetUser = allConversations ? nil : selectedConv?.username
        let q = msgQuery
        busy = true
        status = "正在导出（含 .manifest.json 校验清单）…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.exportMulti(sourceId: sid, username: targetUser, formats: formats, outputDir: dir, query: q) }
            }.value
            busy = false
            switch result {
            case .success(let (count, latest, urls)):
                let msg = "导出成功：\(count) 条 · 最新 \(String(latest.prefix(19)).replacingOccurrences(of: "T", with: " ")) · 共 \(urls.count) 个文件（含清单）。"
                status = msg
                desk.note(msg)
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            case .failure(let err):
                status = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("账号来源", selection: $selectedSourceId) {
                    ForEach(readySources) { src in
                        Text("\(src.accountId) · \(src.bundleId) (\(src.sourceId))").tag(src.sourceId)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 480)
                Button("刷新") { loadReadySources() }.disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }

            if readySources.isEmpty {
                Text("当前没有已解密的账号缓存。请前往左侧「解密中心」完成密钥配置与一键解密，或切换到「离线备份」读取静态文件。")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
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
                            VStack(alignment: .leading, spacing: 2) {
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
                        .frame(minHeight: 340)
                    }
                    .frame(width: 260)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("搜索消息关键词", text: $msgQuery)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { if let c = selectedConv { loadMessages(for: c) } }
                            Toggle("JSONL", isOn: $fmtJSONL).toggleStyle(.checkbox)
                            Toggle("CSV", isOn: $fmtCSV).toggleStyle(.checkbox)
                            Toggle("TXT", isOn: $fmtTXT).toggleStyle(.checkbox)
                            Toggle("HTML", isOn: $fmtHTML).toggleStyle(.checkbox)
                        }
                        HStack {
                            Button("导出当前会话") { exportSelected(allConversations: false) }
                                .buttonStyle(.borderedProminent)
                                .disabled(busy || selectedConv == nil)
                            Button("导出此账号全部会话") { exportSelected(allConversations: true) }
                                .disabled(busy)
                            Spacer()
                        }
                        if !status.isEmpty {
                            Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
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
                            }
                            .padding(6)
                        }
                        .frame(minHeight: 310)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .onAppear { loadReadySources() }
        .onChange(of: selectedSourceId) { _ in loadConversations() }
    }
}
