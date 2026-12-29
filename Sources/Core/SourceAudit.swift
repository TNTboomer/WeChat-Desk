import Foundation

struct DepStatus: Decodable, Sendable {
    let available: Bool
    let path: String?
}

struct EnvReport: Decodable, Sendable {
    let sqlcipher: DepStatus
    let zstd: DepStatus
    let lldb: DepStatus
}

struct CacheSummary: Decodable, Sendable {
    let cacheDir: String
    let ready: Bool
    let shardOk: Int
    let shardFailed: Int
    let latestTimeIso: String?
    let ownerNickname: String?
    let ownerAlias: String?

    enum CodingKeys: String, CodingKey {
        case cacheDir = "cache_dir"
        case ready
        case shardOk = "shard_ok"
        case shardFailed = "shard_failed"
        case latestTimeIso = "latest_time_iso"
        case ownerNickname = "owner_nickname"
        case ownerAlias = "owner_alias"
    }
}

struct KeyAuditSummary: Decodable, Sendable {
    let overallStatus: String
    let messageShardCount: Int
    let auxDbCount: Int

    enum CodingKeys: String, CodingKey {
        case overallStatus = "overall_status"
        case messageShardCount = "message_shard_count"
        case auxDbCount = "aux_db_count"
    }

    var displayLabel: String {
        switch overallStatus {
        case "ready": return "已就绪"
        case "keys_present_unverified": return "已授权"
        case "partial": return "待更新"
        case "missing_keys": return "待解锁"
        case "no_message_shards": return "空"
        default: return "待检查"
        }
    }

    var hasKey: Bool {
        overallStatus == "ready" || overallStatus == "keys_present_unverified"
    }
}

struct SourceRecord: Decodable, Identifiable, Equatable, Sendable {
    let sourceId: String
    let bundleId: String
    let accountId: String
    let accountDir: String
    let shardCount: Int
    let auxDbCount: Int
    let keyAudit: KeyAuditSummary
    let cache: CacheSummary?

    var id: String { sourceId }
    static func == (lhs: SourceRecord, rhs: SourceRecord) -> Bool { lhs.sourceId == rhs.sourceId }

    /// Prefers real WeChat nickname, then alias, then user custom label, falling back cleanly.
    func friendlyName(customLabels: [String: String], clientName: String?) -> String {
        if let custom = customLabels[sourceId], !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return custom
        }
        if let nick = cache?.ownerNickname, !nick.trimmingCharacters(in: .whitespaces).isEmpty {
            return nick
        }
        if let alias = cache?.ownerAlias, !alias.trimmingCharacters(in: .whitespaces).isEmpty {
            return alias
        }
        if let clientName, !clientName.isEmpty {
            return clientName
        }
        return accountId
    }

    enum CodingKeys: String, CodingKey {
        case sourceId = "source_id"
        case bundleId = "bundle_id"
        case accountId = "account_id"
        case accountDir = "account_dir"
        case shardCount = "shard_count"
        case auxDbCount = "aux_db_count"
        case keyAudit = "key_audit"
        case cache
    }
}

struct ConversationItem: Decodable, Identifiable, Equatable, Sendable {
    let username: String
    let displayName: String
    let kind: String
    let messageCount: Int
    let latestTimeIso: String?
    var lastSummary: String? = nil

    var id: String { username }
}

struct ChatMessageItem: Decodable, Identifiable, Equatable, Sendable {
    let serverId: String
    let localId: String
    let time: String
    let isSelf: Bool
    let sender: String
    let kind: String
    let text: String
    var parsed: ParsedMessage? = nil

    enum CodingKeys: String, CodingKey {
        case serverId, localId, time, isSelf, sender, kind, text
    }

    var id: String { "\(serverId)-\(localId)-\(time)" }
}

struct DetectedBackup: Decodable, Identifiable, Sendable {
    let path: String
    let format: String
    let era: String
    let readable: Bool
    let label: String
    let fileCount: Int

    var id: String { path }
    enum CodingKeys: String, CodingKey {
        case path, format, era, readable, label
        case fileCount = "file_count"
    }
}

