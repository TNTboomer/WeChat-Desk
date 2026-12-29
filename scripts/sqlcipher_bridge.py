"""Read-only SQLCipher decryption bridge using ctypes (zero third-party Python deps).

Opens source databases strictly read-only, validates per-source/per-salt keys without
basename or wildcard fallback, classifies failures precisely, and writes plaintext
copies only into `<cache_root>/<source_id>/` with provenance metadata.
"""
from __future__ import annotations

import ctypes
import ctypes.util
import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import tempfile
from typing import Any, Callable, Dict, List, Optional

from keystore import cache_dir_for_source, load_source_keys, lookup_key
from source_registry import AccountSource, DeskError, DbFileInfo, inspect_db_file

SQLITE_OK = 0
SQLITE_ROW = 100
SQLITE_DONE = 101
SQLITE_CORRUPT = 11
SQLITE_NOTADB = 26
SQLITE_OPEN_READONLY = 0x00000001
SQLITE_OPEN_READWRITE = 0x00000002
SQLITE_OPEN_CREATE = 0x00000004
SQLITE_OPEN_URI = 0x00000040

SQLCIPHER_PRAGMAS: Dict[str, List[str]] = {
    "v3": [
        "PRAGMA cipher_compatibility = 3",
        "PRAGMA cipher_page_size = 1024",
        "PRAGMA kdf_iter = 64000",
        "PRAGMA cipher_hmac_algorithm = HMAC_SHA1",
        "PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA1",
    ],
    "v4": [
        "PRAGMA cipher_compatibility = 4",
        "PRAGMA cipher_page_size = 4096",
        "PRAGMA kdf_iter = 256000",
        "PRAGMA cipher_hmac_algorithm = HMAC_SHA512",
        "PRAGMA cipher_kdf_algorithm = PBKDF2_HMAC_SHA512",
    ],
}


def find_sqlcipher_library(explicit: Optional[str] = None) -> str:
    if explicit:
        p = Path(explicit)
        if p.is_file():
            return str(p)
        raise DeskError(
            "SQLCIPHER_UNAVAILABLE",
            f"指定的 SQLCipher 动态库不存在: {explicit}",
            {"library": explicit},
        )
    found = ctypes.util.find_library("sqlcipher")
    if found:
        return found
    for candidate in (
        "/opt/homebrew/lib/libsqlcipher.dylib",
        "/usr/local/lib/libsqlcipher.dylib",
        "/opt/homebrew/opt/sqlcipher/lib/libsqlcipher.dylib",
    ):
        if Path(candidate).is_file():
            return candidate
    raise DeskError(
        "SQLCIPHER_UNAVAILABLE",
        "未找到系统 SQLCipher 动态库（libsqlcipher）。请通过 --library 指定，或安装 sqlcipher 后重试。",
    )


