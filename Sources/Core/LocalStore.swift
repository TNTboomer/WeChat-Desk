import Foundation
import SQLite3
import CryptoKit

/// Lightweight native C-library wrapper over libzstd (zero Python spawn).
final class ZstdDecoder: @unchecked Sendable {
    static let shared = ZstdDecoder()
    private typealias DecompressFn = @convention(c) (UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
    private let fn: DecompressFn?
    private let handle: UnsafeMutableRawPointer?

    private init() {
        let candidates = ["/opt/homebrew/lib/libzstd.dylib", "/usr/local/lib/libzstd.dylib", "libzstd.dylib"]
        var opened: UnsafeMutableRawPointer?
        for path in candidates {
            if let h = dlopen(path, RTLD_LAZY | RTLD_LOCAL) {
                opened = h
                break
            }
        }
        handle = opened
        if let h = opened, let sym = dlsym(h, "ZSTD_decompress") {
            fn = unsafeBitCast(sym, to: DecompressFn.self)
        } else {
            fn = nil
        }
    }

    func decompress(_ data: Data, maxBytes: Int = 8 * 1024 * 1024) -> Data? {
        guard let fn else { return nil }
        var output = Data(count: maxBytes)
        let decodedSize = data.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return maxBytes + 1 }
                return fn(d, maxBytes, s, data.count)
            }
        }
        guard decodedSize > 0 && decodedSize <= maxBytes else { return nil }
        output.count = decodedSize
        return output
    }
}

struct ContactMeta: Sendable {
    let username: String
    let displayName: String
    let nickname: String
    let remark: String
    let alias: String
    let kind: String // friend | group | official
    let tableName: String
}

struct DayActivity: Identifiable, Sendable {
    let date: Date
    let count: Int
    var id: Date { date }
}

struct TypeSlice: Identifiable, Sendable {
    let label: String
    let count: Int
    var id: String { label }
}

struct OnThisDayMemory: Identifiable, Sendable {
    let id: String
    let yearsAgo: Int
    let conversation: String
    let username: String
    let time: String
    let text: String
}

struct QuickStats: Sendable {
    let totalMessages: Int
    let sentCount: Int
    let receivedCount: Int
    let conversationCount: Int
    let activeDays: Int
    let longestStreak: Int
    let earliestUnix: Int64?
    let latestUnix: Int64?
    let dailyMap: [Date: Int]
    let dailyCounts: [DayActivity]
    let hourlyCounts: [Int]
    let typeSlices: [TypeSlice]
    let onThisDay: [OnThisDayMemory]
}

/// Fast, strictly read-only in-process SQLite3 reader over a decrypted cache directory.
/// Opens each shard ONCE per scan instead of once per table (20x–50x faster on large accounts).
final class LocalStore: @unchecked Sendable {
    let cacheDir: URL
    let accountId: String
    private(set) var ownerWxid: String = ""
    private(set) var ownerNickname: String = ""
    private var contacts: [String: ContactMeta] = [:]
    private var byTable: [String: ContactMeta] = [:]
    private var sessionSummaries: [String: String] = [:]
    private var shards: [URL] = []
    private var shardToTables: [URL: [String]] = [:]
    private var tableToShards: [String: [URL]] = [:]
    private var name2IdCache: [URL: [Int64: String]] = [:]
    private var cachedStats: QuickStats?
    private let lock = NSLock()
    private var loaded = false

    private static let tz = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = tz
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    init(cacheDir: URL, accountId: String) {
        self.cacheDir = cacheDir
        self.accountId = accountId
    }

