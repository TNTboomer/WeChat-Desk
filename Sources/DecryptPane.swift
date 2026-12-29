import SwiftUI
import AppKit

struct DecryptPane: View {
    @EnvironmentObject var desk: Desk
    let onOpenReader: (SourceRecord) -> Void

    @State private var sources = [SourceRecord]()
    @State private var env: EnvReport?
    @State private var busy = false
    @State private var notice = ""
    @State private var importTarget: SourceRecord?
    @State private var passphraseInput = ""
    @State private var confirmCapture: SourceRecord?

    func reload() {
        busy = true
        notice = "正在扫描跨容器微信账号与逐库密钥状态…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.scan() }
            }.value
            busy = false
            switch result {
            case .success(let (list, report)):
                sources = list
                env = report
                notice = list.isEmpty ? "未发现容器中的 4.x 消息分库。" : "共发现 \(list.count) 个独立账号来源（支持多签名多微信 & 同签名多账号）。"
            case .failure(let err):
                notice = err.localizedDescription
            }
        }
    }

    func appPath(for bundleId: String) -> String? {
        desk.clients.first(where: { $0.bundle == bundleId })?.path
    }

    func runCapture(_ src: SourceRecord) {
        guard let path = appPath(for: src.bundleId) else {
            notice = "未在「客户端」列表中找到 \(src.bundleId)，请先添加该应用。"
            return
        }
        busy = true
        notice = "正在仅为 \(src.bundleId) 准备独立副本并按 PID 抓取口令（其他微信不会退出）…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.captureKey(bundleId: src.bundleId, appPath: path) }
            }.value
            busy = false
            switch result {
            case .success(let msg):
                desk.note(msg)
                reload()
            case .failure(let err):
                notice = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    func runDecrypt(_ src: SourceRecord) {
        busy = true
        notice = "正在解密 \(src.bundleId) / \(src.accountId) 到隔离缓存…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.decrypt(sourceId: src.sourceId) }
            }.value
            busy = false
            switch result {
            case .success(let msg):
                desk.note(msg)
                reload()
            case .failure(let err):
                notice = err.localizedDescription
                desk.note(err.localizedDescription)
            }
        }
    }

    func runDecryptAll() {
        busy = true
        notice = "正在逐个解密所有账号…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.decryptAll() }
            }.value
            busy = false
            switch result {
            case .success(let msg):
                desk.note(msg)
                reload()
            case .failure(let err):
                notice = err.localizedDescription
            }
        }
    }

    func importFile(for src: SourceRecord) {
        let panel = NSOpenPanel()
        panel.title = "选择 \(src.bundleId)/\(src.accountId) 的 keys.json"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.importKey(sourceId: src.sourceId, keysJSON: url) }
            }.value
            busy = false
            switch result {
            case .success(let msg):
                desk.note(msg)
                reload()
            case .failure(let err):
                notice = err.localizedDescription
            }
        }
    }

    private func badge(_ title: String, ok: Bool) -> some View {
        Label(title, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.caption)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(ok ? Color.teal : Color.orange)
            .background((ok ? Color.teal : Color.orange).opacity(0.12), in: Capsule())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("解密与密钥中心").font(.title.bold())
                    Text("每账号独立 source_id、独立密钥库、独立明文缓存，杜绝跨容器同名串库。").foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新") { reload() }.disabled(busy)
                Button("一键解密全部") { runDecryptAll() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || sources.isEmpty)
            }

            if let env {
                HStack(spacing: 8) {
                    badge("SQLCipher", ok: env.sqlcipher.available)
                    badge("LLDB", ok: env.lldb.available)
                    badge("zstd 解压", ok: env.zstd.available)
                    Spacer()
                    if !env.sqlcipher.available {
                        Text("需安装 sqlcipher").font(.caption).foregroundStyle(.orange)
                    }
                }
            }

            if busy { ProgressView("处理中…") }
            if !notice.isEmpty {
                Text(notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }

            ForEach(sources) { src in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(src.accountId).font(.headline)
                                Text(src.bundleId)
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                            }
                            Text("source_id: \(src.sourceId) · 数字消息分库 \(src.shardCount) · 辅助库 \(src.auxDbCount)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            HStack(spacing: 12) {
                                Text("密钥：\(src.keyAudit.displayLabel)")
                                    .foregroundStyle(src.keyAudit.overallStatus == "ready" ? Color.teal : Color.orange)
                                if let cache = src.cache, cache.ready {
                                    let latest = cache.latestTimeIso.map { String($0.prefix(19)).replacingOccurrences(of: "T", with: " ") } ?? "-"
                                    Text("缓存：已解密 \(cache.shardOk) 分库 · 最新 \(latest)").foregroundStyle(.green)
                                } else {
                                    Text("缓存：未解密").foregroundStyle(.secondary)
                                }
                            }.font(.caption)
                        }
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        Button("抓取密钥") { confirmCapture = src }.disabled(busy)
                        Menu("导入密钥") {
                            Button("选择 keys.json 文件…") { importFile(for: src) }
                            Button("输入 64 位口令…") { passphraseInput = ""; importTarget = src }
                        }.disabled(busy)
                        Button("一键解密") { runDecrypt(src) }
                            .buttonStyle(.borderedProminent)
                            .disabled(busy)
                        if src.cache?.ready == true {
                            Button("读取 / 导出") { onOpenReader(src) }
                        }
                    }
                }
                .padding(14)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.18)))
            }
        }
        .onAppear { reload() }
        .alert("仅退出 \(confirmCapture?.bundleId ?? "") 并抓取密钥？",
               isPresented: Binding(get: { confirmCapture != nil }, set: { if !$0 { confirmCapture = nil } }),
               presenting: confirmCapture) { src in
            Button("取消", role: .cancel) {}
            Button("继续抓取") { runCapture(src) }
        } message: { src in
            Text("工具会复制 \(src.bundleId) 到用户目录并做临时签名，原始应用不会被修改；只会退出这一个微信客户端，另一个正在运行的微信不受影响。")
        }
        .sheet(item: $importTarget) { src in
            VStack(alignment: .leading, spacing: 14) {
                Text("为 \(src.bundleId) / \(src.accountId) 导入口令").font(.headline)
                SecureField("64 位十六进制 PBKDF 口令（32 字节）", text: $passphraseInput)
                    .textFieldStyle(.roundedBorder)
                Text("口令仅在本机派生当前账号各分库 salt 对应密钥，写入 0600 权限独立文件。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { importTarget = nil }
                    Button("导入并验证") {
                        let hex = passphraseInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        importTarget = nil
                        busy = true
                        Task {
                            let res = await Task.detached(priority: .userInitiated) {
                                Result { try SourceInspector.importKey(sourceId: src.sourceId, passphraseHex: hex) }
                            }.value
                            busy = false
                            switch res {
                            case .success(let msg): desk.note(msg); reload()
                            case .failure(let err): notice = err.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(passphraseInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 64)
                }
            }.padding(22).frame(width: 440)
        }
    }
}
