"""Full conversation reader and multi-format exporter over an isolated cache dir.

Reads ONLY plaintext caches produced under `<cache_root>/<source_id>/` (or an explicit
plaintext v4 snapshot dir). Supports zstd decompression via Homebrew/system libzstd,
sender resolution via Name2Id, message-type labeling, and JSONL / CSV / TXT / HTML
exports with companion `.manifest.json` provenance + SHA-256 chain.
"""
from __future__ import annotations

from contextlib import closing
import csv
import ctypes
import ctypes.util
import datetime as dt
import hashlib
import html
import json
import os
from pathlib import Path
import re
import sqlite3
import tempfile
from typing import Any, Dict, List, Optional, Sequence, Tuple

import source_registry as sr

TZ = dt.timezone(dt.timedelta(hours=8))
MAX_ZSTD_BYTES = 8 * 1024 * 1024
MANIFEST_SCHEMA = "wechat-desk-manifest/v1"

KIND_LABELS: Dict[int, str] = {
    1: "文本",
    3: "图片",
    34: "语音",
    42: "名片",
    43: "视频",
    47: "表情",
    48: "位置",
    49: "应用消息",
    50: "通话",
    10000: "系统消息",
    10002: "撤回",
}


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _safe_filename(name: str) -> str:
    cleaned = re.sub(r'[\\/:*?"<>|\r\n]+', "_", (name or "").strip())
    return cleaned[:64] or "chat"


def _open_ro(path: Path) -> closing:
    conn = sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)
    conn.execute("PRAGMA query_only = ON")
    conn.execute("PRAGMA trusted_schema = OFF")
    conn.text_factory = lambda b: b.decode("utf-8", "replace") if isinstance(b, bytes) else b
    return closing(conn)


def _table_columns(conn: sqlite3.Connection, table: str) -> List[str]:
    safe = table.replace('"', '""')
    return [row[1] for row in conn.execute(f'PRAGMA table_info("{safe}")').fetchall()]


def _decompress_zstd(data: bytes) -> bytes:
    if not hasattr(_decompress_zstd, "_lib"):
        lib_path = ctypes.util.find_library("zstd")
        for candidate in ("/opt/homebrew/lib/libzstd.dylib", "/usr/local/lib/libzstd.dylib"):
            if not lib_path and Path(candidate).is_file():
                lib_path = candidate
        if not lib_path:
            raise sr.DeskError("ZSTD_UNAVAILABLE", "检测到 zstd 压缩消息，但未找到系统 libzstd。")
        lib = ctypes.CDLL(lib_path)
        lib.ZSTD_decompress.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t]
        lib.ZSTD_decompress.restype = ctypes.c_size_t
        _decompress_zstd._lib = lib  # type: ignore[attr-defined]
        _decompress_zstd._buf = ctypes.create_string_buffer(MAX_ZSTD_BYTES)  # type: ignore[attr-defined]
    size = _decompress_zstd._lib.ZSTD_decompress(_decompress_zstd._buf, MAX_ZSTD_BYTES, data, len(data))  # type: ignore[attr-defined]
    if size > MAX_ZSTD_BYTES:
        raise sr.DeskError("DB_CORRUPT", "zstd 解压失败或超过 8 MiB 上限。")
    return _decompress_zstd._buf[:size]  # type: ignore[attr-defined]


def _decode_content(value: Any, ct_flag: Any = None) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if isinstance(value, (bytes, bytearray)):
        raw = bytes(value)
        if ct_flag == 4 or raw.startswith(b"\x28\xb5\x2f\xfd"):
            raw = _decompress_zstd(raw)
        return raw.decode("utf-8", "replace")
    return str(value)


def _locate_cache_files(cache_dir: Path) -> Tuple[Path, List[Path]]:
    options = [
        (cache_dir / "contact.db", cache_dir),
        (cache_dir / "contact" / "contact.db", cache_dir / "message"),
    ]
    for contact, msg_dir in options:
        if contact.is_file() and msg_dir.is_dir():
            shards = sorted(
                (p for p in msg_dir.iterdir() if p.is_file() and sr.SHARD_RE.fullmatch(p.name)),
                key=lambda p: int(sr.SHARD_RE.fullmatch(p.name).group(1)),  # type: ignore[union-attr]
            )
            if shards:
                return contact, shards
    raise sr.DeskError("DB_MISSING", f"缓存目录缺少 contact.db 或数字消息分库: {cache_dir}")


