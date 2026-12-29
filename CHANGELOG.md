# Changelog

All notable changes to WeChat Desk are documented here.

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
