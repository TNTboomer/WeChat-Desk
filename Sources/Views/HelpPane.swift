import SwiftUI
import AppKit
import ServiceManagement

struct HelpPane: View {
    @EnvironmentObject var desk: Desk
    @State private var showAdvanced = false
    @State private var sources = [SourceRecord]()
    @State private var env: EnvReport?
    @State private var notice = ""
    @State private var importTarget: SourceRecord?
    @State private var passphraseInput = ""

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: desk.minute / 60, minute: desk.minute % 60, second: 0, of: Date()) ?? Date() },
            set: {
                let p = Calendar.current.dateComponents([.hour, .minute], from: $0)
                desk.minute = (p.hour ?? 0) * 60 + (p.minute ?? 0)
            }
        )
    }

    func loadDiagnostics() {
        Task {
            if let (list, report) = try? await Task.detached(priority: .utility, operation: { try SourceInspector.scan() }).value {
                sources = list
                env = report
            }
        }
    }

    func copyMCPConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SourceInspector.mcpConfigJSON, forType: .string)
        notice = "已复制 MCP 配置"
    }

    func importFile(for src: SourceRecord) {
        let panel = NSOpenPanel()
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Automation
                VStack(alignment: .leading, spacing: 14) {
                    Text("自动运行").font(.headline)
                    Toggle("登录 Mac 时打开", isOn: Binding(get: { desk.login == .enabled || desk.login == .requiresApproval }, set: { desk.setLogin($0) }))
                    if desk.login == .requiresApproval {
                        Button("前往系统设置允许") { SMAppService.openSystemSettingsLoginItems() }.subtleGlassButton()
                    }
                    Divider().opacity(0.4)
                    Toggle("启动时自动多开所选微信", isOn: $desk.openSelected)
                    Divider().opacity(0.4)
                    HStack {
                        Toggle("每天定时启动", isOn: $desk.daily)
                        Spacer()
                        DatePicker("", selection: timeBinding, displayedComponents: .hourAndMinute).labelsHidden().disabled(!desk.daily)
                    }
                    Divider().opacity(0.4)
                    Toggle("定期检查分身签名", isOn: $desk.autoResignCheck)
                }
                .toggleStyle(.switch)
                .padding(20)
                .liquidCard()

                // AI / MCP bridge
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("连接 AI 工具").font(.headline)
                            Text("只读本地 MCP 接口").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("复制配置") { copyMCPConfig() }.primaryGlassButton()
                    }
                    if !notice.isEmpty {
                        Text(notice).font(.caption).foregroundStyle(.teal)
                    }
                }
                .padding(20)
                .liquidCard()

                // Minimal 3-step guide
                VStack(alignment: .leading, spacing: 12) {
                    Text("快速上手").font(.headline)
                    stepRow("1", "系统设置 › 完全磁盘访问权限 › 勾选 WeChat Desk")
                    stepRow("2", "「聊天」中选择账号，点击「一键解密」")
                    stepRow("3", "点击「回顾」生成年度/季度/多年词云报告")
                }
                .padding(20)
                .liquidCard()

                // Subtle health + about card
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("WeChat Desk 1.0").font(.headline)
                        Text("本地离线 · 不修改原版微信 · 适度偏执的隐私保护").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let env {
                        HStack(spacing: 10) {
                            dot("SQLCipher", env.sqlcipher.available)
                            dot("zstd", env.zstd.available)
                            dot("LLDB", env.lldb.available)
                        }
                    } else {
                        Button("体检") { loadDiagnostics() }.subtleGlassButton().controlSize(.small)
                    }
                }
                .padding(20)
                .liquidCard()

                // Collapsed diagnostics
                DisclosureGroup("高级与诊断", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Button("刷新") { loadDiagnostics() }.subtleGlassButton()
                            Button("打开日志") { NSWorkspace.shared.activateFileViewerSelecting([DeskLog.fileURL]) }.subtleGlassButton()
                            Spacer()
                        }
                        if let env {
                            HStack(spacing: 16) {
                                Text("SQLCipher \(env.sqlcipher.available ? "✓" : "✗")")
                                Text("LLDB \(env.lldb.available ? "✓" : "✗")")
                                Text("zstd \(env.zstd.available ? "✓" : "✗")")
                            }
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        }
                        ForEach(sources) { src in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(src.bundleId) / \(src.accountId)").font(.caption.bold())
                                    Text("\(src.sourceId) · 分库 \(src.shardCount) · \(src.keyAudit.displayLabel)")
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("导入密钥") { importFile(for: src) }.controlSize(.small)
                                Button("口令") { passphraseInput = ""; importTarget = src }.controlSize(.small)
                            }
                            .padding(8)
                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.top, 8)
                }
                .padding(20)
                .liquidCard()
                .onChange(of: showAdvanced) { open in if open { loadDiagnostics() } }
            }
            .padding(24)
        }
        .sheet(item: $importTarget) { src in
            VStack(alignment: .leading, spacing: 14) {
                Text("导入口令").font(.headline)
                SecureField("64 位十六进制", text: $passphraseInput).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { importTarget = nil }
                    Button("保存") {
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
                    .primaryGlassButton()
                    .disabled(passphraseInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 64)
                }
            }.padding(22).frame(width: 360)
        }
    }

    private func dot(_ label: String, _ ok: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(ok ? Color.teal : Color.orange).frame(width: 7, height: 7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func stepRow(_ n: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text(n)
                .font(.caption.bold())
                .frame(width: 22, height: 22)
                .foregroundStyle(.white)
                .background(Color.teal, in: Circle())
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}
