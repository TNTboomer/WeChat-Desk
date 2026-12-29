import Foundation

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

struct SourceRecord: Decodable, Identifiable, Sendable {
    let sourceId: String
    let bundleId: String
    let accountId: String
    let accountDir: String
    let shardCount: Int
    let auxDbCount: Int
    let keyAudit: KeyAuditSummary

    var id: String { sourceId }

    enum CodingKeys: String, CodingKey {
        case sourceId = "source_id"
        case bundleId = "bundle_id"
        case accountId = "account_id"
        case accountDir = "account_dir"
        case shardCount = "shard_count"
        case auxDbCount = "aux_db_count"
        case keyAudit = "key_audit"
    }
}

private struct SourcesResponse: Decodable {
    let ok: Bool
    let sources: [SourceRecord]?
}

enum SourceInspector {
    static func scan(cliScript: URL, logFile: URL? = nil) throws -> [SourceRecord] {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        var args = ["-I", "-B", cliScript.path, "sources"]
        if let logFile { args += ["--log-file", logFile.path] }
        task.arguments = args
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let resp = try JSONDecoder().decode(SourcesResponse.self, from: data)
        guard task.terminationStatus == 0, resp.ok else {
            throw NSError(domain: "SourceInspector", code: Int(task.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "扫描多容器来源失败，请查看诊断日志。"])
        }
        return resp.sources ?? []
    }
}

enum DeskLog {
    static var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("WeChat Desk/logs/app.jsonl")
    }

    /// Append a metadata-only JSONL event (never pass message bodies or keys).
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
