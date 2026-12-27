import SwiftUI
import AppKit

struct ArchivePane: View {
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
        let term=filter, all=contacts
        Task {
            let result=await Task.detached(priority:.userInitiated) {
                Result { try Reader.recent(src, filter:term,contacts:all,script:script) }
            }.value
            guard token==current else { return }
            loading=false
            switch result {
            case .success(let messages):
                rows=messages
                status=messages.isEmpty ? "没有匹配的文本。" : "最近 \(messages.count) 条文本 · 北京时间"
            case .failure(let error):
                status=error.localizedDescription
            }
        }
    }
    func choose() {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true
        panel.canChooseFiles=false
        panel.prompt="读取此目录"
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let src=Backup.inspect(url)
        manual=sources.contains(where:{ $0.id == src.id }) ? nil : src
        read(src)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("读取聊天记录").font(.title.bold())
                Spacer()
                Button("重新扫描") { clear(); manual=nil; sources=Backup.scan() }
                Button("选择其他目录…") { choose() }
            }
            Text("列表来自 wechat-exporter 的本地备份。每次只读一个目录，按备份中的消息时间排序。点击读取后才会显示正文。").foregroundStyle(.secondary)
            HStack {
                TextField("按会话名称或备注筛选",text:$filter).textFieldStyle(.roundedBorder)
                Toggle("包含非群会话",isOn:$contacts)
            }
            if sources.isEmpty && manual == nil {
                Text("没有发现备份。请选择含 contact.db 和 message_0.db 的可读目录，或打开已有的 CSV、JSON、JSONL 文件。")
            }
            ForEach(sources + (manual.map { [$0] } ?? [])) { src in
                HStack {
                    Image(systemName:src.issue == nil ? "folder.fill" : "folder.badge.questionmark").foregroundStyle(.teal)
                    VStack(alignment:.leading) {
                        Text(src.name).font(.headline).lineLimit(1).truncationMode(.middle).help(src.url.path)
                        Text(src.issue ?? (chosen == src ? "当前来源" : "检测到备份文件")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("读取记录") { read(src) }
                        .buttonStyle(.borderedProminent).disabled(src.issue != nil || loading || desk.exporting)
                }.padding(13).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            }
            Button("打开已有的 CSV、JSON 或 JSONL 文件…") { desk.openArchive() }
            if loading { ProgressView("读取中…") }
            if let chosen {
                Divider()
                Text(chosen.name).font(.headline).textSelection(.enabled)
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    if !rows.isEmpty {
                        Button("清除预览") { clear() }
                        Button("导出全部匹配文本…") {
                            desk.exportBackup(label:chosen.name,contacts:contacts,filter:filter,source:chosen.url)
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
        }.onChange(of:filter) { _ in clear() }
        .onChange(of:contacts) { _ in clear() }
        .onDisappear { clear() }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow)?.contentView?.window?.isMainWindow == true { clear() }
        }
    }
}
