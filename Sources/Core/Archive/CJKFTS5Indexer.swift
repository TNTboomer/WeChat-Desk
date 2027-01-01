import Foundation
import CoreFoundation

/// Zero-dictionary CJK + Latin tokenizer built on Apple's `CFStringTokenizer`
/// plus bigram fallback, feeding standard SQLite FTS5 (`unicode61 remove_diacritics 2`).
public enum CJKTokenizer {
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value)
    }

    /// Emits CFStringTokenizer word tokens plus contiguous CJK character bigrams so
    /// cross-boundary queries (e.g. "西湖" inside "西 / 湖边") match 100% reliably.
    public static func tokenize(_ text: String, includeBigrams: Bool = true) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cfString = trimmed as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(cfString))
        let locale = Locale(identifier: "zh_CN") as CFLocale
        var tokens: [String] = []
        var seen = Set<String>()

        func add(_ s: String) {
            if !s.isEmpty && seen.insert(s).inserted { tokens.append(s) }
        }

        if let tokenizer = CFStringTokenizerCreate(kCFAllocatorDefault, cfString, range, kCFStringTokenizerUnitWord, locale) {
            var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            while tokenType != [] {
                let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if r.length > 0, let sub = CFStringCreateWithSubstring(kCFAllocatorDefault, cfString, r) {
                    add((sub as String).lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
                }
                tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            }
        }

        if includeBigrams {
            var run: [Unicode.Scalar] = []
            func flushRun() {
                if run.count >= 2 {
                    for i in 0..<(run.count - 1) {
                        var bg = String.UnicodeScalarView()
                        bg.append(run[i])
                        bg.append(run[i + 1])
                        add(String(bg))
                    }
                }
                run.removeAll(keepingCapacity: true)
            }
            for scalar in trimmed.unicodeScalars {
                if isCJK(scalar) { run.append(scalar) }
                else { flushRun() }
            }
            flushRun()
        }
        return tokens.joined(separator: " ")
    }
}

/// Structured query parser for the `⌘K` global memory search bar.
/// Supports: `from:联系人`, `in:群名`, `type:link|file|image|quote|text`, `since:7d|30d|1y`, `2024..2026`.
public struct MemoryQuery: Equatable, Sendable {
    public var keywords: [String] = []
    public var fromContact: String?
    public var inChat: String?
    public var typeFilter: String?
    public var sinceUnix: Int64?
    public var untilUnix: Int64?

