# Architecture Guide

WeChat Desk is intentionally small, readable, and dependency-free. Every layer has one clear responsibility so future edits stay surgical and safe.

## Directory Map

```text
WeChat-Desk/
├── Sources/
│   ├── Core/                  # Pure logic & data access (zero SwiftUI imports)
│   │   ├── Client.swift       # WeChat .app discovery, signature checks, launch plan
│   │   ├── Backup.swift       # Static snapshot / archive file descriptor
│   │   ├── MessageParser.swift# Pure-Swift WeChat XML / system / rich-card parser
│   │   ├── InsightsEngine.swift# Archetype, heatmap grid, word analogy, date pills
│   │   ├── LocalStore.swift   # Read-only in-process SQLite3 + libzstd reader
│   │   ├── SourceAudit.swift  # Typed bridge to bundled Python CLI & MCP config
│   │   └── Desk.swift         # App-level @MainActor state & launch scheduler
│   ├── Theme/
│   │   └── GlassTheme.swift   # macOS 26 Liquid Glass primitives (+ macOS 13–15 fallback)
│   └── Views/
│       ├── App.swift          # Hidden titlebar window, floating 5-tab sidebar, clones
│       ├── ChatPane.swift     # Conversation list, rich cards, date dividers, AI copy
│       ├── InsightsPane.swift # Archetype card, heatmap, Swift Charts, report export
│       ├── MergePane.swift    # Cross-PC / cross-version backup merger UI
│       ├── ArchivePane.swift  # Legacy offline CSV/JSON/JSONL reader sheet
│       └── HelpPane.swift     # Automation, MCP config copy, health dots, diagnostics
├── scripts/                   # Zero-dependency Python 3 backend (bundled in Resources/)
│   ├── source_registry.py     # Canonical source_id discovery & multi-PID mapping
│   ├── keystore.py            # Strictly isolated (source_id, salt_hex) keystore
│   ├── sqlcipher_bridge.py    # Read-only WAL temp snapshot + incremental decryption
│   ├── key_setup.py           # Safe per-bundle ad-hoc copy & targeted key capture
│   ├── lldb_capture_pid.py    # PID-scoped LLDB helper (never kills unrelated WeChat)
│   ├── msg_parser.py          # Shared XML / system / message-type text cleaner
│   ├── chat_reader.py         # Cache reader & JSONL/CSV/TXT/HTML + manifest exporter
│   ├── report_engine.py       # Offline HTML reports (SVG word cloud + heatmap + dark mode)
│   ├── backup_merger.py       # 3.x / 4.x / archive detector, dedup & conflict keeper
│   ├── client_tools.py        # WeChat clone creator & safe renewal (protects official app)
│   ├── mcp_server.py          # Read-only stdio JSON-RPC 2.0 MCP server
│   ├── snapshot.py            # Strict static-backup exporter & provenance manifest
│   └── desk_cli.py            # Unified JSON CLI entry point (incl. `doctor`)
├── Tests/
│   ├── ClientTests.swift      # Launch planning & scheduling
│   ├── BackupTests.swift      # Backup source validation & mismatch guards
│   ├── CoreTests.swift        # MessageParser & InsightsEngine
│   ├── test_dual_account.py   # Cross-container same-name isolation + SQLCipher + WAL
│   ├── test_snapshot.py       # Static snapshot regression suite
│   ├── test_archive_import.py # Offline archive import guards
│   ├── test_v06_features.py   # Clone/resign, reports, merger, MCP, incremental skip
│   ├── test_v10_features.py   # msg_parser, report 1.0 edition, doctor CLI, MCP 1.0
│   └── view.cjs               # Browser archive viewer tests (Node.js)
├── Resources/                 # Info.plist & ArchiveView.html
├── ARCHITECTURE.md            # This file
├── CHANGELOG.md               # Release history
├── EXPORT-WORKFLOW.md         # Original source-chain audit
└── README.md                  # User-facing product guide
```

## Core Design Principles

1. **Strict identity isolation**: every account is keyed by `source_id = sha256(bundle_id + "\0" + realpath(account_dir))[:16]`. Key lookup requires exact `(source_id, salt_hex)` — never `basename` or wildcard fallback.
2. **Never mutate upstream data**: WeChat containers are opened read-only; live decryption copies `.db` + `-wal` + `-shm` to a private `0600` temp directory. Clone renewal strictly refuses `/Applications/WeChat.app`.
3. **Pure core, thin views**: `Sources/Core/` compiles without SwiftUI, enabling fast standalone tests (`Tests/CoreTests.swift`, `ClientTests.swift`, `BackupTests.swift`).
4. **Shared parsing**: both Swift (`MessageParser.swift`) and Python (`msg_parser.py`) normalize WeChat type `49` / `10000` XML in one place so UI cards, exports, word clouds, and MCP stay clean and consistent.
5. **Fast by default**: `LocalStore` batches queries per shard (opening each `.db` once instead of once per table), caches `QuickStats` in memory, and uses `libzstd` directly without spawning Python. `chat_reader.read_messages()` skips full-shard SHA-256 hashing when `include_hash=False`.
6. **Zero external runtime dependencies**: Swift uses only Apple system frameworks + dynamic `libzstd`. Python uses only the standard library + Homebrew/system `libsqlcipher` when decrypting.

## Adding a Feature Safely

- **New message card style**: add the XML case in `Sources/Core/MessageParser.swift` and `scripts/msg_parser.py`, add one rendering branch in `Sources/Views/ChatPane.swift`, and cover it in `Tests/CoreTests.swift` + `Tests/test_v10_features.py`.
- **New report widget**: compute the metric in `report_engine.compute_report_stats()` and render inline SVG in `render_report_html()`. Keep zero external URLs.
- **New CLI / MCP read tool**: expose it cleanly in `desk_cli.py` and `mcp_server.py` over already-decrypted caches only.
- **Always verify**: run `./scripts/test.sh` and `./scripts/build.sh` before tagging.