class SqlCipherLib:
    """Thin ctypes binding over libsqlcipher's C API."""

    def __init__(self, library_path: str) -> None:
        self.library_path = library_path
        self.lib = ctypes.CDLL(library_path)
        ptr, num, cstr = ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p
        specs = {
            "open_v2": (num, [cstr, ctypes.POINTER(ptr), num, cstr]),
            "key": (num, [ptr, ptr, num]),
            "exec": (num, [ptr, cstr, ptr, ptr, ctypes.POINTER(cstr)]),
            "close": (num, [ptr]),
            "prepare_v2": (num, [ptr, cstr, num, ctypes.POINTER(ptr), ptr]),
            "step": (num, [ptr]),
            "finalize": (num, [ptr]),
            "column_int64": (ctypes.c_longlong, [ptr, num]),
            "errmsg": (cstr, [ptr]),
        }
        for name, (res, args) in specs.items():
            fn = getattr(self.lib, "sqlite3_" + name)
            fn.restype, fn.argtypes = res, args
            setattr(self, name, fn)

    def _exec(self, db: ctypes.c_void_p, sql: str) -> int:
        return self.exec(db, sql.encode("utf-8"), None, None, None)

    def _errmsg(self, db: ctypes.c_void_p) -> str:
        raw = self.errmsg(db)
        return raw.decode("utf-8", "replace") if raw else ""

    def decrypt_raw_key(self, src_path: Path, raw_key_hex: str, salt_hex: str, version: str, out_path: Path) -> None:
        """Decrypt an encrypted SQLCipher file using a 64-hex raw key + this file's 32-hex salt."""
        pragmas = SQLCIPHER_PRAGMAS.get(version)
        if pragmas is None:
            raise DeskError("PRAGMA_MISMATCH", f"不支持的数据库版本: {version!r}", {"version": version})
        self._decrypt(src_path, f"x'{raw_key_hex}{salt_hex}'", pragmas, out_path, is_raw=True)

    def decrypt_passphrase(self, src_path: Path, passphrase: bytes, out_path: Path, pragmas: Optional[List[str]] = None) -> None:
        """Decrypt a standard passphrase-protected SQLCipher database (e.g. test fixtures)."""
        self._decrypt(src_path, passphrase, pragmas or [], out_path, is_raw=False)

    def _decrypt(
        self,
        src_path: Path,
        key_material: Any,
        pragmas: List[str],
        out_path: Path,
        *,
        is_raw: bool,
    ) -> None:
        # Work on a private temp directory copying `.db` plus any `-wal`/`-shm` sidecars.
        # This guarantees WeChat's original folder is strictly untouched while SQLCipher
        # replays committed WAL frames and still permits `ATTACH ... KEY ''`.
        wal_src = Path(str(src_path) + "-wal")
        shm_src = Path(str(src_path) + "-shm")
        work_dir = Path(tempfile.mkdtemp(prefix=f"wdesk-src-"))
        os.chmod(work_dir, 0o700)
        work_copy = work_dir / src_path.name
        db = ctypes.c_void_p()
        try:
            def _copy_private(from_p: Path, to_p: Path) -> None:
                with from_p.open("rb") as inp, to_p.open("wb") as outp:
                    while True:
                        chunk = inp.read(1024 * 1024)
                        if not chunk:
                            break
                        outp.write(chunk)
                os.chmod(to_p, 0o600)

            _copy_private(src_path, work_copy)
            if wal_src.is_file() and wal_src.stat().st_size > 0:
                _copy_private(wal_src, work_dir / (src_path.name + "-wal"))
            if shm_src.is_file():
                _copy_private(shm_src, work_dir / (src_path.name + "-shm"))

            rc = self.open_v2(os.fsencode(str(work_copy)), ctypes.byref(db), SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, None)
            if rc != SQLITE_OK or not db:
                raise DeskError(
                    "DB_UNREADABLE",
                    f"无法打开数据库临时副本: {src_path.name} (code={rc})",
                    {"path": str(src_path), "sqlite_code": rc},
                )
            if is_raw:
                key_rc = self._exec(db, f'PRAGMA key = "{key_material}"')
            else:
                buf = ctypes.create_string_buffer(key_material, len(key_material))
                key_rc = self.key(db, buf, len(key_material))
            if key_rc != SQLITE_OK:
                raise DeskError(
                    "KEY_WRONG",
                    f"设置密钥失败: {src_path.name} (code={key_rc})",
                    {"path": str(src_path), "sqlite_code": key_rc},
                )
            for stmt in pragmas:
                p_rc = self._exec(db, stmt)
                if p_rc != SQLITE_OK:
                    raise DeskError(
                        "PRAGMA_MISMATCH",
                        f"应用解密参数失败: {stmt} ({self._errmsg(db)})",
                        {"path": str(src_path), "pragma": stmt, "sqlite_code": p_rc},
                    )
            probe_rc = self._exec(db, "SELECT count(*) FROM sqlite_master")
            if probe_rc == SQLITE_NOTADB:
                raise DeskError(
                    "KEY_WRONG",
                    f"密钥或加密参数无法打开数据库: {src_path.name}",
                    {"path": str(src_path), "sqlite_code": probe_rc},
                )
            if probe_rc == SQLITE_CORRUPT:
                raise DeskError(
                    "DB_CORRUPT",
                    f"数据库结构损坏: {src_path.name}",
                    {"path": str(src_path), "sqlite_code": probe_rc},
                )
            if probe_rc != SQLITE_OK:
                raise DeskError(
                    "DB_UNREADABLE",
                    f"校验数据库失败: {src_path.name} (code={probe_rc}, {self._errmsg(db)})",
                    {"path": str(src_path), "sqlite_code": probe_rc},
                )

            out_path.parent.mkdir(parents=True, exist_ok=True)
            fd, tmp_name = tempfile.mkstemp(prefix=f".{out_path.name}-", suffix=".tmp", dir=str(out_path.parent))
            os.close(fd)
            os.unlink(tmp_name)
            try:
                escaped = tmp_name.replace("'", "''")
                exp_rc = self._exec(db, f"ATTACH DATABASE '{escaped}' AS plaintext KEY ''")
                if exp_rc != SQLITE_OK:
                    raise DeskError("EXPORT_FAILED", f"创建明文目标库失败: {self._errmsg(db)}", {"sqlite_code": exp_rc})
                exp_rc = self._exec(db, "SELECT sqlcipher_export('plaintext')")
                if exp_rc != SQLITE_OK:
                    raise DeskError("EXPORT_FAILED", f"导出明文库失败: {self._errmsg(db)}", {"sqlite_code": exp_rc})
                self._exec(db, "DETACH DATABASE plaintext")
                os.chmod(tmp_name, 0o600)
                os.replace(tmp_name, out_path)
            except Exception:
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
                raise
        finally:
            if db:
                self.close(db)
            import shutil
            shutil.rmtree(work_dir, ignore_errors=True)


