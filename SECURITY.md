# Security Policy

## Privacy & Data Handling
WeChat Desk is **100% local-first and offline**. It has no cloud backend, no telemetry, and no analytics.

### Four-Tier Security Model
1. **L1 (Secrets)**: Vault master keys live in macOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
2. **L2 (Archive & Search Index)**: Unified `archive.db` and `search_index.db` are encrypted via SQLCipher with a random 256-bit raw key (`PRAGMA key = "x'<64hex>'"`). Data directories are excluded from Time Machine and Spotlight (`.metadata_never_index`).
3. **L3 (Ephemeral Capture Copies)**: Temporary clone bundles and WAL snapshots use APFS `clonefile(2)` Copy-on-Write, are removed in `defer`/`finally`, and are swept on cold launch.
4. **L4 (Explicit Exports)**: HTML/Markdown exports requested by the user are clearly marked as independent plaintext copies.

### Honest Limitations
- WeChat Desk never bypasses macOS TCC or modifies `/Applications/WeChat.app`.
- We cannot guarantee permanent immunity to future WeChat schema changes or macOS security policy changes.
- Please report vulnerabilities without attaching real chat histories, nicknames, `wxid`s, or decryption keys.