struct MergeSummary: Decodable, Sendable {
    let ok: Bool
    let output: String?
    let manifest: String?
    let mergedCount: Int?
    let duplicatesRemoved: Int?
    let conflictCount: Int?
    let error: DeskErrorPayload?

    enum CodingKeys: String, CodingKey {
        case ok, output, manifest, error
        case mergedCount = "merged_count"
        case duplicatesRemoved = "duplicates_removed"
        case conflictCount = "conflict_count"
    }
}

struct CloneSlot: Decodable, Sendable {
    let ok: Bool
    let appName: String?
    let bundleId: String?
    let destPath: String?
    let error: DeskErrorPayload?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case appName = "app_name"
        case bundleId = "bundle_id"
        case destPath = "dest_path"
    }
}

struct DeskErrorPayload: Decodable {
    let code: String
    let message: String
}

private struct SourcesResponse: Decodable {
    let ok: Bool
    let sources: [SourceRecord]?
    let env: EnvReport?
    let error: DeskErrorPayload?
}

private struct DetectResponse: Decodable {
    let ok: Bool
    let backups: [DetectedBackup]?
    let error: DeskErrorPayload?
}

private struct ReportResponse: Decodable {
    let ok: Bool
    let output: String?
    let title: String?
    let totalMessages: Int?
    let error: DeskErrorPayload?

    enum CodingKeys: String, CodingKey {
        case ok, output, title, error
        case totalMessages = "total_messages"
    }
}

private struct GenericResponse: Decodable {
    let ok: Bool
    let captured: Bool?
    let total: Int?
    let succeeded: Int?
    let error: DeskErrorPayload?
    let manifest: String?
    let exportedCount: Int?
    let latestTimeIso: String?
    let files: [ExportedFile]?
    let appPath: String?
    let bundleId: String?

    enum CodingKeys: String, CodingKey {
        case ok, captured, total, succeeded, error, manifest, files
        case exportedCount = "exported_count"
        case latestTimeIso = "latest_time_iso"
        case appPath = "app_path"
        case bundleId = "bundle_id"
    }
}

struct ExportedFile: Decodable, Sendable {
    let format: String
    let path: String
}

enum SourceInspector {
    static var cliURL: URL? { Bundle.main.url(forResource: "desk_cli", withExtension: "py") }
    static var mcpURL: URL? { Bundle.main.url(forResource: "mcp_server", withExtension: "py") }

    static var mcpConfigJSON: String {
        let scriptPath = mcpURL?.path ?? "/Applications/WeChat Desk.app/Contents/Resources/mcp_server.py"
        return """
        {
          "mcpServers": {
            "wechat-desk": {
              "command": "/usr/bin/python3",
              "args": ["-I", "-B", "\(scriptPath)"]
            }
          }
        }
        """
    }

