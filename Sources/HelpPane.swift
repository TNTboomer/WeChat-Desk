import SwiftUI
import AppKit

struct HelpPane: View {
    @EnvironmentObject var desk: Desk
    @State private var showDiagnostics = false
    @State private var sources = [SourceRecord]()
    @State private var env: EnvReport?
    @State private var notice = ""
    @State private var importTarget: SourceRecord?
    @State private var passphraseInput = ""

    func loadDiagnostics() {
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try SourceInspector.scan() }
            }.value
            switch result {
            case .success(let (list, report)):
                sources = list
                env = report
            case .failure(let err):
                notice = err.localizedDescription
            }
        }
    }

    func importFile(for src: SourceRecord) {
        let panel = NSOpenPanel()
        panel.title = "选择密钥文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.importKey(sourceId: src.sourceId, keysJSON: url) }
            }.value
            switch res {
            case .success(let msg): notice = msg; loadDiagnostics()
            case .failure(let err): notice = err.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("使用说明").font(.title.bold())

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    step("1", "开启磁盘访问权限", "在「系统设置 › 隐私与安全性 › 完全磁盘访问权限」中勾选 WeChat Desk，然后重启本应用。")
                    Divider()
                    step("2", "点击「一键解密」", "切换到「聊天记录」，选择要查看的微信账号，点「一键解密」。首次会短暂重启该微信以完成授权，另一个微信不受影响；之后直接点「更新记录」即可同步最新消息。")
                    Divider()
                    step("3", "浏览与导出", "左侧搜索或筛选会话，右侧预览聊天内容，点「导出…」可保存为 HTML、TXT、CSV 或 JSONL，并自动附带核验清单。")
                }
                .padding(14)
            }

            GroupBox("常见问题") {
                VStack(alignment: .leading, spacing: 10) {
                    faq("会修改我的微信应用或聊天数据吗？", "不会。读取时仅处理临时副本，原应用和原始记录文件保持不变，所有数据只保留在你的本机。")
                    Divider()
                    faq("两个微信可以同时保持在线吗？", "可以。点击「客户端」即可一键多开；为某个微信首次获取密钥时，也只会重启那一个微信。")
                    Divider()
                    faq("为什么以前导出工具会失败或显示空记录？", "部分旧工具在双微信环境下无法区分同名账号目录，或在微信运行中跳过最新数据。本应用已改为按账号独立读取，并兼容微信运行中的最新记录。")
                }
                .padding(14)
            }

            DisclosureGroup("诊断与高级选项", isExpanded: $showDiagnostics) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button("刷新状态") { loadDiagnostics() }
                        Button("在访达中打开日志") { NSWorkspace.shared.activateFileViewerSelecting([DeskLog.fileURL]) }
                        Spacer()
                    }
                    if let env {
                        HStack(spacing: 16) {
                            Text("解密组件：\(env.sqlcipher.available ? "正常" : "缺失")")
                            Text("授权组件：\(env.lldb.available ? "正常" : "缺失")")
                            Text("解压组件：\(env.zstd.available ? "正常" : "缺失")")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    if !notice.isEmpty {
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(sources) { src in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(src.bundleId) / \(src.accountId)").font(.caption.bold())
                                Text("ID: \(src.sourceId) · 分库 \(src.shardCount) · \(src.keyAudit.displayLabel)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("导入密钥文件") { importFile(for: src) }.controlSize(.small)
                            Button("输入口令") { passphraseInput = ""; importTarget = src }.controlSize(.small)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.top, 8)
            }
            .onChange(of: showDiagnostics) { expanded in if expanded { loadDiagnostics() } }
        }
        .sheet(item: $importTarget) { src in
            VStack(alignment: .leading, spacing: 14) {
                Text("手动导入口令").font(.headline)
                SecureField("64 位十六进制口令", text: $passphraseInput).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { importTarget = nil }
                    Button("保存并校验") {
                        let hex = passphraseInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        importTarget = nil
                        Task {
                            let res = await Task.detached(priority: .userInitiated) {
                                Result { try SourceInspector.importKey(sourceId: src.sourceId, passphraseHex: hex) }
                            }.value
                            switch res {
                            case .success(let msg): notice = msg; loadDiagnostics()
                            case .failure(let err): notice = err.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(passphraseInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 64)
                }
            }
            .padding(22)
            .frame(width: 400)
        }
    }

    private func step(_ n: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(n)
                .font(.callout.bold())
                .frame(width: 24, height: 24)
                .foregroundStyle(.white)
                .background(Color.teal, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(body).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func faq(_ q: String, _ a: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(q).font(.subheadline.bold())
            Text(a).font(.callout).foregroundStyle(.secondary)
        }
    }
}
