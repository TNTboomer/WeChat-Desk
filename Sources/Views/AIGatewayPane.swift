import SwiftUI
import AppKit

/// Tab 4: `AI 闸门` — local privacy firewall, live PII redaction preview,
/// scope allowlist, approval dialog, one-tap kill-switch, and audit log.
struct AIGatewayPane: View {
    @EnvironmentObject var desk: Desk
    @State private var sampleText = "演示：明天发我 13800138000，邮箱 demo@example.com，链接 https://example.com/?token=abc123"
    @State private var redactedPreview = ""
    @State private var redactedCount = 0
    @State private var rescanOK = true
    @State private var maxWindowDays = 90
    @State private var requireRedaction = true
    @State private var pendingApproval: GateRequest?
    @State private var notice = ""

    private let pseudonymizer = PIIPseudonymizer(sessionConsistent: true)

    private func refreshPreview() {
        pseudonymizer.resetSession()
        let result = pseudonymizer.redact(sampleText)
        redactedPreview = result.text
        redactedCount = result.count
        rescanOK = result.rescanClean
    }

    private func toggleKillSwitch() {
        if desk.aiGate.circuitBreakerTripped {
            desk.aiGate.resetCircuitBreaker()
            try? FileManager.default.removeItem(at: APFSStorage.defaultDataRoot.appendingPathComponent("cache/.mcp_killed"))
            notice = "已恢复 AI 连接"
        } else {
            desk.aiGate.tripCircuitBreaker()
            let dir = APFSStorage.defaultDataRoot.appendingPathComponent("cache")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: dir.appendingPathComponent(".mcp_killed").path, contents: Data())
            notice = "已熔断：所有外部 AI 访问已暂停"
        }
        desk.objectWillChange.send()
    }

    private func copyMCPConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SourceInspector.mcpConfigJSON, forType: .string)
        notice = "已复制 AI 连接配置"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header + Kill Switch
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI 闸门").font(.title2.bold())
                        Text(desk.aiGate.circuitBreakerTripped ? "已暂停所有外部 AI 读取" : "敏感信息默认隐去后才交给 AI")
                            .font(.caption)
                            .foregroundStyle(desk.aiGate.circuitBreakerTripped ? .orange : .secondary)
                    }
                    Spacer()
                    Button("复制连接配置") { copyMCPConfig() }
                        .subtleGlassButton()
                    Button {
                        toggleKillSwitch()
                    } label: {
                        Label(desk.aiGate.circuitBreakerTripped ? "恢复连接" : "一键熔断", systemImage: desk.aiGate.circuitBreakerTripped ? "play.circle.fill" : "hand.raised.fill")
                    }
                    .primaryGlassButton()
                    .tint(desk.aiGate.circuitBreakerTripped ? .teal : .red)
                }
                .padding(20)
                .liquidCard()

                if !notice.isEmpty {
                    Text(notice).font(.caption).foregroundStyle(.teal)
                }

                // Live PII redaction preview
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("隐私脱敏预览").font(.headline)
                        Spacer()
                        Text(rescanOK ? "已隐去 \(redactedCount) 处敏感信息" : "检测到待确认字段")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(rescanOK ? Color.teal : Color.orange)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background((rescanOK ? Color.teal : Color.orange).opacity(0.14), in: Capsule())
                    }
                    TextEditor(text: $sampleText)
                        .font(.callout)
                        .frame(minHeight: 68)
                        .padding(8)
                        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                        .onChange(of: sampleText) { _ in refreshPreview() }

                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down").font(.caption).foregroundStyle(.secondary)
                        Text("AI 实际收到的内容").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(redactedPreview)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(20)
                .liquidCard()

                // Scope Policy
                VStack(alignment: .leading, spacing: 12) {
                    Text("默认放行范围").font(.headline)
                    Toggle("始终强制隐藏手机号、证件号、邮箱与凭据", isOn: $requireRedaction)
                        .toggleStyle(.switch)
                        .onChange(of: requireRedaction) { desk.aiGate.policy.requireRedaction = $0 }
                    HStack {
                        Text("默认时间窗口").font(.callout)
                        Spacer()
                        Picker("", selection: $maxWindowDays) {
                            Text("近 30 天").tag(30)
                            Text("近 90 天").tag(90)
                            Text("近 1 年").tag(365)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                        .onChange(of: maxWindowDays) { desk.aiGate.policy.maxWindowDays = $0 }
                    }
                    HStack {
                        Text("超出范围的请求将弹出审批提示。").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("演练审批弹窗") {
                            pendingApproval = GateRequest(
                                callerName: "演示 AI 助手",
                                toolName: "上下文记忆检索",
                                querySummary: "请求查看超过 90 天的历史讨论",
                                requestedArchiveId: "demo_main",
                                requestedWindowDays: 365
                            )
                        }
                        .subtleGlassButton()
                        .controlSize(.small)
                    }
                }
                .padding(20)
                .liquidCard()

                // Audit Log
                VStack(alignment: .leading, spacing: 10) {
                    Text("最近访问记录").font(.headline)
                    if desk.aiGate.auditLog.isEmpty {
                        Text("暂无外部 AI 访问记录。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(desk.aiGate.auditLog.prefix(12)) { item in
                            HStack(spacing: 10) {
                                Text(String(item.timestamp.dropFirst(11).prefix(8)))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                Text(item.callerName).font(.caption.weight(.medium))
                                Text(item.querySummary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(item.redactedCount > 0 ? "隐去 \(item.redactedCount)" : "")
                                    .font(.caption2).foregroundStyle(.teal)
                            }
                        }
                    }
                }
                .padding(20)
                .liquidCard()
            }
            .padding(24)
        }
        .onAppear { refreshPreview() }
        .alert(
            "需要你的确认",
            isPresented: Binding(get: { pendingApproval != nil }, set: { if !$0 { pendingApproval = nil } }),
            presenting: pendingApproval
        ) { req in
            Button("拒绝", role: .cancel) {
                desk.aiGate.recordAudit(request: req, decision: .deniedByUser)
                notice = "已拒绝该请求"
            }
            Button("仅放行本次") {
                desk.aiGate.recordAudit(request: req, decision: .approvedOnce)
                notice = "已仅放行本次请求"
            }
        } message: { req in
            Text("\(req.callerName) · \(req.querySummary)")
        }
    }
}