    private static func runCLI(_ args: [String], timeoutError: String = "操作未完成") throws -> Data {
        guard let cli = cliURL else {
            throw NSError(domain: "WeChatDesk", code: 1, userInfo: [NSLocalizedDescriptionKey: "应用组件不完整"])
        }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-I", "-B", cli.path] + args + ["--log-file", DeskLog.fileURL.path]
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if data.isEmpty {
            throw NSError(domain: "WeChatDesk", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey: timeoutError])
        }
        return data
    }

    private static func friendlyError(_ payload: DeskErrorPayload?) -> String {
        guard let payload else { return "操作未完成" }
        switch payload.code {
        case "KEY_REQUIRED", "KEY_MISSING": return "需要首次解锁"
        case "KEY_WRONG": return "密钥已失效，请重新解锁"
        case "KEY_SCOPE_MISMATCH": return "密钥与当前账号不匹配"
        case "SQLCIPHER_UNAVAILABLE": return "缺少解密组件 sqlcipher"
        case "DB_MISSING", "DB_EMPTY": return "未找到聊天记录文件"
        case "REFUSE_ORIGINAL_APP": return "官方原版微信不执行重签"
        case "EXPORT_EMPTY": return "该范围暂无消息"
        default: return payload.message
        }
    }

    static func doctor() throws -> EnvReport? {
        let data = try runCLI(["doctor"])
        let resp = try JSONDecoder().decode(SourcesResponse.self, from: data)
        return resp.env
    }

    static func scan() throws -> ([SourceRecord], EnvReport?) {
        let data = try runCLI(["sources"])
        let resp = try JSONDecoder().decode(SourcesResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return (resp.sources ?? [], resp.env)
    }

    static func unlock(sourceId: String, appPath: String?) throws -> Bool {
        var args = ["unlock", "--source-id", sourceId]
        if let path = appPath, !path.isEmpty { args += ["--app-path", path] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return resp.captured ?? false
    }

    static func importKey(sourceId: String, passphraseHex: String? = nil, keysJSON: URL? = nil) throws -> String {
        var args = ["import-key", "--source-id", sourceId]
        if let hex = passphraseHex, !hex.isEmpty { args += ["--passphrase-hex", hex] }
        if let url = keysJSON { args += ["--keys-json", url.path] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return "已导入密钥"
    }

    static func exportMulti(sourceId: String, username: String?, formats: [String], outputDir: URL, query: String = "") throws -> (Int, String, [URL]) {
        var args = ["export-multi", "--source-id", sourceId, "--formats", formats.joined(separator: ","), "--output-dir", outputDir.path]
        if let u = username, !u.isEmpty { args += ["--username", u] }
        if !query.isEmpty { args += ["--query", query] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        let urls = (resp.files ?? []).map { URL(fileURLWithPath: $0.path) } + (resp.manifest.map { [URL(fileURLWithPath: $0)] } ?? [])
        return (resp.exportedCount ?? 0, resp.latestTimeIso ?? "", urls)
    }

    static func generateReport(sourceId: String, scope: String, value: String, ownerLabel: String, outputHTML: URL) throws -> (URL, Int) {
        let data = try runCLI([
            "report", "--source-id", sourceId,
            "--scope", scope, "--value", value,
            "--owner-label", ownerLabel, "--output", outputHTML.path
        ])
        let resp = try JSONDecoder().decode(ReportResponse.self, from: data)
        guard resp.ok, let out = resp.output else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return (URL(fileURLWithPath: out), resp.totalMessages ?? 0)
    }

    static func detectBackups(_ paths: [URL]) throws -> [DetectedBackup] {
        let data = try runCLI(["detect-backup"] + paths.map(\.path))
        let resp = try JSONDecoder().decode(DetectResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return resp.backups ?? []
    }

    static func mergeBackups(_ paths: [URL], outputDir: URL, name: String) throws -> MergeSummary {
        let data = try runCLI(["merge-backups", "--output-dir", outputDir.path, "--name", name] + paths.map(\.path))
        let resp = try JSONDecoder().decode(MergeSummary.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return resp
    }

    static func nextCloneSlot(appsDir: URL = URL(fileURLWithPath: "/Applications")) throws -> (String, String, String) {
        let data = try runCLI(["client-slot", "--apps-dir", appsDir.path])
        let resp = try JSONDecoder().decode(CloneSlot.self, from: data)
        guard resp.ok, let name = resp.appName, let bid = resp.bundleId, let dest = resp.destPath else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return (name, bid, dest)
    }

    static func createClone(sourceApp: String, destApp: String, bundleId: String, displayName: String) throws -> String {
        let data = try runCLI([
            "client-clone", "--source-app", sourceApp, "--dest-app", destApp,
            "--bundle-id", bundleId, "--display-name", displayName
        ])
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
        return resp.appPath ?? destApp
    }

    static func resignClone(appPath: String) throws -> Void {
        let data = try runCLI(["client-resign", "--app-path", appPath])
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: friendlyError(resp.error)])
        }
    }
}

enum DeskLog {
    static var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("WeChat Desk/logs/app.jsonl")
    }

    static func append(_ event: String, message: String, extra: [String: String] = [:]) {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var payload: [String: String] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "event": event,
            "message": String(message.prefix(500)),
        ]
        for (k, v) in extra { payload[k] = String(v.prefix(500)) }
        guard let encoded = try? JSONEncoder().encode(payload) else { return }
        var line = encoded
        line.append(0x0A)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: line, attributes: [.posixPermissions: 0o600])
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
