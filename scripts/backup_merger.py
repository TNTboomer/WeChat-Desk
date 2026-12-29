"""Smart cross-version / cross-PC WeChat backup detector and non-destructive merger.

Recognizes heterogeneous local backups (never modifies any source):
- macOS / Windows WeChat 4.x plaintext snapshots (`db_storage` or flat `contact.db` + `message_*.db`)
- macOS / Windows WeChat 3.x plaintext snapshots (`Message/msg_*.db` + `wccontact_new2.db`)
- JSONL / CSV / JSON exports from WeChat Desk, wechat-exporter, or Moect

Deduplicates across PCs/versions using `(conversation_ref, server_id)` when available,
falling back to `(conversation_ref, timestamp_unix, text_sha256)`. Flags content conflicts
explicitly instead of silently dropping records.
"""
from __future__ import annotations

from contextlib import closing
import csv
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import tempfile
from typing import Any, Dict, Iterable, List, Optional, Tuple

import chat_reader
import source_registry as sr

TZ = dt.timezone(dt.timedelta(hours=8))


def _md5(text: str) -> str:
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def _parse_iso_to_unix(value: str) -> Optional[int]:
    raw = (value or "").strip()
    if not raw:
        return None
    if raw.endswith("Z"):
        raw = raw[:-1] + "+00:00"
    raw = raw.replace(" ", "T", 1) if len(raw) >= 19 and raw[10] == " " else raw
    try:
        parsed = dt.datetime.fromisoformat(raw)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=TZ)
    return int(parsed.timestamp())


def detect_backup(path: Path) -> Dict[str, Any]:
    """Identify backup format, version era, layout, and message file counts."""
    p = path.resolve()
    if not p.exists():
        raise sr.DeskError("SOURCE_NOT_FOUND", f"备份路径不存在: {p}")

    if p.is_file():
        ext = p.suffix.lower()
        if ext in (".jsonl", ".ndjson", ".csv", ".json"):
            return {
                "path": str(p),
                "format": f"archive_{ext.lstrip('.')}",
                "era": "archive",
                "readable": True,
                "label": f"{ext.upper().lstrip('.')} 导出文件",
                "file_count": 1,
            }
        raise sr.DeskError("INVALID_FORMAT", f"暂不支持的文件类型: {p.name}")

    # Directory detection across macOS & Windows 3.x / 4.x plaintext layouts
    if (p / "contact.db").is_file() and list(p.glob("message_[0-9]*.db")):
        shards = sorted(x for x in p.glob("message_*.db") if sr.SHARD_RE.fullmatch(x.name))
        return {
            "path": str(p),
            "format": "v4_flat",
            "era": "v4",
            "readable": _is_plain(shards[0]) if shards else False,
            "label": "WeChat 4.x 平铺备份",
            "file_count": len(shards),
        }
    if (p / "contact" / "contact.db").is_file() and (p / "message").is_dir():
        shards = sorted(x for x in (p / "message").glob("message_*.db") if sr.SHARD_RE.fullmatch(x.name))
        if shards:
            return {
                "path": str(p),
                "format": "v4_nested",
                "era": "v4",
                "readable": _is_plain(shards[0]),
                "label": "WeChat 4.x 分目录备份",
                "file_count": len(shards),
            }
    if (p / "db_storage" / "contact" / "contact.db").is_file() and (p / "db_storage" / "message").is_dir():
        shards = sorted(x for x in (p / "db_storage" / "message").glob("message_*.db") if sr.SHARD_RE.fullmatch(x.name))
        if shards:
            return {
                "path": str(p),
                "format": "v4_account_dir",
                "era": "v4",
                "readable": _is_plain(shards[0]),
                "label": "WeChat 4.x 账号目录",
                "file_count": len(shards),
            }
    v3_msgs = sorted(p.glob("Message/msg_*.db")) or sorted(p.glob("msg_*.db"))
    if v3_msgs:
        return {
            "path": str(p),
            "format": "v3_plaintext",
            "era": "v3",
            "readable": _is_plain(v3_msgs[0]),
            "label": "WeChat 3.x 旧版备份",
            "file_count": len(v3_msgs),
        }
    raise sr.DeskError("UNKNOWN_BACKUP_FORMAT", f"未识别的备份目录结构: {p.name}")


def _is_plain(path: Path) -> bool:
    try:
        with path.open("rb") as fh:
            return fh.read(16) == sr.SQLITE_MAGIC
    except OSError:
        return False


