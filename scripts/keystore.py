"""Per-source isolated SQLCipher keystore (strict salt lookup, no wildcard fallback).

Every account source gets its own JSON file `<root>/<source_id>.json` with mode 0600.
No basename fallback and no `"*"` master-key fallback are ever permitted, preventing
cross-container or cross-account key confusion.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
from typing import Any, Dict, List, Optional

from source_registry import AccountSource, DeskError, DbFileInfo, validate_source_id

KEYSTORE_SCHEMA = "wechat-desk-keystore/v1"
SALT_HEX_RE = re.compile(r"^[0-9a-f]{32}$")
RAW_KEY_RE = re.compile(r"^[0-9a-f]{64}$")
KEY_AND_SALT_RE = re.compile(r"^[0-9a-f]{96}$")


def default_keystore_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "WeChat Desk" / "keys"


def default_cache_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "WeChat Desk" / "cache"


def keystore_path(root: Path | str, source_id: str) -> Path:
    sid = validate_source_id(source_id)
    return Path(root) / f"{sid}.json"


def cache_dir_for_source(cache_root: Path | str, source_id: str) -> Path:
    sid = validate_source_id(source_id)
    return Path(cache_root) / sid


def normalize_key_hex(value: str) -> str:
    """Validate and normalize a 32-byte raw SQLCipher key to 64 lowercase hex chars."""
    raw = (value or "").strip().lower()
    if RAW_KEY_RE.fullmatch(raw):
        return raw
    if KEY_AND_SALT_RE.fullmatch(raw):
        return raw[:64]
    raise DeskError(
        "KEY_INVALID_FORMAT",
        f"密钥格式无效：期望 64 或 96 位十六进制字符，实际长度 {len(raw)}。",
        {"length": len(raw)},
    )


def derive_raw_key(passphrase: bytes, salt: bytes, kdf_iter: int = 256000) -> str:
    """Derive a per-database 32-byte raw key from a 32-byte passphrase and 16-byte salt."""
    if len(passphrase) != 32:
        raise DeskError(
            "KEY_INVALID_FORMAT",
            f"口令长度无效：期望 32 字节，实际 {len(passphrase)} 字节。",
            {"passphrase_length": len(passphrase)},
        )
    if len(salt) != 16:
        raise DeskError(
            "SALT_UNREADABLE",
            f"盐值长度无效：期望 16 字节，实际 {len(salt)} 字节。",
            {"salt_length": len(salt)},
        )
    return hashlib.pbkdf2_hmac("sha512", passphrase, salt, kdf_iter, dklen=32).hex()


def save_source_keys(
    root: Path | str,
    source: AccountSource,
    salt_to_key: Dict[str, str],
    *,
    verified_salts: Optional[List[str]] = None,
    captured_from_pid: Optional[int] = None,
) -> Path:
    """Atomically write an isolated per-source keystore file with mode 0600."""
    base = Path(root)
    base.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass

    normalized: Dict[str, str] = {}
    for salt, key in salt_to_key.items():
        s = (salt or "").strip().lower()
        if not SALT_HEX_RE.fullmatch(s):
            raise DeskError(
                "KEY_INVALID_FORMAT",
                f"键名必须是 32 位小写十六进制盐值，拒绝 basename 或 '*' 通配键。",
                {"invalid_key_entry": salt},
            )
        normalized[s] = normalize_key_hex(key)

    payload: Dict[str, Any] = {
        "schema": KEYSTORE_SCHEMA,
        "source_id": source.source_id,
        "bundle_id": source.bundle_id,
        "account_dir": source.account_dir,
        "account_id": source.account_id,
        "version": source.version,
        "updated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "verified_salts": sorted(set(s.lower() for s in (verified_salts or []))),
        "captured_from_pid": captured_from_pid,
        "keys": dict(sorted(normalized.items())),
    }

    dest = keystore_path(base, source.source_id)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{source.source_id}-", suffix=".tmp", dir=str(base))
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, ensure_ascii=False, indent=2, sort_keys=True)
            fh.write("\n")
        os.replace(tmp_name, dest)
        os.chmod(dest, 0o600)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return dest


def load_source_keys(root: Path | str, source_id: str) -> Dict[str, Any]:
    """Load and validate the keystore bound to `source_id`."""
    sid = validate_source_id(source_id)
    path = keystore_path(root, sid)
    if not path.is_file():
        raise DeskError(
            "KEY_MISSING",
            f"该来源 ({sid}) 尚未建立独立密钥库。",
            {"source_id": sid, "keystore_path": str(path)},
        )
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise DeskError(
            "KEYSTORE_CORRUPT",
            f"无法读取密钥库文件 ({sid}): {exc}",
            {"source_id": sid, "keystore_path": str(path)},
        ) from exc

    if not isinstance(data, dict) or data.get("schema") != KEYSTORE_SCHEMA:
        raise DeskError(
            "KEYSTORE_CORRUPT",
            f"密钥库格式不正确 ({sid})。",
            {"source_id": sid, "schema": data.get("schema") if isinstance(data, dict) else None},
        )
    if data.get("source_id") != sid:
        raise DeskError(
            "KEY_SCOPE_MISMATCH",
            f"密钥库归属不匹配：期望 {sid}，实际 {data.get('source_id')!r}。",
            {"expected_source_id": sid, "actual_source_id": data.get("source_id")},
        )
    keys = data.get("keys")
    if not isinstance(keys, dict):
        raise DeskError(
            "KEYSTORE_CORRUPT",
            f"密钥库缺少 keys 映射 ({sid})。",
            {"source_id": sid},
        )
    return data


def lookup_key(store: Dict[str, Any], source_id: str, salt_hex: str, db_name: str = "") -> str:
    """Strict lookup by (source_id, salt_hex). Zero basename or wildcard fallback."""
    sid = validate_source_id(source_id)
    if store.get("source_id") != sid:
        raise DeskError(
            "KEY_SCOPE_MISMATCH",
            f"拒绝使用来源 {store.get('source_id')!r} 的密钥解密来源 {sid}。",
            {"expected_source_id": sid, "actual_source_id": store.get("source_id"), "db_name": db_name},
        )
    normalized_salt = (salt_hex or "").strip().lower()
    if not SALT_HEX_RE.fullmatch(normalized_salt):
        raise DeskError(
            "SALT_UNREADABLE",
            f"数据库盐值无效，无法匹配密钥: {db_name or '<unknown>'}",
            {"source_id": sid, "db_name": db_name},
        )
    keys = store.get("keys") or {}
    # Reject any non-salt wildcard entries defensively even if edited manually.
    raw = keys.get(normalized_salt)
    if not raw or not isinstance(raw, str):
        raise DeskError(
            "KEY_MISSING",
            f"来源 {sid} 的密钥库中缺少 {db_name or '该数据库'} (salt={normalized_salt}) 的密钥。",
            {"source_id": sid, "db_name": db_name, "salt_hex": normalized_salt},
        )
    return normalize_key_hex(raw)


def _audit_one_db(db: DbFileInfo, store: Optional[Dict[str, Any]], source_id: str, store_err: Optional[DeskError]) -> Dict[str, Any]:
    base = {
        "name": db.name,
        "role": db.role,
        "size_bytes": db.size_bytes,
        "has_wal": db.has_wal,
        "salt_hex": db.salt_hex,
    }
    if db.error_code:
        return {**base, "status": "error", "error_code": db.error_code, "message": db.error_message}
    if db.is_plaintext_sqlite:
        return {**base, "status": "plaintext", "error_code": None, "message": "明文 SQLite（无需密钥）"}
    if store_err is not None:
        return {**base, "status": "missing", "error_code": store_err.code, "message": store_err.message}
    assert store is not None
    try:
        lookup_key(store, source_id, db.salt_hex or "", db.name)
    except DeskError as exc:
        return {**base, "status": "missing", "error_code": exc.code, "message": exc.message}
    verified = db.salt_hex in set(store.get("verified_salts") or [])
    return {
        **base,
        "status": "verified" if verified else "key_present_unverified",
        "error_code": None,
        "message": "密钥已验证" if verified else "已有 salt 匹配密钥（待实际解密验证）",
    }


def audit_source_keys(source: AccountSource, store_root: Path | str) -> Dict[str, Any]:
    """Audit key readiness strictly per-account and per-database (never a global ready flag)."""
    store: Optional[Dict[str, Any]] = None
    store_err: Optional[DeskError] = None
    try:
        store = load_source_keys(store_root, source.source_id)
    except DeskError as exc:
        store_err = exc

    target_dbs: List[DbFileInfo] = list(source.message_shards)
    if source.contact_db is not None:
        target_dbs.append(source.contact_db)
    if source.session_db is not None:
        target_dbs.append(source.session_db)

    entries = [_audit_one_db(db, store, source.source_id, store_err) for db in target_dbs]
    shard_entries = [e for e in entries if e["role"] == "message_shard"]
    if not shard_entries:
        overall = "no_message_shards"
    elif all(e["status"] in ("plaintext", "verified") for e in shard_entries):
        overall = "ready"
    elif all(e["status"] in ("plaintext", "verified", "key_present_unverified") for e in shard_entries):
        overall = "keys_present_unverified"
    elif any(e["status"] in ("plaintext", "verified", "key_present_unverified") for e in shard_entries):
        overall = "partial"
    else:
        overall = "missing_keys"

    return {
        "source_id": source.source_id,
        "bundle_id": source.bundle_id,
        "account_id": source.account_id,
        "account_dir": source.account_dir,
        "overall_status": overall,
        "message_shard_count": len(source.message_shards),
        "aux_db_count": len(source.aux_dbs),
        "store_error": store_err.to_dict() if store_err else None,
        "databases": entries,
    }
