# WeChat Desk v2.0 Architectural Decision Record (ADR)

Status: Accepted · Baseline: `v1.0.0` (`0331368`) → Target: `v2.0.0`

## ADR-01 · Product Identity: Local Memory Library + AI Privacy Gate + Clone Bench
WeChat Desk v2.0 shifts from a five-tab utility toolbox to a calm, four-tab native macOS experience (`对话 / 记忆 / 分身 / AI 闸门`), plus a unified data-source capsule and standard `⌘,` Settings window. Historical archives remain independently readable even when WeChat updates.

## ADR-02 · Pragmatic Packaging: Swift Core + Embedded Runtime + Modular Sockets
To deliver a true drag-and-drop `.app` with zero external Homebrew or system Python setup while preserving fast iteration, v2.0 embeds `libsqlcipher.dylib`, its `libcrypto` dependency, and `libzstd.dylib` (plus optional relocatable socket runtime) inside `WeChat Desk.app/Contents/Frameworks/` with `@rpath` rewriting. Core sockets (`Sockets/ArchiveCore/`, `Sockets/CloneKit/`, `Sockets/PIIMCP/`) keep clean module boundaries for future standalone extraction.

## ADR-03 · Four-Tier Data Security & Zero Plaintext Cache
- **L1**: Keys live only in macOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
- **L2**: Unified `archive.db` and `search_index.db` are SQLCipher-encrypted using a random 256-bit raw hex key (`PRAGMA key = "x'<64hex>'"`) for instant open with zero PBKDF2 stall.
- **L3**: Temporary capture clones and WAL snapshots use APFS `clonefile(2)` Copy-on-Write, cleaned in `defer` and swept on cold launch; data directory sets `isExcludedFromBackup = true` and `.metadata_never_index`.
- **L4**: User-initiated plain HTML/Markdown exports explicitly disclose that they are independent plaintext copies.

## ADR-04 · Three-Layer Identity Isolation
- `source_instance_id = sha256(bundle_id + "\0" + realpath(account_dir))[:16]` strictly gates key lookup (never wildcard fallback).
- `archive_id = UUIDv7` provides stable cross-machine archive identity.
- `account_fingerprint` is a read-only display hint and never authorizes shared keys.

## ADR-05 · Single-Source XML Parser + Golden Corpus
Replace dual hand-written regex parsers with a streaming, fault-tolerant `XMLParser` (`Sources/Core/Parser/WeChatXMLParser.swift`) producing strongly typed `CanonicalMessage` records. Verified against 50+ pure synthetic cases in `Tests/GoldenCorpus/` covering nested `<refermsg><content>`, links, files, merged forwards, payments, system hints, and malformed/truncated XML.

## ADR-06 · Zero-Dictionary CJK FTS5 Indexing
Avoid brittle custom SQLCipher C FTS5 tokenizer ABI coupling. Instead, segment Chinese text in Swift using Apple's built-in `CFStringTokenizer` (`kCFStringTokenizerUnitWord`) plus bigram fallback into a whitespace-delimited `tokenized_text` column indexed by standard `unicode61 remove_diacritics 2`.

## ADR-07 · Persistent Local Code-Signing Certificate for Clones
Replace `codesign --sign -` (whose `cdhash` Designated Requirement resets TCC permissions on every renew) with a per-machine 10-year self-signed code-signing certificate in the user's login keychain and an explicit DR pinned to `identifier` + certificate leaf SHA-1 hash. Never modifies `/Applications/WeChat.app` and never uses a Developer ID certificate for WeChat clones.

## ADR-08 · Deterministic PII Pseudonymizer + MacGate-Style AI Approval Gate
Outbound copy (`⌘⇧C`) and MCP 2.0 tools (`search_memory`, `extract_commitments_and_artifacts`, `build_context`) pass through checksum-validated regexes (CN ID Mod 11-2, Luhn bank card, phone, email, token URLs, order IDs) + `NaturalLanguage.NLTagger` NER + session-consistent pseudonymization + mandatory second-pass rescan. Requests outside allowlisted scopes trigger an approval gate; a menu-bar kill-switch immediately halts MCP access and logs every decision.

## ADR-09 · Zero-Privacy `--demo` Mode & Automated Privacy Gate
Repository commits are guarded by `scripts/pre-commit-privacy-guard.sh`. Root-level legacy `0.1.0` zip binaries are removed from git tracking. A built-in synthetic `--demo` generator enables zero-friction evaluation and clean screenshots without real user data.
