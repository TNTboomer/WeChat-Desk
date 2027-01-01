# Changelog

All notable changes to WeChat Desk are documented here.

## 2.0.0 - 2027-01-01

### Architecture & Security
- **Four-tier data security & zero orphan bloat** (`Sources/Core/Security/APFSStorage.swift`, `KeychainManager.swift`, `SQLCipherEngine.swift`, `scripts/key_setup.py`):
  - Temporary capture copies now use APFS Copy-on-Write (`clonefile(2)` / `cp -cR`) and are removed automatically in `defer`/`finally`, plus cold-start orphan sweep (eliminating the legacy 2.8 GB `readable-clients/` leftover).
  - Hardens the data directory with Time Machine exclusion (`isExcludedFromBackup = true`) and `.metadata_never_index`.
  - Adds Keychain-backed secret storage (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and in-process SQLCipher raw-key (`x'<64hex>'`) runtime for encrypted `search_index.db` / vaults.
- **Zero-external-dependency packaging** (`Packaging/bundle_frameworks.sh`, `scripts/build.sh`):
  - Embeds `libsqlcipher.dylib`, `libcrypto.4.dylib`, and `libzstd.dylib` into `Contents/Frameworks/` with `@rpath` rewriting so packaged apps run cleanly without Homebrew library paths.
- **Privacy pre-commit guard & CI** (`scripts/pre-commit-privacy-guard.sh`, `.github/workflows/ci.yml`, `.github/ISSUE_TEMPLATE/wechat_version_report.yml`, `SECURITY.md`, `CONTRIBUTING.md`, `docs/ADR-v2.0.md`).
- Removed legacy `0.1.0` zip binaries from the repository root.

### Added
- **Single-source streaming XML parser + 52-case Golden Corpus** (`Sources/Core/Parser/WeChatXMLParser.swift`, `Tests/GoldenCorpus/cases.json`).
- **Zero-dictionary CJK FTS5 search engine** (`Sources/Core/Archive/CJKFTS5Indexer.swift`):
  - Powered by Apple's `CFStringTokenizer` + bigram fallback over SQLCipher-encrypted `search_index.db`, with `from:` / `in:` / `type:` / `since:` / `YYYY..YYYY` query syntax.
- **Offline `head_image.db` avatar decoder & debounced WAL watcher** (`Sources/Core/Media/HeadImageDecoder.swift`, `Sources/Core/Sync/DebouncedWALWatcher.swift`).
- **Deterministic PII pseudonymizer** (`Sources/Core/Privacy/PIIPseudonymizer.swift`):
  - Checksum-verified CN 18-digit ID (Mod 11-2) and bank card (Luhn), CN phones, emails, token URLs, order IDs, local `NLTagger` NER, session-consistent placeholders, and mandatory second-pass rescan.
- **MacGate-style AI Privacy Firewall & MCP 2.0 Socket** (`Sources/Core/Gate/MCPApprovalGate.swift`, `Sockets/PIIMCP/mcp2_server.py`, `Sources/Views/AIGatewayPane.swift`):
  - Scope policy allowlist, approval dialog, menu-bar kill-switch, audit log, and `ExternalApprovalDelegate` hook.
  - Exposes `search_memory`, `extract_commitments_and_artifacts`, and `build_context` (default PII-redacted + `evidence_ref`).
- **Persistent local code-signing cert socket** (`Sockets/CloneKit/persistent_signer.py`):
  - 10-year self-signed Code Signing cert + explicit `cdhash`-free Designated Requirement pinned to `identifier` + leaf SHA-1 fingerprint (refuses official `/Applications/WeChat.app`).
- **Four-tab Liquid Glass UI + `--demo` synthetic mode** (`Sources/Views/App.swift`, `Sources/Core/Demo/SyntheticArchiveGenerator.swift`):
  - Streamlined `对话 / 记忆 / 分身 / AI 闸门` sidebar, `⌘K` global search sheet, bottom-left unified data-source capsule, standard `⌘,` Settings window, and 5,000-message zero-privacy `--demo` archive.
- **Anonymous diagnostics & cleanup CLI**: `desk_cli.py doctor --anon` and `desk_cli.py cleanup-temp`.
- **Verification suites**: `Tests/V2CoreTests.swift` and `Tests/test_v20_sockets.py`.

## 1.0.0 - 2026-12-30

### Architecture
- **Textbook modular structure** (`ARCHITECTURE.md`):
  - Reorganized Swift sources into `Sources/Core/` (pure logic, zero SwiftUI imports), `Sources/Theme/` (Liquid Glass primitives), and `Sources/Views/` (thin UI panes).
  - Updated `scripts/build.sh` and `scripts/test.sh` to auto-discover sources and run standalone `Tests/CoreTests.swift`.
  - Added shared `scripts/msg_parser.py` and `Sources/Core/MessageParser.swift` so WeChat XML normalization lives in one place across UI cards, exports, word clouds, and MCP search.

### Added
- **Rich native message cards & date dividers** (`Sources/Core/MessageParser.swift`, `Sources/Views/ChatPane.swift`):
  - Renders quote/reply bars, files, links, merged forwards, mini-programs, transfers, red packets, locations, contact cards, and clean system pills instead of raw XML.
  - Added `session.db` cleaned last-message previews, relative date pills (`今天` / `昨天` / `M 月 D 日`), auto scroll-to-bottom, `⌘F` search focus, and bubble context menus (`复制正文` / `脱敏复制整段给 AI`).
- **Playful, geek-friendly Insights & 1.0 HTML reports** (`Sources/Core/InsightsEngine.swift`, `scripts/report_engine.py`, `Sources/Views/InsightsPane.swift`):
  - GitHub-style contribution heatmap (SwiftUI interactive grid + offline SVG in HTML report).
  - Chat personality archetype badge (e.g. `🌙 深夜思想家`, `🔥 连续签到传奇`, `⚖️ 双向奔赴派`) and witty word-count analogy (`约 X 本《小王子》`).
  - Message composition bar, automatic `prefers-color-scheme: dark` report styling, and a tiny `console.log` Easter egg.
- **`doctor` health check & Settings polish** (`scripts/desk_cli.py`, `Sources/Views/HelpPane.swift`):
  - Added `desk_cli.py doctor` returning version, dependency status, and installed WeChat bundle signature health.
  - Added subtle status dots and About 1.0 card in Settings.
- **Test suites** (`Tests/CoreTests.swift`, `Tests/test_v10_features.py`).

### Performance
- `LocalStore.conversations()` and `LocalStore.quickStats()` now batch queries **per shard** (opening each `.db` once instead of once per conversation) and cache `QuickStats` in memory.
- `chat_reader.read_messages()` gained `include_hash=False` so `report_engine`, `backup_merger`, and `mcp_server` skip redundant multi-MB SHA-256 hashing.

### Changed
- Bumped app, CLI, and MCP server version to `1.0.0` (`CFBundleVersion` `10`).

## 0.6.0 - 2026-12-30

### Added
- **Native macOS 26 Liquid Glass UI** (`Sources/GlassTheme.swift`, `Sources/App.swift`, `Sources/ChatPane.swift`):
  - Floating glass sidebar (`聊天 / 回顾 / 多开 / 合并 / 设置`), ambient backdrop, hidden title bar with clean traffic-light spacing, monogram avatars, translucent message bubbles, and graceful `.ultraThinMaterial` fallback on macOS 13–15.
  - One-tap privacy blur (`⌘⇧P`) and one-click Markdown copy for AI (`⌘⇧C`, with optional anonymization).
- **In-process native SQLite3 + `libzstd` reader** (`Sources/LocalStore.swift`):
  - Zero Python subprocess spawn during browsing/search, debounced search, real SQL pagination (`加载更早`), and instant `quickStats()` / 「那年今日」 memories.
- **Real owner nickname & custom account labels**:
  - Resolves `owner_wxid`, `owner_nickname`, and `owner_alias` from `contact.db` + `Name2Id`, plus per-`source_id` custom renaming in the UI.
- **Year / Quarter / Multi-Year / All-Time reports with SVG word cloud** (`scripts/report_engine.py`, `Sources/InsightsPane.swift`):
  - Native Swift Charts 24h rhythm and 90-day trend charts, plus self-contained offline HTML reports with pure-SVG word cloud (zero external CDN requests) and improved Chinese phrase deduplication.
- **Cross-version / cross-PC smart backup merger** (`scripts/backup_merger.py`, `Sources/MergePane.swift`):
  - Detects WeChat 4.x (`flat`, `nested`, `db_storage`), WeChat 3.x plaintext (`msg_*.db` + `wccontact_new2.db`), and JSONL / CSV / JSON archives.
  - Deduplicates cleanly across sources, preserves content conflicts with explicit flags instead of dropping data, writes `.merge_manifest.json`, and keeps the legacy `ArchivePane` accessible via 「离线阅档」.
- **Safe WeChat clone creator & signature renewal** (`scripts/client_tools.py`, `Sources/App.swift`, `Sources/Desk.swift`):
  - Allocates unused `WeChatN.app` / `com.tencent.xinWeChatN` slots, clones with ad-hoc signing & verification, and provides one-click renewal while strictly refusing to re-sign `/Applications/WeChat.app`.
  - Wires `autoResignCheck` to surface friendly renewal prompts during background signature checks.
- **Zero-dependency read-only MCP server** (`scripts/mcp_server.py`, `Sources/HelpPane.swift`):
  - Stdio JSON-RPC 2.0 server exposing `list_accounts`, `list_conversations`, `search_messages`, and `get_stats` strictly over already-decrypted caches, with one-click config copy in Settings.
- **Synthetic regression suite** (`Tests/test_v06_features.py`) covering clone/resign, reports/word cloud, backup detection/merge/conflicts, MCP JSON-RPC, and real SQLCipher incremental skip + WAL invalidation.

### Changed
- `scripts/sqlcipher_bridge.py`: added file+WAL signature incremental skip (`cached_unchanged`), owner profile extraction, and switched default `include_hash=False` on live unlock for speed.
- Bumped app version to `0.6.0` (`CFBundleVersion` `7`).
- Rewrote `README.md` to delivery-grade narrative with architecture diagram, privacy commitments, MCP setup, and feature walkthrough.

## 0.5.0 - 2026-12-29

### Fixed
- **Live WeChat WAL decryption**: previously, decrypting a running WeChat account failed with `WAL_PRESENT` because WeChat keeps active `-wal` / `-shm` sidecar files while logged in. `sqlcipher_bridge.py` now copies `.db`, `.db-wal`, and `.db-shm` into a private `0600` temp directory before exporting plaintext SQLite, keeping WeChat's original folder untouched while capturing the latest committed WAL messages (`allow_wal_snapshot=True` by default; `snapshot.py` static backup checks remain strictly WAL-free).
- **Honest batch decrypt reporting**: `desk_cli.py decrypt-all` now returns `total` and `succeeded` counts.

### Changed
- **True one-click unlock flow** (`desk_cli.py unlock`, `Sources/ChatPane.swift`):
  - Single **「一键解密」** button reuses valid keys directly, or prompts once and runs targeted single-client authorization + immediate decryption when keys are missing/expired.
- **Redesigned clean consumer UI & built-in help** (`Sources/App.swift`, `Sources/ChatPane.swift`, `Sources/HelpPane.swift`, `Sources/ArchivePane.swift`):
  - Removed engineering jargon and internal implementation notes from the main interface.
  - Streamlined sidebar to **聊天记录 / 客户端 / 离线文件 / 定时启动 / 使用说明**.
  - Added plain-Chinese 3-step guide, FAQ, and collapsed **诊断与高级选项** (component checks, manual key import, log reveal).
  - Removed redundant `Sources/DecryptPane.swift`.

### Added
- `Tests/test_dual_account.py::test_09_real_sqlcipher_wal_snapshot_reads_uncheckpointed_rows` verifying uncheckpointed WAL rows are decrypted and counted accurately against real SQLCipher 4.19.

## 0.4.0 - 2026-12-29

### Added
- **Unified macOS toolbox UI** (`Sources/DecryptPane.swift`, `Sources/ChatPane.swift`, `Sources/App.swift`):
  - **解密中心**: live `SQLCipher` / `LLDB` / `zstd` dependency badges, per-container/per-account source cards (`source_id`, `bundle_id`, shard vs aux DB count, key status, isolated cache status), one-click **抓取密钥** (targeted single-client PID capture), **导入密钥** (`keys.json` or 64-hex passphrase), **一键解密**, and **一键解密全部**.
  - **聊天阅读**: in-app dual-column reader bound strictly by `source_id`, searchable conversation list (All / Friends / Groups / Official), chat-bubble preview, keyword filter, and one-click **JSONL / CSV / TXT / HTML + `.manifest.json`** export.
  - Preserves **客户端** (multi-launch), **离线备份** (static snapshot / archive reader), **自动运行** (login item & daily schedule), and **活动记录** (in-memory + Finder reveal for `app.jsonl`).
- **Safe per-bundle key capture & import engine** (`scripts/key_setup.py`):
  - Ad-hoc-signed user-directory readable copy per `bundle_id` (original `/Applications/WeChat*.app` untouched).
  - Terminates only PIDs matching the target `bundle_id`; attaches LLDB strictly by PID.
  - Derives and verifies keys independently for every account in that container (supports both multi-signature multi-WeChat and same-signature multi-account).
- **Full conversation reader & multi-format exporter** (`scripts/chat_reader.py`) with Homebrew/system `libzstd` decompression and `Name2Id` sender resolution.
- **Real SQLCipher 4.19 end-to-end dual-same-name regression test** (`Tests/test_dual_account.py::test_08_real_sqlcipher_dual_same_name_and_multiformat_export`).

### Fixed
- `scripts/sqlcipher_bridge.py`: decrypts from a private `0600` temporary copy opened with `SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE` so the original WeChat database is never modified or given `-wal`/`-shm` sidecars while SQLCipher 4.19 permits `ATTACH ... KEY ''`.
- `scripts/test.sh`: prepends `/opt/homebrew/bin:/usr/local/bin` to `PATH` so `Tests/view.cjs` executes automatically under Node.

## 0.3.0 - 2026-12-29

### Added
- **Multi-container account registry** (`scripts/source_registry.py`):
  - Introduces canonical `source_id = sha256(bundle_id + "\\0" + realpath(account_dir))[:16]`.
  - Discovers accounts across all `com.tencent.xinWeChat*` containers instead of hardcoding a single default container.
  - Separates numeric message shards (`^message_\d+\.db$`) from auxiliary `message_*.db` files (`message_fts.db`, `message_resource.db`).
  - Refuses silent fallback on ambiguous `account_id` (`SOURCE_AMBIGUOUS`) or missing container (`SOURCE_NOT_FOUND`).
  - Enumerates all running WeChat client PIDs mapped back to their `.app` bundle and `CFBundleIdentifier`.
- **Per-source isolated keystore** (`scripts/keystore.py`):
  - Stores keys separately in `<root>/<source_id>.json` (`0600`) with atomic writes.
  - Strict `(source_id, salt_hex)` lookup only — removes `basename` and `"*"` wildcard fallbacks that can cross-match keys.
  - Provides per-account, per-database key audit status instead of a misleading global "ready" flag.
- **Read-only SQLCipher bridge & isolated cache** (`scripts/sqlcipher_bridge.py`):
  - Uses `ctypes` against `libsqlcipher` with strict read-only open and versioned PRAGMAs.
  - Writes decrypted caches only to `<cache_root>/<source_id>/` with `cache_meta.json` provenance.
  - Classifies `KEY_MISSING`, `KEY_WRONG`, `KEY_SCOPE_MISMATCH`, `SALT_UNREADABLE`, `DB_EMPTY`, `DB_CORRUPT`, `WAL_PRESENT`, `PARTIAL_SHARD_FAILURE`, and `SQLCIPHER_UNAVAILABLE`.
- **Target-PID precise LLDB capture helper** (`scripts/lldb_capture_pid.py`):
  - Attaches via `AttachToProcessWithID(pid)` after verifying the PID executable matches the target app path.
  - Never uses global `pkill -TERM -x WeChat` or `AttachToProcessWithName("WeChat")`.
- **Provenance & coverage manifest + metadata-only JSONL logs** (`scripts/snapshot.py`, `scripts/desk_cli.py`, `Sources/SourceAudit.swift`, `Sources/Desk.swift`, `Sources/ArchivePane.swift`):
  - Generates companion `.manifest.json` (`wechat-desk-manifest/v1`) containing source identity, per-shard SHA-256 and time bounds, coverage filters, uncovered reasons, latest timestamp, and ordered SHA-256 record chain.
  - Persists metadata-only diagnostic logs to `~/Library/Application Support/WeChat Desk/logs/app.jsonl` (never writes message bodies or keys).
- **Dual-same-name account regression suite** (`Tests/test_dual_account.py`).

### Changed
- Bumped app version to `0.3.0` (`CFBundleVersion` `4`).
- Updated `scripts/build.sh` to bundle the new Python helper scripts inside `Contents/Resources/`.
- Updated `scripts/test.sh` to print verbose unittest results and gracefully skip `Tests/view.cjs` when `node` is unavailable.

## 0.2.1 - 2026-12-27
- Snapshot local archive import (`csv` / `json` / `jsonl`), client-label mismatch checks, and per-client backup source binding.

## 0.2.0 - 2026-12-26
- List independent backup sources and preview recent 50 texts inside SwiftUI.

## 0.1.0 - 2026-12-25
- Initial SwiftUI multi-client launcher and static snapshot reader.
