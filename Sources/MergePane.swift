import SwiftUI
import AppKit

struct MergePane: View {
    @State private var items = [DetectedBackup]()
    @State private var outputName = "merged"
    @State private var busy = false
    @State private var status = ""
    @State private var resultSummary: MergeSummary?
    @State private var showArchiveSheet = false

    func addSources() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加备份"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        busy = true
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.detectBackups(urls) }
            }.value
            busy = false
            switch res {
            case .success(let detected):
                for d in detected where !items.contains(where: { $0.path == d.path }) {
                    items.append(d)
                }
                status = ""
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    func runMerge() {
        guard items.count >= 2 else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "保存到此处"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let urls = items.map { URL(fileURLWithPath: $0.path) }
        let name = outputName.trimmingCharacters(in: .whitespaces).isEmpty ? "merged" : outputName
        busy = true
        status = ""
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.mergeBackups(urls, outputDir: dir, name: name) }
            }.value
            busy = false
            switch res {
            case .success(let summary):
                resultSummary = summary
                var reveal = [URL]()
                if let o = summary.output { reveal.append(URL(fileURLWithPath: o)) }
                if let m = summary.manifest { reveal.append(URL(fileURLWithPath: m)) }
                if !reveal.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(reveal) }
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("跨设备合并").font(.title2.bold())
                    Spacer()
                    Button { showArchiveSheet = true } label: { Label("离线阅档", systemImage: "doc.text.magnifyingglass") }
                        .subtleGlassButton()
                    Button { addSources() } label: { Label("添加备份", systemImage: "plus") }.subtleGlassButton()
                    Button { runMerge() } label: { Label("智能合并", systemImage: "arrow.triangle.merge") }
                        .primaryGlassButton()
                        .disabled(busy || items.count < 2)
                }

                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 38)).foregroundStyle(.teal)
                        Text("选择两份或多份备份").font(.headline)
                        Text("支持 WeChat 3.x / 4.x、Mac / Windows、JSONL / CSV / JSON")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("添加备份…") { addSources() }.primaryGlassButton()
                    }
                    .frame(maxWidth: .infinity, minHeight: 250)
                    .liquidCard()
                } else {
                    VStack(spacing: 10) {
                        ForEach(items) { item in
                            HStack(spacing: 12) {
                                Image(systemName: item.era == "archive" ? "doc.text.fill" : "folder.fill")
                                    .foregroundStyle(item.readable ? Color.teal : Color.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(URL(fileURLWithPath: item.path).lastPathComponent).font(.subheadline.bold())
                                    Text("\(item.label) · \(item.fileCount) 个文件")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.readable ? "可读" : "未解密")
                                    .font(.caption)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .foregroundStyle(item.readable ? Color.teal : Color.orange)
                                    .background((item.readable ? Color.teal : Color.orange).opacity(0.12), in: Capsule())
                                Button { items.removeAll { $0.id == item.id } } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }.buttonStyle(.plain)
                            }
                            .padding(14)
                            .liquidCard(cornerRadius: 14)
                        }
                        HStack {
                            Text("输出名").font(.caption).foregroundStyle(.secondary)
                            TextField("merged", text: $outputName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                            Spacer()
                        }
                        .padding(.top, 4)
                    }
                }

                if busy { ProgressView() }
                if !status.isEmpty {
                    Label(status, systemImage: "exclamationmark.circle.fill").font(.callout).foregroundStyle(.orange)
                }
                if let r = resultSummary {
                    HStack(spacing: 18) {
                        Label("已合并 \(r.mergedCount ?? 0) 条", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                        Text("去重 \(r.duplicatesRemoved ?? 0)").font(.caption).foregroundStyle(.secondary)
                        if (r.conflictCount ?? 0) > 0 {
                            Text("冲突保留 \(r.conflictCount ?? 0)").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .liquidCard(cornerRadius: 14)
                }
            }
            .padding(24)
        }
        .sheet(isPresented: $showArchiveSheet) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("关闭") { showArchiveSheet = false }.subtleGlassButton()
                }
                .padding([.top, .horizontal], 16)
                ScrollView {
                    ArchivePane(client: nil)
                        .padding(20)
                }
            }
            .frame(minWidth: 700, minHeight: 520)
        }
    }
}