def _message_time_bounds(plain_db: Path) -> Dict[str, Optional[int]]:
    """Inspect min/max create_time across all Msg_* tables in a plaintext shard."""
    min_ts: Optional[int] = None
    max_ts: Optional[int] = None
    total = 0
    conn = sqlite3.connect(plain_db.as_uri() + "?mode=ro&immutable=1", uri=True)
    try:
        tables = [
            name for (name,) in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
            if name.startswith("Msg_")
        ]
        for table in tables:
            safe = table.replace('"', '""')
            try:
                lo, hi, cnt = conn.execute(
                    f'SELECT MIN(create_time), MAX(create_time), COUNT(*) FROM "{safe}"'
                ).fetchone()
            except sqlite3.Error:
                continue
            if cnt:
                total += int(cnt)
            if lo is not None:
                min_ts = int(lo) if min_ts is None else min(min_ts, int(lo))
            if hi is not None:
                max_ts = int(hi) if max_ts is None else max(max_ts, int(hi))
    finally:
        conn.close()
    return {"min_time_unix": min_ts, "max_time_unix": max_ts, "row_count": total}


DecryptFn = Callable[[Path, str, str, str, Path], None]


def decrypt_source_to_cache(
    source: AccountSource,
    store_root: Path | str,
    cache_root: Path | str,
    *,
    library: Optional[str] = None,
    decrypt_fn: Optional[DecryptFn] = None,
    include_hash: bool = True,
    allow_wal_snapshot: bool = True,
) -> Dict[str, Any]:
    """Decrypt a single AccountSource strictly into `<cache_root>/<source_id>/`.

    Never silently swallows partial shard failures; returns a structured per-file
    report and writes `cache_meta.json` proving provenance.
    """
    if not source.message_shards:
        raise DeskError(
            "DB_MISSING",
            f"来源 {source.source_id} ({source.bundle_id}/{source.account_id}) 没有数字消息分库。",
            {"source_id": source.source_id},
        )

    store: Optional[Dict[str, Any]] = None
    store_err: Optional[DeskError] = None
    try:
        store = load_source_keys(store_root, source.source_id)
    except DeskError as exc:
        store_err = exc

    target_dir = cache_dir_for_source(cache_root, source.source_id)
    target_dir.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(target_dir, 0o700)
    except OSError:
        pass

    runner = decrypt_fn
    file_reports: List[Dict[str, Any]] = []
    targets: List[DbFileInfo] = list(source.message_shards)
    if source.contact_db is not None:
        targets.append(source.contact_db)
    if source.session_db is not None:
        targets.append(source.session_db)

    shard_ok = 0
    shard_fail = 0
    first_error: Optional[DeskError] = None

    for info in targets:
        fresh = inspect_db_file(info.path, info.role, include_hash=include_hash)
        entry: Dict[str, Any] = {
            "name": fresh.name,
            "role": fresh.role,
            "src_path": fresh.path,
            "size_bytes": fresh.size_bytes,
            "salt_hex": fresh.salt_hex,
            "src_sha256": fresh.sha256,
            "has_wal": fresh.has_wal,
            "out_path": None,
            "status": "error",
            "error_code": None,
            "error_message": None,
        }
        try:
            if fresh.error_code:
                raise DeskError(fresh.error_code, fresh.error_message or fresh.error_code, {"db_name": fresh.name})
            if fresh.has_wal and not allow_wal_snapshot:
                raise DeskError("WAL_PRESENT", f"检测到活跃事务日志: {fresh.name}", {"db_name": fresh.name})
            wal_file = Path(fresh.path + "-wal")
            wal_bytes = wal_file.stat().st_size if (fresh.has_wal and wal_file.is_file()) else 0
            entry["wal_included"] = bool(fresh.has_wal and allow_wal_snapshot)
            entry["wal_bytes"] = wal_bytes

            out_path = target_dir / fresh.name
            if fresh.is_plaintext_sqlite:
                # Copy plaintext DB (+ WAL/SHM if present) into a private work dir and checkpoint
                # cleanly into the cache so WeChat's original files stay untouched.
                if fresh.has_wal and allow_wal_snapshot:
                    work_dir = Path(tempfile.mkdtemp(prefix="wdesk-plain-"))
                    try:
                        for suffix in ("", "-wal", "-shm"):
                            cand = Path(fresh.path + suffix)
                            if cand.is_file():
                                (work_dir / (fresh.name + suffix)).write_bytes(cand.read_bytes())
                        src_conn = sqlite3.connect(str(work_dir / fresh.name))
                        dst_conn = sqlite3.connect(str(out_path))
                        try:
                            src_conn.backup(dst_conn)
                        finally:
                            dst_conn.close()
                            src_conn.close()
                        os.chmod(out_path, 0o600)
                    finally:
                        import shutil
                        shutil.rmtree(work_dir, ignore_errors=True)
                else:
                    data = Path(fresh.path).read_bytes()
                    fd, tmp_name = tempfile.mkstemp(prefix=f".{fresh.name}-", dir=str(target_dir))
                    try:
                        os.chmod(tmp_name, 0o600)
                        with os.fdopen(fd, "wb") as fh:
                            fh.write(data)
                        os.replace(tmp_name, out_path)
                    except Exception:
                        try:
                            os.unlink(tmp_name)
                        except OSError:
                            pass
                        raise
                entry["status"] = "plaintext_copied"
            else:
                if store_err is not None:
                    raise store_err
                assert store is not None
                key_hex = lookup_key(store, source.source_id, fresh.salt_hex or "", fresh.name)
                if runner is None:
                    lib_path = find_sqlcipher_library(library)
                    cipher = SqlCipherLib(lib_path)
                    runner = cipher.decrypt_raw_key
                runner(Path(fresh.path), key_hex, fresh.salt_hex or "", source.version, out_path)
                entry["status"] = "decrypted"

            entry["out_path"] = str(out_path)
            if fresh.role == "message_shard":
                bounds = _message_time_bounds(out_path)
                entry.update(bounds)
                shard_ok += 1
        except DeskError as exc:
            entry["status"] = "failed"
            entry["error_code"] = exc.code
            entry["error_message"] = exc.message
            if fresh.role == "message_shard":
                shard_fail += 1
            if first_error is None:
                first_error = exc
        file_reports.append(entry)

    meta = {
        "schema": "wechat-desk-cache/v1",
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "source_id": source.source_id,
        "bundle_id": source.bundle_id,
        "account_dir": source.account_dir,
        "account_id": source.account_id,
        "version": source.version,
        "cache_dir": str(target_dir),
        "shard_ok": shard_ok,
        "shard_failed": shard_fail,
        "files": file_reports,
    }
    meta_path = target_dir / "cache_meta.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.chmod(meta_path, 0o600)

    if shard_fail > 0 and shard_ok == 0:
        assert first_error is not None
        raise DeskError(
            first_error.code,
            f"全部 {shard_fail} 个消息分库均失败: {first_error.message}",
            {"source_id": source.source_id, "files": file_reports},
        )
    if shard_fail > 0:
        raise DeskError(
            "PARTIAL_SHARD_FAILURE",
            f"部分消息分库失败（成功 {shard_ok}，失败 {shard_fail}），已记录逐库状态。",
            {"source_id": source.source_id, "files": file_reports},
        )
    return meta
