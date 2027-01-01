import Foundation
import SQLite3

struct GoldenCase: Decodable {
    let id: String
    let baseType: Int
    let isGroup: Bool
    let raw: String
    let expectKind: String
    let expectContains: String
}

@main struct V2CoreTests {
    static func main() throws {
        // 1. Golden Corpus (50+ synthetic XML/system/malformed cases)
        let corpusURL = URL(fileURLWithPath: "Tests/GoldenCorpus/cases.json")
        let corpusData = try Data(contentsOf: corpusURL)
        let cases = try JSONDecoder().decode([GoldenCase].self, from: corpusData)
        precondition(cases.count >= 50, "Expected >=50 Golden Corpus cases, got \(cases.count)")
        for c in cases {
            let parsed = WeChatXMLParser.parse(raw: c.raw, baseType: c.baseType, isGroup: c.isGroup)
            let kindName: String
            switch parsed.kind {
            case .miniProgram: kindName = "miniProgram"
            case .contactCard: kindName = "contactCard"
            case .redPacket: kindName = "redPacket"
            default: kindName = parsed.kind.rawValue
            }
            precondition(kindName == c.expectKind, "Golden \(c.id): expected kind \(c.expectKind), got \(kindName) (\(parsed.displayText))")
            if !c.expectContains.isEmpty {
                precondition(parsed.displayText.contains(c.expectContains), "Golden \(c.id): expected '\(c.expectContains)' in '\(parsed.displayText)'")
            }
        }
        print("Golden Corpus OK (\(cases.count) cases)")

        // 2. APFS clonefile + backup/Spotlight hardening + orphan sweep
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wdesk-v2-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try APFSStorage.hardenDataDirectory(tmp)
        let noIndex = tmp.appendingPathComponent(".metadata_never_index")
        precondition(FileManager.default.fileExists(atPath: noIndex.path), ".metadata_never_index missing")
        let srcFile = tmp.appendingPathComponent("orig.bin")
        let dstFile = tmp.appendingPathComponent("clone.bin")
        try Data("apfs-test".utf8).write(to: srcFile)
        try APFSStorage.cloneItem(at: srcFile, to: dstFile)
        let clonedData = try Data(contentsOf: dstFile)
        precondition(clonedData == Data("apfs-test".utf8), "APFS clone content mismatch")

        let fakeOrphan = tmp.appendingPathComponent("readable-clients")
        try FileManager.default.createDirectory(at: fakeOrphan, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 4096).write(to: fakeOrphan.appendingPathComponent("junk.bin"))
        let freed = APFSStorage.sweepOrphanTempDirs(in: tmp)
        precondition(freed >= 4096 && !FileManager.default.fileExists(atPath: fakeOrphan.path), "Orphan sweep failed")
        print("APFSStorage OK")

        // 3. KeychainManager protocol via MemorySecretStore
        let memStore = MemorySecretStore()
        let keyHex = KeychainManager.generateRawKeyHex(bytes: 32)
        precondition(keyHex.count == 64 && keyHex.allSatisfy(\.isHexDigit))
        try memStore.set(account: "vault", value: keyHex)
        precondition(memStore.get(account: "vault") == keyHex)
        memStore.delete(account: "vault")
        precondition(memStore.get(account: "vault") == nil)
        print("SecretStore OK")

        // 4. Encrypted CJK FTS5 search index (SQLCipher raw 256-bit key)
        if SQLCipherRuntime.shared.isAvailable {
            let idxURL = tmp.appendingPathComponent("search_index.db")
            let indexer = try EncryptedFTS5Indexer(dbURL: idxURL, rawKeyHex: keyHex)
            let demo = SyntheticArchiveGenerator.generate(messageCount: 1500)
            let rows = demo.messages.map {
                (id: $0.id, archiveId: $0.accountId, chatId: $0.chatId, chatName: $0.chatName, senderName: $0.senderName, kind: $0.kind, timestampUnix: $0.timestampUnix, body: $0.body)
            }
            try indexer.insertBatch(rows)

            let t0 = CFAbsoluteTimeGetCurrent()
            let hits = try indexer.search(query: "西湖 type:text", limit: 20)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            precondition(!hits.isEmpty, "CJK FTS5 should find '西湖'")
            precondition(ms < 50.0, "FTS5 search too slow: \(ms) ms")

            // Verify unencrypted sqlite3 CANNOT read search_index.db
            var plainDB: OpaquePointer?
            let openRC = sqlite3_open_v2(idxURL.path, &plainDB, SQLITE_OPEN_READONLY, nil)
            if openRC == SQLITE_OK, let pdb = plainDB {
                var stmt: OpaquePointer?
                let prepRC = sqlite3_prepare_v2(pdb, "SELECT name FROM sqlite_master", -1, &stmt, nil)
                let stepRC = prepRC == SQLITE_OK ? sqlite3_step(stmt) : SQLITE_ERROR
                sqlite3_finalize(stmt)
                sqlite3_close(pdb)
                precondition(prepRC != SQLITE_OK || stepRC != SQLITE_ROW, "search_index.db MUST be encrypted!")
            } else if let plainDB {
                sqlite3_close(plainDB)
            }
            print(String(format: "EncryptedFTS5Indexer OK (hits=%d, %.1f ms)", hits.count, ms))
        } else {
            print("SKIP: SQLCipherRuntime unavailable")
        }

        // 5. PIIPseudonymizer (checksums + consistent placeholders + rescan)
        precondition(PIIPseudonymizer.isValidChineseID("11010519491231002X"), "Valid CN ID failed Mod 11-2")
        precondition(!PIIPseudonymizer.isValidChineseID("110105194912310021"), "Invalid CN ID passed Mod 11-2")
        precondition(PIIPseudonymizer.isValidLuhn("4532015112830366"), "Valid Luhn failed")
        precondition(!PIIPseudonymizer.isValidLuhn("4532015112830367"), "Invalid Luhn passed")

        let pii = PIIPseudonymizer(sessionConsistent: true)
        let sample = "电话 13800138000 和 13800138000，身份证 11010519491231002X，邮箱 alice@example.com，链接 https://example.com/?token=secret999"
        let red = pii.redact(sample, useNER: false)
        precondition(red.rescanClean, "Rescan must report clean: \(red.text)")
        precondition(!red.text.contains("13800138000"), "Phone leaked")
        precondition(!red.text.contains("11010519491231002X"), "ID leaked")
        precondition(!red.text.contains("alice@example.com"), "Email leaked")
        precondition(!red.text.contains("secret999"), "Token URL leaked")
        let phoneTagCount = red.text.components(separatedBy: "[手机_1]").count - 1
        precondition(phoneTagCount == 2, "Session-consistent placeholder should reuse [手机_1], got: \(red.text)")
        print("PIIPseudonymizer OK (redacted=\(red.count))")

        // 6. MCPApprovalGate (scope + approval + kill-switch)
        let gate = MCPApprovalGate(policy: ScopePolicy(allowedArchiveIds: ["demo_main"], allowedContacts: [], deniedContacts: ["blocked_user"], maxWindowDays: 90, requireRedaction: true))
        let okReq = GateRequest(callerName: "Codex", toolName: "search_memory", querySummary: "test", requestedArchiveId: "demo_main", requestedWindowDays: 30)
        precondition(gate.evaluate(okReq).decision == .autoAllowed)
        let denyReq = GateRequest(callerName: "Codex", toolName: "search_memory", querySummary: "test", requestedArchiveId: "demo_main", requestedContact: "blocked_user")
        precondition(gate.evaluate(denyReq).decision == .blockedDeniedContact)
        let wideReq = GateRequest(callerName: "Codex", toolName: "build_context", querySummary: "test", requestedArchiveId: "demo_main", requestedWindowDays: 365)
        precondition(gate.evaluate(wideReq).decision == .needsApproval)
        let unredReq = GateRequest(callerName: "Codex", toolName: "search_memory", querySummary: "test", requestedArchiveId: "demo_main", requestsUnredacted: true)
        precondition(gate.evaluate(unredReq).decision == .needsApproval)
        gate.tripCircuitBreaker()
        precondition(gate.evaluate(okReq).decision == .blockedCircuitBreaker)
        print("MCPApprovalGate OK")

        // 7. SyntheticArchiveGenerator (--demo 5,000 messages)
        let demo = SyntheticArchiveGenerator.generate(messageCount: 5000)
        precondition(demo.accounts.count == 3 && demo.contacts.count == 20 && demo.messages.count == 5000)
        print("SyntheticArchiveGenerator OK (5000 messages)")
    }
}
