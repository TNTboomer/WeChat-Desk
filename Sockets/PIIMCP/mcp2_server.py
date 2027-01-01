#!/usr/bin/env python3
"""WeChat Desk v2.0 — PIIMCP (MCP 2.0) read-only privacy-gated server.

Exposes three high-density, evidence-cited, default-redacted memory tools:
- `search_memory`: context-window search with `evidence_ref` and PII redaction
- `extract_commitments_and_artifacts`: links, files, high quotes & commitment candidates
- `build_context`: compact topic context package bounded by `max_tokens_budget`

Honors the Kill-Switch file (`<cache_root>/.mcp_killed`) immediately when tripped
from the macOS menu bar.
"""
from __future__ import annotations

import datetime as dt
import json
from pathlib import Path
import re
import sys
from typing import Any, Dict, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
SCRIPTS_DIR = HERE.parent.parent / "scripts"
for candidate in (HERE, SCRIPTS_DIR):
    if candidate.is_dir() and str(candidate) not in sys.path:
        sys.path.insert(0, str(candidate))

import chat_reader  # noqa: E402
import keystore  # noqa: E402

PHONE_RE = re.compile(r"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
TOKEN_URL_RE = re.compile(r"(?i)([?&](?:token|auth|key|session|password|secret)=)[^&\s]+")
COMMITMENT_RE = re.compile(r"(明天|下周|周末|待会|回头|晚点|答应|记得|发你|发给你|安排|截止|确认一下|同步一下)")


def _is_valid_cn_id(val: str) -> bool:
    u = val.upper()
    if len(u) != 18:
        return False
    weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
    check = "10X98765432"
    try:
        s = sum(int(u[i]) * weights[i] for i in range(17))
    except ValueError:
        return False
    return u[17] == check[s % 11]


CN_ID_RE = re.compile(r"\b[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b")


def redact_pii(text: str, mapping: Dict[str, str], counters: Dict[str, int]) -> Tuple[str, int]:
    count = 0

    def sub_token(raw: str, category: str) -> str:
        nonlocal count
        count += 1
        if raw in mapping:
            return mapping[raw]
        idx = counters.get(category, 0) + 1
        counters[category] = idx
        tag = f"[{category}_{idx}]"
        mapping[raw] = tag
        return tag

    text = TOKEN_URL_RE.sub(lambda m: sub_token(m.group(0), "凭据"), text)
    text = CN_ID_RE.sub(lambda m: sub_token(m.group(0), "身份证") if _is_valid_cn_id(m.group(0)) else m.group(0), text)
    text = PHONE_RE.sub(lambda m: sub_token(m.group(0), "手机"), text)
    text = EMAIL_RE.sub(lambda m: sub_token(m.group(0), "邮箱"), text)
    return text, count


def _parse_since_days(time_range: str) -> Optional[dt.date]:
    raw = (time_range or "").strip().lower()
    today = dt.datetime.now(chat_reader.TZ).date()
    m = re.fullmatch(r"since:(\d+)([dy])", raw)
    if m:
        n = int(m.group(1))
        days = n * 365 if m.group(2) == "y" else n
        return today - dt.timedelta(days=days)
    if raw == "all" or not raw:
        return None
    return today - dt.timedelta(days=90)


def is_killed(cache_root: Path) -> bool:
    return (cache_root / ".mcp_killed").exists()


TOOLS_V2: List[Dict[str, Any]] = [
    {
        "name": "search_memory",
        "description": "Search decrypted archives with surrounding context window, mandatory PII redaction, and evidence references.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id", "query"],
            "properties": {
                "source_id": {"type": "string"},
                "query": {"type": "string"},
                "time_range": {"type": "string"},
                "contacts": {"type": "array", "items": {"type": "string"}},
                "context_window": {"type": "integer", "minimum": 0, "maximum": 10},
                "limit": {"type": "integer", "minimum": 1, "maximum": 30},
            },
        },
    },
    {
        "name": "extract_commitments_and_artifacts",
        "description": "Extract links, files, high quotes, and candidate commitments/todos with original evidence slices.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id"],
            "properties": {
                "source_id": {"type": "string"},
                "time_range": {"type": "string"},
                "contacts": {"type": "array", "items": {"type": "string"}},
                "categories": {"type": "array", "items": {"type": "string"}},
            },
        },
    },
    {
        "name": "build_context",
        "description": "Build a token-bounded, PII-redacted topic memory package with evidence references.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id", "topic"],
            "properties": {
                "source_id": {"type": "string"},
                "topic": {"type": "string"},
                "time_range": {"type": "string"},
                "max_tokens_budget": {"type": "integer", "minimum": 200, "maximum": 8000},
            },
        },
    },
]


def _load_rows(cache_root: Path, source_id: str, time_range: str = "", contacts: Optional[List[str]] = None) -> List[Dict[str, Any]]:
    cdir = keystore.cache_dir_for_source(cache_root, source_id)
    if not cdir.is_dir():
        raise ValueError(f"Archive cache not found for source_id={source_id}")
    since = _parse_since_days(time_range)
    rows, _shards, _dups = chat_reader.read_messages(
        cdir,
        source_id=source_id,
        since=since,
        usernames=contacts if contacts else None,
        newest_first=False,
        include_hash=False,
    )
    return rows


