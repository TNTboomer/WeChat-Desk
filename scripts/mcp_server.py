#!/usr/bin/env python3
"""Minimal zero-dependency read-only MCP (stdio JSON-RPC 2.0) server for WeChat Desk.

Allows Codex, Claude Code, Antigravity, or other MCP clients to query ALREADY-DECRYPTED
local WeChat Desk caches without ever accessing encryption keys or live WeChat files.
"""
from __future__ import annotations

import json
from pathlib import Path
import sys
from typing import Any, Dict, List, Optional

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import chat_reader  # noqa: E402
import keystore  # noqa: E402
import report_engine  # noqa: E402

TOOLS: List[Dict[str, Any]] = [
    {
        "name": "list_accounts",
        "description": "List locally decrypted WeChat accounts available for read-only search.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "list_conversations",
        "description": "List conversations inside a decrypted account.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id"],
            "properties": {
                "source_id": {"type": "string"},
                "query": {"type": "string"},
                "kind": {"type": "string", "enum": ["all", "friend", "group", "official"]},
            },
        },
    },
    {
        "name": "search_messages",
        "description": "Search messages across a decrypted account or specific conversation.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id"],
            "properties": {
                "source_id": {"type": "string"},
                "username": {"type": "string"},
                "query": {"type": "string"},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200},
            },
        },
    },
    {
        "name": "get_stats",
        "description": "Return summary statistics and top keywords for a decrypted account.",
        "inputSchema": {
            "type": "object",
            "required": ["source_id"],
            "properties": {
                "source_id": {"type": "string"},
                "scope": {"type": "string", "enum": ["year", "quarter", "multi_year", "all"]},
                "value": {"type": "string"},
            },
        },
    },
]


def _list_decrypted(cache_root: Path) -> List[Dict[str, Any]]:
    if not cache_root.is_dir():
        return []
    out = []
    for sub in sorted(cache_root.iterdir()):
        meta_file = sub / "cache_meta.json"
        if not meta_file.is_file():
            continue
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        out.append({
            "source_id": meta.get("source_id", sub.name),
            "bundle_id": meta.get("bundle_id", ""),
            "owner_nickname": meta.get("owner_nickname", "") or meta.get("account_id", ""),
            "shard_ok": meta.get("shard_ok", 0),
        })
    return out


def handle_tool(name: str, args: Dict[str, Any], cache_root: Path) -> Dict[str, Any]:
    if name == "list_accounts":
        return {"accounts": _list_decrypted(cache_root)}

    sid = str(args.get("source_id") or "")
    cdir = keystore.cache_dir_for_source(cache_root, sid)
    if not cdir.is_dir():
        raise ValueError(f"Decrypted cache not found for source_id={sid}")

    if name == "list_conversations":
        rows = chat_reader.list_conversations(cdir, query=str(args.get("query") or ""), kind=str(args.get("kind") or "all"))
        return {"conversations": rows[:100]}
    if name == "search_messages":
        uname = str(args.get("username") or "").strip()
        lim = max(1, min(200, int(args.get("limit") or 50)))
        rows, _shards, _dups = chat_reader.read_messages(
            cdir,
            usernames=[uname] if uname else None,
            source_id=sid,
            query=str(args.get("query") or ""),
            limit=lim,
            newest_first=True,
            include_hash=False,
        )
        return {"count": len(rows), "messages": rows}
    if name == "get_stats":
        since, until, title = report_engine.period_bounds(str(args.get("scope") or "all"), str(args.get("value") or ""))
        rows, _shards, _dups = chat_reader.read_messages(
            cdir, source_id=sid, since=since, until=until, newest_first=False, include_hash=False
        )
        return report_engine.compute_report_stats(rows, title=title)
    raise ValueError(f"Unknown tool: {name}")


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
                "serverInfo": {"name": "wechat-desk-local", "version": "1.0.0"},
            },
        }
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}
    if method == "tools/call":
        params = msg.get("params") or {}
        try:
            payload = handle_tool(str(params.get("name") or ""), dict(params.get("arguments") or {}), root)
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
