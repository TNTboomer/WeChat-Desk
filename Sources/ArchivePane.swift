import SwiftUI
import AppKit

struct ArchivePane: View {
    let client: Client?
    @EnvironmentObject var desk: Desk
    @State private var sources = Backup.scan()
    @State private var manual: Backup?
    @State private var chosen: Backup?
    @State private var filter = ""
    @State private var contacts = true
    @State private var rows = [Entry]()
    @State private var status = ""
    @State private var loading = false
    @State private var token = UUID()
    @State private var auditRows = [SourceRecord]()
    @State private var auditNote = ""

    var sourceLabels: [String] {
        guard let client else { return [] }
        return [client.bundle, client.url.deletingPathExtension().lastPathComponent, client.name]
    }
    var visibleSources: [Backup] {
        guard let client else { return sources + (manual.map { [$0] } ?? []) }
        guard let path=desk.backupPaths[client.id] else { return [] }
        return [Backup.inspect(URL(fileURLWithPath:path))]
    }
    func clear() {
        token=UUID()
        chosen=nil
        loading=false
        rows=[]
        status=""
        desk.exportResult=""
    }
    func read(_ src: Backup) {
        clear()
        chosen=src
        let current = token
        guard let script=Bundle.main.url(forResource:"snapshot",withExtension:"py") else {
            status="组件缺失，请重新安装。"; return
        }
        if let issue=src.issue { status=issue; return }
        loading=true
        let term=filter, all=contacts, labels=sourceLabels
        Task {
            let result=await Task.detached(priority:.userInitiated) {
                Result { try Reader.recent(src, filter:term,contacts:all,script:script,expected:labels) }
            }.value
            guard token==current else { return }
            loading=false
            switch result {
            case .success(let messages):
                rows=messages
                if let last=messages.first {
                    let stamp=String(last.time.prefix(19)).replacingOccurrences(of:"T",with:" ")
                    status="预览 \(messages.count) 条 · 最新 \(stamp) 北京时间"
                } else {
                    status=term.isEmpty ? "未读到文本，请检查消息类型和导出范围。" : "没有匹配的会话文本，请检查筛选词。"
                }
            case .failure(let error):
                status=error.localizedDescription
            }
        }
    }
    func choose() {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true
        panel.canChooseFiles=true
        panel.prompt="读取记录"
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let src=Backup.inspect(url)
        manual=sources.contains(where:{ $0.id == src.id }) ? nil : src
        read(src)
    }
    func scanContainers() {
        guard let cli = Bundle.main.url(forResource: "desk_cli", withExtension: "py") else {
            auditNote = "缺少多容器检查脚本，请重新构建应用。"; return
        }
        auditNote = "正在检查各容器来源与逐库密钥状态…"
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try SourceInspector.scan(cliScript: cli, logFile: DeskLog.fileURL) }
            }.value
            switch result {
            case .success(let items):
                auditRows = items
                auditNote = items.isEmpty ? "未发现容器中的 4.x 消息分库。" : "发现 \(items.count) 个容器账号来源（逐账号独立校验，无全局就绪误报）。"
            case .failure(let err):
                auditNote = err.localizedDescription
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(client.map { $0.name+" 的记录" } ?? "读取聊天记录").font(.title.bold())
                Spacer()
                Button(client == nil ? "重新扫描" : "刷新记录") {
                    if client != nil, let src=visibleSources.first { read(src) }
                    else { clear(); manual=nil; sources=Backup.scan() }
                }.disabled(loading || desk.exporting)
                if let client { Button("更换来源…") {
                    clear()
                    desk.chooseBackup(for:client)
                    if let src=visibleSources.first { read(src) }
                }.disabled(loading || desk.exporting) }
                else { Button("选择文件或目录…") { choose() } }
            }
            Text("仅显示本机备份或导出文件中的文本，不代表微信实时记录。").foregroundStyle(.secondary)
            HStack {
                TextField("按会话名称或备注筛选",text:$filter).textFieldStyle(.roundedBorder)
                if chosen?.isArchive != true && !(client != nil && visibleSources.first?.isArchive == true) {
                    Toggle("包含非群会话",isOn:$contacts)
                }
            }
            if visibleSources.isEmpty {
                Text("没有发现备份。请选择含 contact.db 和 message_0.db 的可读目录，或打开已有的 CSV、JSON、JSONL 文件。")
            }
            ForEach(visibleSources) { src in
                HStack {
                    Image(systemName:src.issue == nil ? (src.isArchive ? "doc.text" : "folder.fill") : "folder.badge.questionmark").foregroundStyle(.teal)
                    VStack(alignment:.leading) {
                        Text(src.name).font(.headline).lineLimit(1).truncationMode(.middle).help(src.url.path)
                        Text(src.issue ?? (src.isArchive ? "独立导出文件 · 按文件内来源标签核对" : "静态备份 · 账号归属需自行确认")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("读取记录") { read(src) }
                        .buttonStyle(.borderedProminent).disabled(src.issue != nil || loading || desk.exporting)
                }.padding(13).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            }
            if client != nil && visibleSources.first?.issue != nil {
                Text("当前来源没有可读备份，不代表没有聊天。请点「更换来源」选择本账号已导出的文件。")
                    .foregroundStyle(.secondary)
            }
            Button("在浏览器中离线筛选文件…") { desk.openArchive() }
            Divider()
            HStack {
                Text("多容器来源与密钥审计").font(.headline)
                Spacer()
                Button("检查容器来源") { scanContainers() }
            }
            if !auditNote.isEmpty { Text(auditNote).font(.caption).foregroundStyle(.secondary) }
            ForEach(auditRows) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(item.bundleId) / \(item.accountId)").font(.subheadline.bold())
                        Text("source_id: \(item.sourceId) · 数字分库 \(item.shardCount) · 辅助库 \(item.auxDbCount)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.keyAudit.displayLabel).font(.caption).foregroundStyle(item.keyAudit.overallStatus == "ready" ? .teal : .orange)
                }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            if loading { ProgressView("读取中…") }
            if let chosen, chosen.issue == nil {
                Divider()
                Text(chosen.name).font(.headline).textSelection(.enabled)
                if chosen.isArchive, let source=rows.first?.source, !source.isEmpty {
                    Text("文件标注来源："+source).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    if !rows.isEmpty {
                        Button("清除预览") { clear() }
                        Button("导出全部匹配文本…") {
                            desk.exportBackup(label:client?.name ?? chosen.name,contacts:contacts,filter:filter,source:chosen.url,expected:sourceLabels,bundleId:client?.bundle ?? "")
                        }.disabled(desk.exporting)
                    }
                }
                if !desk.exportResult.isEmpty { Text(desk.exportResult).textSelection(.enabled) }
            }
            ForEach(Array(rows.enumerated()),id:\.offset) { _,row in
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(row.group).font(.headline)
                        Spacer()
                        Text(String(row.time.prefix(19)).replacingOccurrences(of:"T",with:" ")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text(verbatim:row.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Divider()
                }
            }
        }.onAppear { if client != nil, let src=visibleSources.first { read(src) } }
        .onChange(of:filter) { _ in clear() }
        .onSubmit { if let src=visibleSources.first, visibleSources.count==1, !desk.exporting { read(src) } }
        .onChange(of:contacts) { _ in clear() }
        .onDisappear { clear() }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow)?.contentView?.window?.isMainWindow == true { clear() }
        }
    }
}