def handle_tool_v2(name: str, args: Dict[str, Any], cache_root: Path) -> Dict[str, Any]:
    if is_killed(cache_root):
        raise PermissionError("AI kill-switch is active; all MCP 2.0 requests are blocked.")

    sid = str(args.get("source_id") or "")
    mapping: Dict[str, str] = {}
    counters: Dict[str, int] = {}
    total_redacted = 0

    def clean(s: str) -> str:
        nonlocal total_redacted
        out, c = redact_pii(s, mapping, counters)
        total_redacted += c
        return out

    if name == "search_memory":
        q = str(args.get("query") or "").strip().lower()
        win = max(0, min(10, int(args.get("context_window") or 5)))
        lim = max(1, min(30, int(args.get("limit") or 10)))
        rows = _load_rows(cache_root, sid, str(args.get("time_range") or "since:90d"), args.get("contacts"))
        slices = []
        for idx, r in enumerate(rows):
            if q and q not in (r.get("text") or "").lower():
                continue
            lo = max(0, idx - win)
            hi = min(len(rows), idx + win + 1)
            slices.append({
                "evidence_ref": {
                    "archive_id": sid,
                    "message_id": r.get("server_id") or r.get("local_id"),
                    "timestamp": r.get("time"),
                    "chat_label": clean(r.get("conversation") or ""),
                },
                "match_text": clean(r.get("text") or ""),
                "context": [
                    {
                        "time": c.get("time"),
                        "sender": "我" if c.get("is_self") else clean(c.get("sender") or ""),
                        "text": clean(c.get("text") or ""),
                    }
                    for c in rows[lo:hi]
                ],
            })
            if len(slices) >= lim:
                break
        return {"count": len(slices), "redacted_count": total_redacted, "slices": slices}

    if name == "extract_commitments_and_artifacts":
        rows = _load_rows(cache_root, sid, str(args.get("time_range") or "since:90d"), args.get("contacts"))
        links, files, quotes, commitments = [], [], [], []
        for r in rows:
            txt = r.get("text") or ""
            ev = {"archive_id": sid, "message_id": r.get("server_id") or r.get("local_id"), "timestamp": r.get("time")}
            if txt.startswith("[链接]") or "http://" in txt or "https://" in txt:
                links.append({"title": clean(txt[:120]), "evidence_ref": ev})
            elif txt.startswith("[文件]"):
                files.append({"title": clean(txt[:120]), "evidence_ref": ev})
            elif "（回复：" in txt:
                quotes.append({"text": clean(txt[:160]), "evidence_ref": ev})
            if r.get("msg_type") == 1 and COMMITMENT_RE.search(txt):
                commitments.append({"candidate_text": clean(txt[:160]), "confidence": "candidate", "evidence_ref": ev})
        return {
            "redacted_count": total_redacted,
            "links": links[:30],
            "files": files[:30],
            "quotes": quotes[:20],
            "commitments": commitments[:25],
        }

    if name == "build_context":
        topic = str(args.get("topic") or "").strip().lower()
        budget = max(200, min(8000, int(args.get("max_tokens_budget") or 2500)))
        char_budget = budget * 2
        rows = _load_rows(cache_root, sid, str(args.get("time_range") or "since:90d"))
        matched = [r for r in rows if not topic or topic in (r.get("text") or "").lower()]
        used_chars = 0
        items = []
        for r in matched:
            line = clean(r.get("text") or "")
            if used_chars + len(line) > char_budget:
                break
            used_chars += len(line)
            items.append({
                "time": r.get("time"),
                "sender": "我" if r.get("is_self") else clean(r.get("sender") or ""),
                "text": line,
                "evidence_ref": {"archive_id": sid, "message_id": r.get("server_id") or r.get("local_id"), "timestamp": r.get("time")},
            })
        return {
            "topic": topic,
            "token_budget": budget,
            "included_messages": len(items),
            "redacted_count": total_redacted,
            "items": items,
        }

    raise ValueError(f"Unknown MCP 2.0 tool: {name}")


def handle_rpc(msg: Dict[str, Any], cache_root: Optional[Path] = None) -> Optional[Dict[str, Any]]:
    root = cache_root or keystore.default_cache_root()
    method = msg.get("method")
    req_id = msg.get("id")
    if method == "notifications/initialized":
        return None
    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "wechat-desk-pii-mcp", "version": "2.0.0"},
            },
        }
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS_V2}}
    if method == "tools/call":
        params = msg.get("params") or {}
        try:
            payload = handle_tool_v2(str(params.get("name") or ""), dict(params.get("arguments") or {}), root)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False)}]},
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"isError": True, "content": [{"type": "text", "text": str(exc)}]},
            }
    if req_id is None:
        return None
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def main() -> int:
    cache_root = keystore.default_cache_root()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        reply = handle_rpc(msg, cache_root)
        if reply is not None:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