    public static func parse(_ raw: String, now: Date = Date()) -> MemoryQuery {
        var out = MemoryQuery()
        let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        let cal = Calendar(identifier: .gregorian)

        for part in parts {
            let low = part.lowercased()
            if low.hasPrefix("from:") {
                let v = String(part.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !v.isEmpty { out.fromContact = v }
            } else if low.hasPrefix("in:") {
                let v = String(part.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !v.isEmpty { out.inChat = v }
            } else if low.hasPrefix("type:") {
                let v = String(low.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !v.isEmpty { out.typeFilter = v }
            } else if low.hasPrefix("since:") {
                let v = String(low.dropFirst(6))
                if v.hasSuffix("d"), let n = Int(v.dropLast()), n > 0 {
                    out.sinceUnix = Int64(now.addingTimeInterval(-Double(n) * 86400).timeIntervalSince1970)
                } else if v.hasSuffix("y"), let n = Int(v.dropLast()), n > 0 {
                    if let d = cal.date(byAdding: .year, value: -n, to: now) {
                        out.sinceUnix = Int64(d.timeIntervalSince1970)
                    }
                }
            } else if let rangeSep = part.range(of: "..") {
                let left = String(part[..<rangeSep.lowerBound])
                let right = String(part[rangeSep.upperBound...])
                if left.count == 4, right.count == 4, let y1 = Int(left), let y2 = Int(right) {
                    let lo = min(y1, y2), hi = max(y1, y2)
                    if let d1 = cal.date(from: DateComponents(year: lo, month: 1, day: 1)),
                       let d2 = cal.date(from: DateComponents(year: hi, month: 12, day: 31, hour: 23, minute: 59, second: 59)) {
                        out.sinceUnix = Int64(d1.timeIntervalSince1970)
                        out.untilUnix = Int64(d2.timeIntervalSince1970)
                    }
                } else {
                    out.keywords.append(part)
                }
            } else {
                out.keywords.append(part)
            }
        }
        return out
    }

    public var ftsMatchExpression: String {
        let toks = keywords.flatMap { CJKTokenizer.tokenize($0, includeBigrams: false).split(separator: " ").map(String.init) }
        var uniq = [String]()
        var seen = Set<String>()
        for t in toks where !t.isEmpty && seen.insert(t).inserted {
            let escaped = t.replacingOccurrences(of: "\"", with: "")
            if !escaped.isEmpty { uniq.append("\"\(escaped)\"") }
        }
        return uniq.joined(separator: " AND ")
    }
}

public struct SearchHit: Identifiable, Equatable, Sendable {
    public let id: String
    public let archiveId: String
    public let chatId: String
    public let chatName: String
    public let senderName: String
    public let kind: String
    public let timestampUnix: Int64
    public let body: String
}

/// SQLCipher-encrypted FTS5 search index (`search_index.db`).
/// Never writes plaintext message bodies to disk.
public final class EncryptedFTS5Indexer: @unchecked Sendable {
    private let dbURL: URL
    private let rawKeyHex: String
    private let runtime: SQLCipherRuntime
    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(dbURL: URL, rawKeyHex: String, runtime: SQLCipherRuntime = .shared) throws {
        self.dbURL = dbURL
        self.rawKeyHex = rawKeyHex
        self.runtime = runtime
        let handle = try runtime.openEncrypted(url: dbURL, rawKeyHex: rawKeyHex, readOnly: false)
        self.db = handle
        try runtime.execSQL(handle, """
            PRAGMA journal_mode = WAL;
            CREATE VIRTUAL TABLE IF NOT EXISTS msg_fts USING fts5(
                msg_id UNINDEXED,
                archive_id UNINDEXED,
                chat_id UNINDEXED,
                chat_name,
                sender_name,
                kind UNINDEXED,
                timestamp_unix UNINDEXED,
                raw_body UNINDEXED,
                tokenized_text,
                tokenize = 'unicode61 remove_diacritics 2'
            );
        """)
    }

    deinit {
        lock.lock()
        runtime.closeDB(db)
        db = nil
        lock.unlock()
    }

    public func beginBatch() throws {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return }
        try runtime.execSQL(db, "BEGIN IMMEDIATE;")
    }

    public func commitBatch() throws {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return }
        try runtime.execSQL(db, "COMMIT;")
    }

    public func insertBatch(_ rows: [(id: String, archiveId: String, chatId: String, chatName: String, senderName: String, kind: String, timestampUnix: Int64, body: String)]) throws {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw SQLCipherError.openFailed("closed") }
        try runtime.execSQL(db, "BEGIN IMMEDIATE;")
        do {
            let stmt = try runtime.prepare(db, """
                INSERT INTO msg_fts (msg_id, archive_id, chat_id, chat_name, sender_name, kind, timestamp_unix, raw_body, tokenized_text)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
            defer { _ = runtime.finalize?(stmt) }
            for r in rows {
                _ = runtime.reset?(stmt)
                _ = runtime.clearBindings?(stmt)
                let tok = CJKTokenizer.tokenize(r.body)
                runtime.bindString(stmt, 1, r.id)
                runtime.bindString(stmt, 2, r.archiveId)
                runtime.bindString(stmt, 3, r.chatId)
                runtime.bindString(stmt, 4, r.chatName)
                runtime.bindString(stmt, 5, r.senderName)
                runtime.bindString(stmt, 6, r.kind)
                _ = runtime.bindInt64?(stmt, 7, r.timestampUnix)
                runtime.bindString(stmt, 8, r.body)
                runtime.bindString(stmt, 9, tok)
                _ = runtime.step?(stmt)
            }
            try runtime.execSQL(db, "COMMIT;")
        } catch {
            try? runtime.execSQL(db, "ROLLBACK;")
            throw error
        }
    }

    public func search(query rawQuery: String, limit: Int = 40) throws -> [SearchHit] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw SQLCipherError.openFailed("closed") }
        let mq = MemoryQuery.parse(rawQuery)
        var clauses: [String] = []
        var bindStrings: [String] = []
        var bindInts: [Int64] = []

        let fts = mq.ftsMatchExpression
        if !fts.isEmpty {
            clauses.append("msg_fts MATCH ?")
            bindStrings.append(fts)
        }
        if let from = mq.fromContact {
            clauses.append("sender_name LIKE ?")
            bindStrings.append("%\(from)%")
        }
        if let chat = mq.inChat {
            clauses.append("chat_name LIKE ?")
            bindStrings.append("%\(chat)%")
        }
        if let kind = mq.typeFilter {
            clauses.append("kind = ?")
            bindStrings.append(kind)
        }
        if let since = mq.sinceUnix {
            clauses.append("timestamp_unix >= ?")
            bindInts.append(since)
        }
        if let until = mq.untilUnix {
            clauses.append("timestamp_unix <= ?")
            bindInts.append(until)
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT msg_id, archive_id, chat_id, chat_name, sender_name, kind, timestamp_unix, raw_body
            FROM msg_fts \(whereSQL)
            ORDER BY timestamp_unix DESC
            LIMIT \(max(1, min(200, limit)))
        """
        let stmt = try runtime.prepare(db, sql)
        defer { _ = runtime.finalize?(stmt) }

        var idx: Int32 = 1
        // Bind strictly in clause order matching SQL generation above
        if !fts.isEmpty { runtime.bindString(stmt, idx, fts); idx += 1 }
        if let from = mq.fromContact { runtime.bindString(stmt, idx, "%\(from)%"); idx += 1 }
        if let chat = mq.inChat { runtime.bindString(stmt, idx, "%\(chat)%"); idx += 1 }
        if let kind = mq.typeFilter { runtime.bindString(stmt, idx, kind); idx += 1 }
        if let since = mq.sinceUnix { _ = runtime.bindInt64?(stmt, idx, since); idx += 1 }
        if let until = mq.untilUnix { _ = runtime.bindInt64?(stmt, idx, until); idx += 1 }

        var hits: [SearchHit] = []
        while runtime.step?(stmt) == SQLCipherRuntime.SQLITE_ROW {
            hits.append(SearchHit(
                id: runtime.columnString(stmt, 0),
                archiveId: runtime.columnString(stmt, 1),
                chatId: runtime.columnString(stmt, 2),
                chatName: runtime.columnString(stmt, 3),
                senderName: runtime.columnString(stmt, 4),
                kind: runtime.columnString(stmt, 5),
                timestampUnix: runtime.colInt64?(stmt, 6) ?? 0,
                body: runtime.columnString(stmt, 7)
            ))
        }
        return hits
    }
}
