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

    enum CodingKeys: String, CodingKey {
        case cacheDir = "cache_dir"
        case ready
        case shardOk = "shard_ok"
        case shardFailed = "shard_failed"
        case latestTimeIso = "latest_time_iso"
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
        case "ready": return "密钥已验证"
        case "keys_present_unverified": return "已有密钥（待校验）"
        case "partial": return "部分分库缺密钥"
        case "missing_keys": return "缺少密钥"
        case "no_message_shards": return "无数字消息分库"
        default: return overallStatus
        }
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

struct ConversationItem: Decodable, Identifiable, Sendable {
    let username: String
    let displayName: String
    let kind: String
    let messageCount: Int
    let latestTimeIso: String?

    var id: String { username }

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
        case kind
        case messageCount = "message_count"
        case latestTimeIso = "latest_time_iso"
    }
}

struct ChatMessageItem: Decodable, Identifiable, Sendable {
    let serverId: String
    let localId: String
    let time: String
    let isSelf: Bool
    let sender: String
    let kind: String
    let text: String

    var id: String { "\(serverId)-\(localId)-\(time)" }

    enum CodingKeys: String, CodingKey {
        case serverId = "server_id"
        case localId = "local_id"
        case time
        case isSelf = "is_self"
        case sender
        case kind
        case text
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

private struct ConversationsResponse: Decodable {
    let ok: Bool
    let conversations: [ConversationItem]?
    let error: DeskErrorPayload?
}

private struct MessagesResponse: Decodable {
    let ok: Bool
    let messages: [ChatMessageItem]?
    let error: DeskErrorPayload?
}

private struct GenericResponse: Decodable {
    let ok: Bool
    let error: DeskErrorPayload?
    let manifest: String?
    let exportedCount: Int?
    let latestTimeIso: String?
    let files: [ExportedFile]?

    enum CodingKeys: String, CodingKey {
        case ok, error, manifest, files
        case exportedCount = "exported_count"
        case latestTimeIso = "latest_time_iso"
    }
}

struct ExportedFile: Decodable, Sendable {
    let format: String
    let path: String
}

enum SourceInspector {
    static var cliURL: URL? {
        Bundle.main.url(forResource: "desk_cli", withExtension: "py")
    }

    private static func runCLI(_ args: [String], timeoutError: String = "操作失败") throws -> Data {
        guard let cli = cliURL else {
            throw NSError(domain: "WeChatDesk", code: 1, userInfo: [NSLocalizedDescriptionKey: "缺少内置脚本 desk_cli.py，请重新构建应用。"])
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

    static func scan() throws -> ([SourceRecord], EnvReport?) {
        let data = try runCLI(["sources"])
        let resp = try JSONDecoder().decode(SourcesResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: resp.error?.message ?? "扫描失败"])
        }
        return (resp.sources ?? [], resp.env)
    }

    static func captureKey(bundleId: String, appPath: String) throws -> String {
        let data = try runCLI(["capture-key", "--bundle-id", bundleId, "--app-path", appPath])
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(resp.error?.code ?? "ERR"): \(resp.error?.message ?? "抓取失败")"])
        }
        return "已为 \(bundleId) 捕获并隔离保存密钥。"
    }

    static func importKey(sourceId: String, passphraseHex: String? = nil, keysJSON: URL? = nil) throws -> String {
        var args = ["import-key", "--source-id", sourceId]
        if let hex = passphraseHex, !hex.isEmpty { args += ["--passphrase-hex", hex] }
        if let url = keysJSON { args += ["--keys-json", url.path] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(resp.error?.code ?? "ERR"): \(resp.error?.message ?? "导入失败")"])
        }
        return "密钥已导入并绑定到该来源。"
    }

    static func decrypt(sourceId: String) throws -> String {
        let data = try runCLI(["decrypt", "--source-id", sourceId])
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(resp.error?.code ?? "ERR"): \(resp.error?.message ?? "解密失败")"])
        }
        return "解密完成，已写入隔离缓存目录。"
    }

    static func decryptAll() throws -> String {
        let data = try runCLI(["decrypt-all"])
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: resp.error?.message ?? "批量解密失败"])
        }
        return "批量解密已完成，请查看各账号状态。"
    }

    static func conversations(sourceId: String, query: String = "", kind: String = "all") throws -> [ConversationItem] {
        var args = ["conversations", "--source-id", sourceId, "--kind", kind]
        if !query.isEmpty { args += ["--query", query] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(ConversationsResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: resp.error?.message ?? "读取会话列表失败"])
        }
        return resp.conversations ?? []
    }

    static func messages(sourceId: String, username: String, query: String = "", limit: Int = 200) throws -> [ChatMessageItem] {
        var args = ["messages", "--source-id", sourceId, "--username", username, "--limit", "\(limit)", "--newest-first"]
        if !query.isEmpty { args += ["--query", query] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(MessagesResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: resp.error?.message ?? "读取消息失败"])
        }
        return (resp.messages ?? []).reversed()
    }

    static func exportMulti(sourceId: String, username: String?, formats: [String], outputDir: URL, query: String = "", since: String = "", until: String = "") throws -> (Int, String, [URL]) {
        var args = ["export-multi", "--source-id", sourceId, "--formats", formats.joined(separator: ","), "--output-dir", outputDir.path]
        if let u = username, !u.isEmpty { args += ["--username", u] }
        if !query.isEmpty { args += ["--query", query] }
        if !since.isEmpty { args += ["--since", since] }
        if !until.isEmpty { args += ["--until", until] }
        let data = try runCLI(args)
        let resp = try JSONDecoder().decode(GenericResponse.self, from: data)
        guard resp.ok else {
            throw NSError(domain: "WeChatDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: resp.error?.message ?? "导出失败"])
        }
        let urls = (resp.files ?? []).map { URL(fileURLWithPath: $0.path) } + (resp.manifest.map { [URL(fileURLWithPath: $0)] } ?? [])
        return (resp.exportedCount ?? 0, resp.latestTimeIso ?? "", urls)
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