def _load_contacts(contact_db: Path) -> Dict[str, Dict[str, Any]]:
    contacts: Dict[str, Dict[str, Any]] = {}
    with _open_ro(contact_db) as conn:
        existing = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        for tbl in ("contact", "stranger"):
            if tbl not in existing:
                continue
            cols = {c.lower(): c for c in _table_columns(conn, tbl)}
            if "username" not in cols:
                continue
            sel = ", ".join(
                f'"{cols[k]}"' if k in cols else "NULL"
                for k in ("username", "nick_name", "remark", "alias")
            )
            for username, nickname, remark, alias in conn.execute(f'SELECT {sel} FROM "{tbl}"'):
                if not username or username in contacts:
                    continue
                display = (remark or "").strip() or (nickname or "").strip() or (alias or "").strip() or username
                kind = "group" if username.endswith("@chatroom") else ("official" if username.startswith("gh_") else "friend")
                contacts[username] = {
                    "username": username,
                    "display_name": display,
                    "nickname": (nickname or "").strip(),
                    "remark": (remark or "").strip(),
                    "alias": (alias or "").strip(),
                    "kind": kind,
                    "table": "Msg_" + hashlib.md5(username.encode("utf-8")).hexdigest(),
                }
    return contacts


def _resolve_owner_wxid(shards: List[Path], account_id: str) -> str:
    candidates = []
    if "_" in account_id:
        candidates.append(account_id.rsplit("_", 1)[0])
    if account_id:
        candidates.append(account_id)
    for shard in shards:
        try:
            with _open_ro(shard) as conn:
                tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                if "Name2Id" not in tables:
                    continue
                for cand in candidates:
                    if conn.execute("SELECT 1 FROM Name2Id WHERE user_name=? LIMIT 1", (cand,)).fetchone():
                        return cand
        except sqlite3.Error:
            continue
    return candidates[0] if candidates else ""


def list_conversations(cache_dir: Path, *, query: str = "", kind: str = "all") -> List[Dict[str, Any]]:
    contact_db, shards = _locate_cache_files(cache_dir)
    contacts = _load_contacts(contact_db)
    by_table = {c["table"].lower(): c for c in contacts.values()}
    counts: Dict[str, int] = {}
    latest_ts: Dict[str, int] = {}

    for shard in shards:
        with _open_ro(shard) as conn:
            tables = [
                r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
                if r[0].lower().startswith("msg_")
            ]
            for tbl in tables:
                key = tbl.lower()
                if key not in by_table:
                    continue
                safe = tbl.replace('"', '""')
                try:
                    cnt, mx = conn.execute(f'SELECT COUNT(*), MAX(create_time) FROM "{safe}"').fetchone()
                except sqlite3.Error:
                    continue
                if cnt:
                    counts[key] = counts.get(key, 0) + int(cnt)
                if mx is not None:
                    latest_ts[key] = max(latest_ts.get(key, 0), int(mx))

    q = (query or "").strip().lower()
    k = (kind or "all").strip().lower()
    rows: List[Dict[str, Any]] = []
    for key, c in by_table.items():
        if key not in counts:
            continue
        if k != "all" and c["kind"] != k:
            continue
        blob = " ".join((c["display_name"], c["nickname"], c["remark"], c["alias"], c["username"])).lower()
        if q and q not in blob:
            continue
        ts = latest_ts.get(key)
        rows.append(
            {
                "username": c["username"],
                "display_name": c["display_name"],
                "remark": c["remark"],
                "nickname": c["nickname"],
                "alias": c["alias"],
                "kind": c["kind"],
                "message_count": counts[key],
                "latest_time_unix": ts,
                "latest_time_iso": dt.datetime.fromtimestamp(ts, TZ).isoformat() if ts is not None else None,
            }
        )
    rows.sort(key=lambda r: (-(r["latest_time_unix"] or 0), -r["message_count"], r["display_name"]))
    return rows