def _iter_v3_records(root: Path, source_label: str) -> Iterable[Dict[str, Any]]:
    msg_dir = root / "Message" if (root / "Message").is_dir() else root
    contact_candidates = [root / "Contact" / "wccontact_new2.db", root / "wccontact_new2.db"]
    contacts: Dict[str, str] = {}
    for cdb in contact_candidates:
        if cdb.is_file() and _is_plain(cdb):
            with closing(sqlite3.connect(cdb.as_uri() + "?mode=ro&immutable=1", uri=True)) as conn:
                conn.text_factory = lambda b: b.decode("utf-8", "replace") if isinstance(b, bytes) else b
                try:
                    for u, nick, rem in conn.execute("SELECT m_nsUsrName, nickname, m_nsRemark FROM WCContact"):
                        if u:
                            contacts[u] = (rem or "").strip() or (nick or "").strip() or u
                except sqlite3.Error:
                    pass
            break
    by_tbl = {("chat_" + _md5(u)).lower(): (u, name) for u, name in contacts.items()}

    for shard in sorted(msg_dir.glob("msg_*.db")):
        if not _is_plain(shard):
            continue
        with closing(sqlite3.connect(shard.as_uri() + "?mode=ro&immutable=1", uri=True)) as conn:
            conn.text_factory = lambda b: b.decode("utf-8", "replace") if isinstance(b, bytes) else b
            tables = [r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")]
            for tbl in tables:
                low = tbl.lower()
                if not low.startswith("chat_") or low.startswith(("chatext", "chatcrypt")):
                    continue
                username, display = by_tbl.get(low, (low, low))
                cols = {r[1].lower(): r[1] for r in conn.execute(f'PRAGMA table_info("{tbl}")')}
                tcol = next((cols[k] for k in ("msgcreatetime", "createtime") if k in cols), None)
                ccol = next((cols[k] for k in ("msgcontent", "message") if k in cols), None)
                if not tcol or not ccol:
                    continue
                lcol = next((cols[k] for k in ("meslocalid",) if k in cols), None)
                scol = next((cols[k] for k in ("messvrid", "mesmessvrid") if k in cols), None)
                mcol = next((cols[k] for k in ("messagetype", "type", "messgaetype") if k in cols), None)
                dcol = next((cols[k] for k in ("mesdes", "des") if k in cols), None)
                sel = ", ".join([
                    f'"{lcol}"' if lcol else "NULL",
                    f'"{scol}"' if scol else "NULL",
                    f'"{tcol}"',
                    f'"{mcol}"' if mcol else "1",
                    f'"{dcol}"' if dcol else "0",
                    f'"{ccol}"',
                ])
                for lid, sid, ts, mtype, des, content in conn.execute(f'SELECT {sel} FROM "{tbl}"'):
                    if ts is None:
                        continue
                    iso = dt.datetime.fromtimestamp(int(ts), TZ).isoformat()
                    yield {
                        "origin": source_label,
                        "username": username,
                        "conversation": display,
                        "server_id": str(sid or ""),
                        "local_id": str(lid or ""),
                        "timestamp_unix": int(ts),
                        "time": iso,
                        "msg_type": int(mtype or 1),
                        "is_self": bool(des),
                        "sender": "我" if des else display,
                        "text": str(content or ""),
                    }


def _iter_archive_records(path: Path, source_label: str) -> Iterable[Dict[str, Any]]:
    ext = path.suffix.lower()
    with path.open("r", encoding="utf-8-sig", newline="") as fh:
        if ext == ".csv":
            raw_iter: Iterable[Any] = csv.DictReader(fh)
        elif ext == ".json":
            data = json.load(fh)
            if not isinstance(data, list):
                raise sr.DeskError("INVALID_FORMAT", f"JSON 文件不是数组: {path.name}")
            raw_iter = data
        else:
            raw_iter = (json.loads(line) for line in fh if line.strip())

        for raw in raw_iter:
            if not isinstance(raw, dict):
                continue
            time_str = str(raw.get("time") or raw.get("ISO8601时间") or raw.get("完整本地时间") or "")
            ts = raw.get("timestamp_unix")
            ts_int = int(ts) if isinstance(ts, (int, float)) or (isinstance(ts, str) and ts.isdigit()) else _parse_iso_to_unix(time_str)
            if ts_int is None:
                continue
            iso = dt.datetime.fromtimestamp(ts_int, TZ).isoformat()
            username = str(raw.get("username") or raw.get("group_ref") or raw.get("会话内部标识") or raw.get("conversation") or raw.get("group") or raw.get("会话名称") or "")
            conv = str(raw.get("conversation") or raw.get("group") or raw.get("会话名称") or username)
            text = str(raw.get("text") if raw.get("text") is not None else raw.get("内容", ""))
            sid = str(raw.get("server_id") or raw.get("服务端消息ID") or "")
            lid = str(raw.get("local_id") or raw.get("本地消息ID") or "")
            yield {
                "origin": source_label,
                "username": username,
                "conversation": conv,
                "server_id": sid,
                "local_id": lid,
                "timestamp_unix": ts_int,
                "time": iso,
                "msg_type": int(raw.get("msg_type") or 1),
                "is_self": bool(raw.get("is_self")) if "is_self" in raw else (str(raw.get("是否本人")) == "是"),
                "sender": str(raw.get("sender") or raw.get("发送者") or ""),
                "text": text,
            }


def _iter_source_records(info: Dict[str, Any]) -> Iterable[Dict[str, Any]]:
    p = Path(info["path"])
    label = f"{p.name} ({info['format']})"
    fmt = info["format"]
    if fmt.startswith("archive_"):
        yield from _iter_archive_records(p, label)
    elif fmt == "v3_plaintext":
        yield from _iter_v3_records(p, label)
    else:
        sub = p / "db_storage" if fmt == "v4_account_dir" else p
        rows, _shards, _dups = chat_reader.read_messages(sub, newest_first=False, include_hash=False)
        for r in rows:
            yield {
                "origin": label,
                "username": r["username"],
                "conversation": r["conversation"],
                "server_id": r["server_id"],
                "local_id": r["local_id"],
                "timestamp_unix": r["timestamp_unix"],
                "time": r["time"],
                "msg_type": r["msg_type"],
                "is_self": r["is_self"],
                "sender": r["sender"],
                "text": r["text"],
            }


def merge_backups(
    source_paths: List[Path],
    output_dir: Path,
    *,
    output_name: str = "merged",
) -> Dict[str, Any]:
    """Merge heterogeneous plaintext backups / archives into one deduplicated JSONL + manifest."""
    if len(source_paths) < 2:
        raise sr.DeskError("NEED_MULTIPLE_SOURCES", "合并至少需要选择 2 个备份来源。")
    detected = [detect_backup(p) for p in source_paths]
    unreadable = [d["path"] for d in detected if not d["readable"]]
    if unreadable:
        raise sr.DeskError(
            "DB_NOT_PLAINTEXT",
            f"以下来源尚未解密，请先完成解密后再合并: {', '.join(Path(u).name for u in unreadable)}",
            {"unreadable": unreadable},
        )

    seen: Dict[Tuple[Any, ...], Tuple[str, Dict[str, Any]]] = {}
    conflicts: List[Dict[str, Any]] = []
    source_reports: List[Dict[str, Any]] = []
    merged_rows: List[Dict[str, Any]] = []
    duplicates = 0

    for info in detected:
        src_count = 0
        src_added = 0
        src_dups = 0
        src_min: Optional[str] = None
        src_max: Optional[str] = None
        for row in _iter_source_records(info):
            src_count += 1
            t = row["time"]
            src_min = t if src_min is None else min(src_min, t)
            src_max = t if src_max is None else max(src_max, t)
            digest = hashlib.sha256(row["text"].encode("utf-8", "replace")).hexdigest()
            sid = row["server_id"]
            if sid and sid != "0":
                key: Tuple[Any, ...] = ("srv", row["conversation"], sid)
            else:
                key = ("sig", row["conversation"], row["timestamp_unix"], digest)

            if key in seen:
                prev_digest, prev_row = seen[key]
                if prev_digest == digest:
                    duplicates += 1
                    src_dups += 1
                    continue
                conflicts.append({
                    "conversation": row["conversation"],
                    "server_id": sid,
                    "time": t,
                    "kept_origin": prev_row["origin"],
                    "other_origin": row["origin"],
                })
                # Preserve both with an explicit conflict marker instead of silently dropping data.
                row = dict(row, conflict_duplicate=True)
            else:
                seen[key] = (digest, row)
            merged_rows.append(row)
            src_added += 1

        source_reports.append({
            **info,
            "scanned_count": src_count,
            "added_count": src_added,
            "duplicates_skipped": src_dups,
            "earliest_time_iso": src_min,
            "latest_time_iso": src_max,
        })

    if not merged_rows:
        raise sr.DeskError("EXPORT_EMPTY", "所选备份中没有可合并的消息。")

    merged_rows.sort(key=lambda r: (r["timestamp_unix"], r["conversation"], r["server_id"], r["local_id"]))
    output_dir.mkdir(parents=True, exist_ok=True)
    stem = re.sub(r"[^A-Za-z0-9._-]+", "_", output_name).strip("_") or "merged"
    jsonl_path = output_dir / f"{stem}.jsonl"
    manifest_path = output_dir / f"{stem}.merge_manifest.json"
    if jsonl_path.exists() or manifest_path.exists():
        raise sr.DeskError("OUTPUT_EXISTS", f"输出文件已存在，请换一个名称: {jsonl_path.name}")

    fd, tmp_name = tempfile.mkstemp(prefix=".merge-", dir=str(output_dir))
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            for row in merged_rows:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")
        os.replace(tmp_name, jsonl_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise

    manifest = {
        "schema": "wechat-desk-merge/v1",
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "sources": source_reports,
        "summary": {
            "source_count": len(source_reports),
            "merged_count": len(merged_rows),
            "duplicates_removed": duplicates,
            "conflict_count": len(conflicts),
            "earliest_time_iso": merged_rows[0]["time"],
            "latest_time_iso": merged_rows[-1]["time"],
        },
        "conflicts_sample": conflicts[:50],
        "output": str(jsonl_path),
    }
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.chmod(manifest_path, 0o600)
    return {
        "output": str(jsonl_path),
        "manifest": str(manifest_path),
        **manifest["summary"],
        "sources": source_reports,
    }