    private func md5Hex(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func openRO(_ url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        let encoded = url.absoluteString + "?mode=ro&immutable=1"
        if sqlite3_open_v2(encoded, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;", nil, nil, nil)
            return db
        }
        if let db { sqlite3_close(db) }
        return nil
    }

    private func colString(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    private func ensureLoaded() {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return }
        loaded = true

        let fm = FileManager.default
        let contactURL: URL
        let sessionURL: URL
        let msgDir: URL
        if fm.fileExists(atPath: cacheDir.appendingPathComponent("contact.db").path) {
            contactURL = cacheDir.appendingPathComponent("contact.db")
            sessionURL = cacheDir.appendingPathComponent("session.db")
            msgDir = cacheDir
        } else {
            contactURL = cacheDir.appendingPathComponent("contact/contact.db")
            sessionURL = cacheDir.appendingPathComponent("session/session.db")
            msgDir = cacheDir.appendingPathComponent("message")
        }

        if let urls = try? fm.contentsOfDirectory(at: msgDir, includingPropertiesForKeys: nil) {
            let pattern = try! NSRegularExpression(pattern: #"^message_(\d+)\.db$"#)
            shards = urls.compactMap { u -> (Int, URL)? in
                let name = u.lastPathComponent
                let range = NSRange(name.startIndex..., in: name)
                guard let m = pattern.firstMatch(in: name, range: range),
                      let r = Range(m.range(at: 1), in: name),
                      let n = Int(name[r]) else { return nil }
                return (n, u)
            }.sorted { $0.0 < $1.0 }.map { $0.1 }
        }

        if let db = openRO(contactURL) {
            defer { sqlite3_close(db) }
            for tbl in ["contact", "stranger"] {
                var stmt: OpaquePointer?
                let sql = "SELECT username, nick_name, remark, alias FROM \(tbl)"
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let u = colString(stmt, 0)
                    if u.isEmpty || contacts[u] != nil { continue }
                    let nick = colString(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
                    let remark = colString(stmt, 2).trimmingCharacters(in: .whitespacesAndNewlines)
                    let alias = colString(stmt, 3).trimmingCharacters(in: .whitespacesAndNewlines)
                    let display = !remark.isEmpty ? remark : (!nick.isEmpty ? nick : (!alias.isEmpty ? alias : u))
                    let kind = u.hasSuffix("@chatroom") ? "group" : (u.hasPrefix("gh_") ? "official" : "friend")
                    let table = "msg_" + md5Hex(u)
                    let meta = ContactMeta(username: u, displayName: display, nickname: nick, remark: remark, alias: alias, kind: kind, tableName: table)
                    contacts[u] = meta
                    byTable[table] = meta
                }
            }
        }

        // Optional clean last-message summaries from session.db (zero XML leak).
        if let sdb = openRO(sessionURL) {
            defer { sqlite3_close(sdb) }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(sdb, "SELECT username, summary, last_msg_type FROM SessionTable", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let uname = colString(stmt, 0)
                    let rawSummary = colString(stmt, 1)
                    let mType = Int(sqlite3_column_int64(stmt, 2) & 0xFFFF_FFFF)
                    if uname.isEmpty || rawSummary.isEmpty { continue }
                    let parsed = MessageParser.parse(raw: rawSummary, baseType: mType == 0 ? 1 : mType, isGroup: uname.hasSuffix("@chatroom"))
                    let clean = parsed.displayText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty && !clean.contains("<msg") {
                        sessionSummaries[uname] = String(clean.prefix(48))
                    }
                }
            }
        }

        let ownerCandidates: [String] = {
            var arr = [String]()
            if let idx = accountId.lastIndex(of: "_") { arr.append(String(accountId[..<idx])) }
            if !accountId.isEmpty { arr.append(accountId) }
            return arr
        }()
        ownerWxid = ownerCandidates.first ?? ""

        for shard in shards {
            guard let db = openRO(shard) else { continue }
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            var matched = [String]()
            if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table'", -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let name = colString(stmt, 0)
                    let low = name.lowercased()
                    if low.hasPrefix("msg_") && byTable[low] != nil {
                        tableToShards[low, default: []].append(shard)
                        matched.append(low)
                    } else if low == "name2id" {
                        var map = [Int64: String]()
                        var nStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "SELECT rowid, user_name FROM \"\(name)\"", -1, &nStmt, nil) == SQLITE_OK {
                            while sqlite3_step(nStmt) == SQLITE_ROW {
                                let rid = sqlite3_column_int64(nStmt, 0)
                                let uname = colString(nStmt, 1)
                                map[rid] = uname
                                if ownerCandidates.contains(uname) { ownerWxid = uname }
                            }
                            sqlite3_finalize(nStmt)
                        }
                        name2IdCache[shard] = map
                    }
                }
                sqlite3_finalize(stmt)
            }
            shardToTables[shard] = matched
        }

        if let me = contacts[ownerWxid] {
            ownerNickname = !me.nickname.isEmpty ? me.nickname : (!me.alias.isEmpty ? me.alias : me.displayName)
        }
    }

    func conversations(query: String = "", kind: String = "all") -> [ConversationItem] {
        ensureLoaded()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let k = kind.lowercased()
        var counts = [String: Int]()
        var latest = [String: Int64]()

        // Batched per shard: opens each .db file ONCE instead of once per conversation.
        for shard in shards {
            guard let tables = shardToTables[shard], !tables.isEmpty else { continue }
            let filtered = tables.filter { low in
                guard let meta = byTable[low] else { return false }
                if k != "all" && meta.kind != k { return false }
                if !q.isEmpty {
                    let blob = "\(meta.displayName) \(meta.nickname) \(meta.remark) \(meta.alias) \(meta.username)".lowercased()
                    if !blob.contains(q) { return false }
                }
                return true
            }
            guard !filtered.isEmpty, let db = openRO(shard) else { continue }
            defer { sqlite3_close(db) }
            for low in filtered {
                var stmt: OpaquePointer?
                let sql = "SELECT COUNT(*), MAX(create_time) FROM \"\(low)\""
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        let c = Int(sqlite3_column_int64(stmt, 0))
                        if c > 0 {
                            counts[low, default: 0] += c
                            let mx = sqlite3_column_int64(stmt, 1)
                            latest[low] = max(latest[low] ?? 0, mx)
                        }
                    }
                    sqlite3_finalize(stmt)
                }
            }
        }

        return counts.compactMap { lowTable, count in
            guard let meta = byTable[lowTable] else { return nil }
            let ts = latest[lowTable]
            let iso = ts.map { Self.isoFormatter.string(from: Date(timeIntervalSince1970: TimeInterval($0))) }
            return ConversationItem(
                username: meta.username,
                displayName: meta.displayName,
                kind: meta.kind,
                messageCount: count,
                latestTimeIso: iso,
                lastSummary: sessionSummaries[meta.username]
            )
        }.sorted { a, b in
            let ta = a.latestTimeIso ?? ""
            let tb = b.latestTimeIso ?? ""
            if ta != tb { return ta > tb }
            if a.messageCount != b.messageCount { return a.messageCount > b.messageCount }
            return a.displayName < b.displayName
        }
    }

    private func decodeContent(_ stmt: OpaquePointer?, contentIdx: Int32, ctFlag: Int64) -> String {
        let colType = sqlite3_column_type(stmt, contentIdx)
        if colType == SQLITE_NULL { return "" }
        if colType == SQLITE_TEXT { return colString(stmt, contentIdx) }
        if colType == SQLITE_BLOB {
            let len = Int(sqlite3_column_bytes(stmt, contentIdx))
            guard len > 0, let ptr = sqlite3_column_blob(stmt, contentIdx) else { return "" }
            let raw = Data(bytes: ptr, count: len)
            let isZstd = ctFlag == 4 || (raw.count >= 4 && raw[0] == 0x28 && raw[1] == 0xB5 && raw[2] == 0x2F && raw[3] == 0xFD)
            if isZstd, let dec = ZstdDecoder.shared.decompress(raw) {
                return String(decoding: dec, as: UTF8.self)
            }
            return String(decoding: raw, as: UTF8.self)
        }
        return colString(stmt, contentIdx)
    }

    func messages(username: String, query: String = "", limit: Int = 100, beforeUnix: Int64? = nil) -> [ChatMessageItem] {
        ensureLoaded()
        guard let meta = contacts[username], let shardList = tableToShards[meta.tableName] else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isGroup = meta.kind == "group"
        var collected = [ChatMessageItem]()

        for shard in shardList {
            guard let db = openRO(shard) else { continue }
            defer { sqlite3_close(db) }
            let n2i = name2IdCache[shard] ?? [:]

            var stmt: OpaquePointer?
            let whereBefore = beforeUnix != nil ? "WHERE create_time < ?" : ""
            let sql = q.isEmpty
                ? "SELECT local_id, server_id, create_time, local_type, real_sender_id, message_content, WCDB_CT_message_content FROM \"\(meta.tableName)\" \(whereBefore) ORDER BY create_time DESC, local_id DESC LIMIT ?"
                : "SELECT local_id, server_id, create_time, local_type, real_sender_id, message_content, WCDB_CT_message_content FROM \"\(meta.tableName)\" \(whereBefore) ORDER BY create_time DESC, local_id DESC LIMIT 2500"

            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK { continue }
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            if let beforeUnix {
                sqlite3_bind_int64(stmt, bindIdx, beforeUnix)
                bindIdx += 1
            }
            if q.isEmpty { sqlite3_bind_int(stmt, bindIdx, Int32(limit)) }

            while sqlite3_step(stmt) == SQLITE_ROW {
                let lid = sqlite3_column_int64(stmt, 0)
                let sid = colString(stmt, 1)
                let ts = sqlite3_column_int64(stmt, 2)
                let baseType = Int(sqlite3_column_int64(stmt, 3) & 0xFFFF_FFFF)
                let rsid = sqlite3_column_int64(stmt, 4)
                let ctFlag = sqlite3_column_int64(stmt, 6)
                let rawText = decodeContent(stmt, contentIdx: 5, ctFlag: ctFlag)
                let parsed = MessageParser.parse(raw: rawText, baseType: baseType, isGroup: isGroup)
                let text = parsed.displayText
                if !q.isEmpty && !text.lowercased().contains(q) && !parsed.title.lowercased().contains(q) {
                    continue
                }
                let kindLabel = MessageParser.kindLabels[baseType] ?? "消息"
                let senderWxid = n2i[rsid] ?? ""
                let isSelf: Bool
                if isGroup {
                    isSelf = !senderWxid.isEmpty && !ownerWxid.isEmpty ? (senderWxid == ownerWxid) : (rsid == 0)
                } else {
                    isSelf = !senderWxid.isEmpty ? (senderWxid != meta.username) : (rsid == 0)
                }
                let senderName = isSelf ? "我" : (contacts[senderWxid]?.displayName ?? meta.displayName)
                let iso = Self.isoFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
                collected.append(ChatMessageItem(
                    serverId: sid, localId: String(lid), time: iso,
                    isSelf: isSelf, sender: senderName, kind: kindLabel,
                    text: text, parsed: parsed
                ))
                if collected.count >= limit && !q.isEmpty { break }
            }
        }

        collected.sort {
            if $0.time != $1.time { return $0.time < $1.time }
            return (Int64($0.localId) ?? 0) < (Int64($1.localId) ?? 0)
        }
        if collected.count > limit { return Array(collected.suffix(limit)) }
        return collected
    }

    func quickStats() -> QuickStats {
        ensureLoaded()
        lock.lock()
        if let cached = cachedStats {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.tz
        let today = cal.dateComponents([.year, .month, .day], from: Date())

        var total = 0
        var sentCount = 0
        var minTs: Int64?
        var maxTs: Int64?
        var daily = [Date: Int]()
        var hourly = Array(repeating: 0, count: 24)
        var typeCounts = [String: Int]()
        var memories = [OnThisDayMemory]()

        // Batched per shard: opens each .db file ONCE.
        for shard in shards {
            guard let tables = shardToTables[shard], !tables.isEmpty, let db = openRO(shard) else { continue }
            defer { sqlite3_close(db) }
            let n2i = name2IdCache[shard] ?? [:]

            for lowTable in tables {
                guard let meta = byTable[lowTable] else { continue }
                let isGroup = meta.kind == "group"
                var stmt: OpaquePointer?
                let sql = "SELECT create_time, local_type, real_sender_id FROM \"\(lowTable)\""
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let ts = sqlite3_column_int64(stmt, 0)
                    guard ts > 946_684_800 else { continue }
                    let baseType = Int(sqlite3_column_int64(stmt, 1) & 0xFFFF_FFFF)
                    let rsid = sqlite3_column_int64(stmt, 2)
                    total += 1
                    minTs = min(minTs ?? ts, ts)
                    maxTs = max(maxTs ?? ts, ts)

                    let senderWxid = n2i[rsid] ?? ""
                    let isSelf: Bool
                    if isGroup {
                        isSelf = !senderWxid.isEmpty && !ownerWxid.isEmpty ? (senderWxid == ownerWxid) : (rsid == 0)
                    } else {
                        isSelf = !senderWxid.isEmpty ? (senderWxid != meta.username) : (rsid == 0)
                    }
                    if isSelf { sentCount += 1 }

                    let label = MessageParser.kindLabels[baseType] ?? "其他"
                    typeCounts[label, default: 0] += 1

                    let d = Date(timeIntervalSince1970: TimeInterval(ts))
                    let comps = cal.dateComponents([.year, .month, .day, .hour], from: d)
                    if let dayStart = cal.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day)) {
                        daily[dayStart, default: 0] += 1
                    }
                    if let h = comps.hour, (0..<24).contains(h) { hourly[h] += 1 }
                }
                sqlite3_finalize(stmt)

                if memories.count < 6 && meta.kind != "official" {
                    var mStmt: OpaquePointer?
                    let mSql = "SELECT create_time, message_content, WCDB_CT_message_content FROM \"\(lowTable)\" WHERE (local_type & 4294967295) = 1 ORDER BY create_time DESC LIMIT 200"
                    if sqlite3_prepare_v2(db, mSql, -1, &mStmt, nil) == SQLITE_OK {
                        while sqlite3_step(mStmt) == SQLITE_ROW {
                            let ts = sqlite3_column_int64(mStmt, 0)
                            let d = Date(timeIntervalSince1970: TimeInterval(ts))
                            let c = cal.dateComponents([.year, .month, .day], from: d)
                            if let y = c.year, let ty = today.year, y < ty, c.month == today.month, c.day == today.day {
                                var txt = decodeContent(mStmt, contentIdx: 1, ctFlag: sqlite3_column_int64(mStmt, 2))
                                if isGroup { txt = MessageParser.stripGroupPrefix(txt) }
                                txt = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                                if txt.count >= 4 {
                                    memories.append(OnThisDayMemory(
                                        id: "\(lowTable)-\(ts)",
                                        yearsAgo: ty - y,
                                        conversation: meta.displayName,
                                        username: meta.username,
                                        time: Self.isoFormatter.string(from: d),
                                        text: String(txt.prefix(80))
                                    ))
                                    break
                                }
                            }
                        }
                        sqlite3_finalize(mStmt)
                    }
                }
            }
        }

        let sortedDays = daily.map { DayActivity(date: $0.key, count: $0.value) }.sorted { $0.date < $1.date }
        var bestStreak = 0
        var curStreak = 0
        var prevDay: Date?
        for item in sortedDays {
            if let p = prevDay, let diff = cal.dateComponents([.day], from: p, to: item.date).day, diff == 1 {
                curStreak += 1
            } else {
                curStreak = 1
            }
            bestStreak = max(bestStreak, curStreak)
            prevDay = item.date
        }

        let slices = typeCounts.map { TypeSlice(label: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
            .prefix(6)

        let stats = QuickStats(
            totalMessages: total,
            sentCount: sentCount,
            receivedCount: max(0, total - sentCount),
            conversationCount: tableToShards.count,
            activeDays: daily.count,
            longestStreak: bestStreak,
            earliestUnix: minTs,
            latestUnix: maxTs,
            dailyMap: daily,
            dailyCounts: sortedDays,
            hourlyCounts: hourly,
            typeSlices: Array(slices),
            onThisDay: memories
        )
        lock.lock()
        cachedStats = stats
        lock.unlock()
        return stats
    }

    static func formatMarkdownForAI(conversation: String, messages: [ChatMessageItem], anonymize: Bool) -> String {
        var aliasMap = [String: String]()
        var lines = [
            "### 对话：\(anonymize ? "会话" : conversation)",
            "消息条数：\(messages.count)",
            ""
        ]
        for m in messages {
            let speaker: String
            if anonymize {
                if m.isSelf {
                    speaker = "我"
                } else if let existing = aliasMap[m.sender] {
                    speaker = existing
                } else {
                    let tag = "联系人\(aliasMap.count + 1)"
                    aliasMap[m.sender] = tag
                    speaker = tag
                }
            } else {
                speaker = m.sender
            }
            let t = String(m.time.prefix(19)).replacingOccurrences(of: "T", with: " ")
            lines.append("**[\(t)] \(speaker)**: \(m.text)")
        }
        return lines.joined(separator: "\n")
    }
}