def read_messages(
    cache_dir: Path,
    *,
    usernames: Optional[Sequence[str]] = None,
    source_id: str = "",
    bundle_id: str = "",
    account_id: str = "",
    query: str = "",
    since: Optional[dt.date] = None,
    until: Optional[dt.date] = None,
    text_only: bool = False,
    limit: Optional[int] = None,
    newest_first: bool = False,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], int]:
    """Read messages across all shards in `cache_dir`. Returns `(rows, shard_stats, duplicates)`."""
    contact_db, shards = _locate_cache_files(cache_dir)
    contacts = _load_contacts(contact_db)
    owner_wxid = _resolve_owner_wxid(shards, account_id)

    target_contacts = (
        [contacts[u] for u in usernames if u in contacts]
        if usernames
        else list(contacts.values())
    )
    by_table = {c["table"].lower(): c for c in target_contacts}
    start_ts = int(dt.datetime.combine(since, dt.time(), TZ).timestamp()) if since else 0
    stop_ts = int(dt.datetime.combine(until, dt.time(), TZ).timestamp()) + 86400 if until else 253402264800

    seen: Dict[Tuple[Any, ...], str] = {}
    duplicates = 0
    out: List[Dict[str, Any]] = []
    shard_stats: List[Dict[str, Any]] = []
    q = (query or "").strip().lower()

    for shard in shards:
        stat: Dict[str, Any] = {
            "name": shard.name,
            "size_bytes": shard.stat().st_size,
            "sha256": _sha256_file(shard),
            "matched_count": 0,
            "min_time_iso": None,
            "max_time_iso": None,
            "status": "ok",
        }
        with _open_ro(shard) as conn:
            tables = {r[0].lower(): r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            name2id: Dict[int, str] = {}
            if "name2id" in tables:
                try:
                    for rid, uname in conn.execute(f'SELECT rowid, user_name FROM "{tables["name2id"]}"'):
                        name2id[int(rid)] = uname or ""
                except sqlite3.Error:
                    pass

            for low_tbl, c in by_table.items():
                real_tbl = tables.get(low_tbl)
                if not real_tbl:
                    continue
                cols = {col.lower(): col for col in _table_columns(conn, real_tbl)}
                if "create_time" not in cols:
                    continue
                wanted = ("local_id", "server_id", "create_time", "local_type", "real_sender_id", "message_content", "wcdb_ct_message_content")
                sel = ", ".join(f'"{cols[k]}"' if k in cols else "NULL" for k in wanted)
                safe = real_tbl.replace('"', '""')
                where = f'"{cols["create_time"]}" >= ? AND "{cols["create_time"]}" < ?'
                params: List[Any] = [start_ts, stop_ts]
                if text_only and "local_type" in cols:
                    where += f' AND ("{cols["local_type"]}" & 4294967295) = 1'
                order = f'"{cols["create_time"]}" DESC' if newest_first else f'"{cols["create_time"]}" ASC'
                sql = f'SELECT {sel} FROM "{safe}" WHERE {where} ORDER BY {order}'
                for lid, sid, ts, ltype, rsid, raw_content, ct_flag in conn.execute(sql, params):
                    if ts is None:
                        continue
                    base_type = int(ltype or 0) & 0xFFFFFFFF
                    kind_label = KIND_LABELS.get(base_type, f"类型{base_type}")
                    text = _decode_content(raw_content, ct_flag)
                    if c["kind"] == "group" and base_type == 1:
                        text = re.sub(r"^[a-zA-Z0-9_@.-]{1,90}:\r?\n", "", text, count=1)
                    if base_type != 1 and not text:
                        text = f"[{kind_label}]"
                    if q and q not in text.lower() and q not in c["display_name"].lower():
                        continue
                    iso = dt.datetime.fromtimestamp(int(ts), TZ).isoformat()
                    sid_str = str(sid or "")
                    lid_str = str(lid or "")
                    dedup_key: Tuple[Any, ...] = (c["username"], sid_str) if sid_str and sid_str != "0" else (c["username"], lid_str, int(ts))
                    digest = hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()
                    if dedup_key in seen:
                        if seen[dedup_key] == digest:
                            duplicates += 1
                            continue
                    else:
                        seen[dedup_key] = digest

                    sender_wxid = name2id.get(int(rsid)) if rsid not in (None, "") else ""
                    if c["kind"] == "group":
                        is_self = (sender_wxid == owner_wxid) if (sender_wxid and owner_wxid) else (rsid in (None, 0, ""))
                    else:
                        is_self = (sender_wxid != c["username"]) if sender_wxid else (rsid in (None, 0, ""))
                    sender_name = "我" if is_self else (contacts.get(sender_wxid, {}).get("display_name") if sender_wxid else c["display_name"])

                    stat["matched_count"] += 1
                    if stat["min_time_iso"] is None or iso < stat["min_time_iso"]:
                        stat["min_time_iso"] = iso
                    if stat["max_time_iso"] is None or iso > stat["max_time_iso"]:
                        stat["max_time_iso"] = iso

                    out.append(
                        {
                            "source_id": source_id,
                            "bundle_id": bundle_id,
                            "account_id": account_id,
                            "conversation": c["display_name"],
                            "username": c["username"],
                            "conversation_kind": c["kind"],
                            "server_id": sid_str,
                            "local_id": lid_str,
                            "time": iso,
                            "timestamp_unix": int(ts),
                            "is_self": bool(is_self),
                            "sender": sender_name or "",
                            "sender_wxid": sender_wxid or "",
                            "msg_type": base_type,
                            "kind": kind_label,
                            "text": text,
                        }
                    )
        shard_stats.append(stat)

    out.sort(key=lambda r: (r["timestamp_unix"], int(r["local_id"]) if r["local_id"].isdigit() else 0), reverse=newest_first)
    if limit is not None and limit > 0:
        out = out[:limit]
    return out, shard_stats, duplicates


def _chain_head(rows: List[Dict[str, Any]]) -> str:
    prev = "0" * 64
    for row in rows:
        canonical = json.dumps(
            {
                "source_id": row["source_id"],
                "username": row["username"],
                "server_id": row["server_id"],
                "local_id": row["local_id"],
                "time": row["time"],
                "text_sha256": hashlib.sha256(row["text"].encode("utf-8", "replace")).hexdigest(),
            },
            ensure_ascii=False,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
        prev = hashlib.sha256(prev.encode("ascii") + b"\n" + canonical).hexdigest()
    return prev


def _write_atomic(dest: Path, content: str) -> None:
    if dest.exists() or dest.is_symlink():
        raise sr.DeskError("OUTPUT_EXISTS", f"输出文件已存在，未覆盖: {dest}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{dest.name}-", dir=str(dest.parent))
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(content)
        os.replace(tmp_name, dest)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _render_html(rows: List[Dict[str, Any]], title: str, meta: Dict[str, Any]) -> str:
    items = []
    for r in rows:
        cls = "msg me" if r["is_self"] else "msg"
        who = html.escape(r["sender"] or r["conversation"])
        when = html.escape(r["time"].replace("T", " ")[:19])
        conv = html.escape(r["conversation"])
        body = html.escape(r["text"]).replace("\n", "<br>")
        items.append(
            f'<div class="{cls}"><div class="meta"><b>{who}</b> · {conv} · {when}</div>'
            f'<div class="bubble">{body}</div></div>'
        )
    header = html.escape(
        f"source_id={meta['source_id']} · bundle={meta['bundle_id']} · "
        f"消息 {len(rows)} 条 · 最新 {meta['latest_time_iso'] or '-'}"
    )
    return (
        "<!DOCTYPE html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">"
        f"<title>{html.escape(title)}</title>"
        "<style>"
        "body{font-family:-apple-system,PingFang SC,sans-serif;background:#eef1f4;margin:0;padding:24px;color:#1d242a}"
        "header{max-width:860px;margin:0 auto 16px;padding:14px 18px;background:#fff;border-radius:12px;box-shadow:0 1px 4px rgba(0,0,0,.06)}"
        "header small{color:#66707a;display:block;margin-top:4px;font-family:ui-monospace,monospace}"
        "main{max-width:860px;margin:0 auto}"
        ".msg{margin:12px 0;display:flex;flex-direction:column;align-items:flex-start}"
        ".msg.me{align-items:flex-end}"
        ".meta{font-size:11px;color:#6e7881;margin:0 4px 4px}"
        ".bubble{max-width:74%;padding:10px 14px;border-radius:12px;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.05);line-height:1.5;word-break:break-word}"
        ".msg.me .bubble{background:#a9ea7a}"
        "</style></head><body>"
        f"<header><h1>{html.escape(title)}</h1><small>{header}</small></header>"
        f"<main>{''.join(items)}</main></body></html>\n"
    )


def export_multi(
    cache_dir: Path,
    out_dir: Path,
    formats: Sequence[str],
    *,
    source_id: str = "",
    bundle_id: str = "",
    account_id: str = "",
    usernames: Optional[Sequence[str]] = None,
    query: str = "",
    since: Optional[dt.date] = None,
    until: Optional[dt.date] = None,
    text_only: bool = False,
    base_name: Optional[str] = None,
) -> Dict[str, Any]:
    """Export one or more conversations to jsonl/csv/txt/html + provenance manifest."""
    fmt_list = [f.strip().lower() for f in formats if f.strip()]
    allowed = {"jsonl", "csv", "txt", "html"}
    if not fmt_list or any(f not in allowed for f in fmt_list):
        raise sr.DeskError("INVALID_FORMAT", f"导出格式仅支持 {sorted(allowed)}，收到 {fmt_list}")

    rows, shard_stats, duplicates = read_messages(
        cache_dir,
        usernames=usernames,
        source_id=source_id,
        bundle_id=bundle_id,
        account_id=account_id,
        query=query,
        since=since,
        until=until,
        text_only=text_only,
        newest_first=False,
    )
    if not rows:
        raise sr.DeskError("EXPORT_EMPTY", "当前筛选条件下没有可导出的消息，未生成空文件。")

    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now(TZ).strftime("%Y%m%d_%H%M%S")
    stem = _safe_filename(base_name or (rows[0]["conversation"] if usernames and len(usernames) == 1 else f"{account_id or 'wechat'}_all"))
    prefix = f"{stem}_{stamp}"
    earliest = min(r["time"] for r in rows)
    latest = max(r["time"] for r in rows)
    written: List[Dict[str, Any]] = []

    if "jsonl" in fmt_list:
        p = out_dir / f"{prefix}.jsonl"
        _write_atomic(p, "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        written.append({"format": "jsonl", "path": str(p), "size_bytes": p.stat().st_size, "sha256": _sha256_file(p)})

    if "csv" in fmt_list:
        import io
        p = out_dir / f"{prefix}.csv"
        buf = io.StringIO()
        cols = ["source_id", "bundle_id", "account_id", "conversation", "username", "time", "sender", "is_self", "kind", "text", "server_id", "local_id"]
        w = csv.DictWriter(buf, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
        _write_atomic(p, "\ufeff" + buf.getvalue())
        written.append({"format": "csv", "path": str(p), "size_bytes": p.stat().st_size, "sha256": _sha256_file(p)})

    if "txt" in fmt_list:
        p = out_dir / f"{prefix}.txt"
        lines = [
            "WeChat Desk 聊天记录导出",
            f"来源: {bundle_id} / {account_id} (source_id={source_id})",
            f"范围: {earliest} ~ {latest} · 共 {len(rows)} 条",
            "=" * 40,
        ]
        for r in rows:
            lines.append(f"[{r['time'].replace('T', ' ')[:19]}] ({r['conversation']}) {r['sender']}: {r['text']}")
        _write_atomic(p, "\n".join(lines) + "\n")
        written.append({"format": "txt", "path": str(p), "size_bytes": p.stat().st_size, "sha256": _sha256_file(p)})

    if "html" in fmt_list:
        p = out_dir / f"{prefix}.html"
        html_doc = _render_html(
            rows,
            f"微信导出 · {stem}",
            {"source_id": source_id, "bundle_id": bundle_id, "latest_time_iso": latest},
        )
        _write_atomic(p, html_doc)
        written.append({"format": "html", "path": str(p), "size_bytes": p.stat().st_size, "sha256": _sha256_file(p)})

    chain_head = _chain_head(rows)
    manifest_path = out_dir / f"{prefix}.manifest.json"
    manifest = {
        "schema": MANIFEST_SCHEMA,
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "source": {
            "source_id": source_id or None,
            "bundle_id": bundle_id or None,
            "account_id": account_id or None,
            "cache_dir": str(cache_dir),
        },
        "shards": shard_stats,
        "coverage": {
            "since": since.isoformat() if since else None,
            "until": until.isoformat() if until else None,
            "query": query or None,
            "usernames": list(usernames) if usernames else None,
            "text_only": bool(text_only),
            "exported_count": len(rows),
            "duplicates_removed": duplicates,
            "earliest_time_iso": earliest,
            "latest_time_iso": latest,
        },
        "files": written,
        "integrity": {
            "chain_algorithm": "SHA-256(previous_record_hash + canonical_row)",
            "chain_head_sha256": chain_head,
        },
    }
    _write_atomic(manifest_path, json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    return {
        "exported_count": len(rows),
        "duplicates_removed": duplicates,
        "earliest_time_iso": earliest,
        "latest_time_iso": latest,
        "files": written,
        "manifest": str(manifest_path),
        "chain_head_sha256": chain_head,
    }
