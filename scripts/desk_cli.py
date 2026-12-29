#!/usr/bin/env python3
"""Unified JSON CLI for WeChat Desk multi-container discovery, key audit, and decryption."""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import sys
from typing import Any, Dict, List

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import keystore  # noqa: E402
import snapshot  # noqa: E402
import source_registry as sr  # noqa: E402
import sqlcipher_bridge  # noqa: E402


def _emit(payload: Dict[str, Any], exit_code: int = 0) -> int:
    print(json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True))
    return exit_code


def _load_sources(args: argparse.Namespace) -> List[sr.AccountSource]:
    bundles = args.bundle if args.bundle else None
    return sr.discover_sources(home=args.home, bundles=bundles)


def cmd_sources(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    sources = _load_sources(args)
    items = []
    for src in sources:
        audit = keystore.audit_source_keys(src, store_root)
        items.append({**src.to_dict(), "key_audit": audit})
    snapshot.append_log(args.log_file, "sources_scanned", count=len(items))
    return _emit({"ok": True, "count": len(items), "sources": items})


def cmd_running(args: argparse.Namespace) -> int:
    clients = [c.to_dict() for c in sr.discover_running_clients()]
    snapshot.append_log(args.log_file, "running_clients_scanned", count=len(clients))
    return _emit({"ok": True, "count": len(clients), "clients": clients})


def cmd_audit(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(
        sources,
        source_id=args.source_id,
        account_id=args.account_id,
        bundle_id=args.bundle_id,
    )
    audit = keystore.audit_source_keys(selected, store_root)
    snapshot.append_log(args.log_file, "source_audited", source_id=selected.source_id, status=audit["overall_status"])
    return _emit({"ok": True, "audit": audit})


def cmd_decrypt(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(
        sources,
        source_id=args.source_id,
        account_id=args.account_id,
        bundle_id=args.bundle_id,
    )
    meta = sqlcipher_bridge.decrypt_source_to_cache(
        selected,
        store_root,
        cache_root,
        library=args.library,
    )
    snapshot.append_log(
        args.log_file,
        "source_decrypted",
        source_id=selected.source_id,
        bundle_id=selected.bundle_id,
        shard_ok=meta["shard_ok"],
        shard_failed=meta["shard_failed"],
    )
    return _emit({"ok": True, "cache": meta})


def cmd_export(args: argparse.Namespace) -> int:
    sources = _load_sources(args)
    selected = sr.resolve_source(
        sources,
        source_id=args.source_id,
        account_id=args.account_id,
        bundle_id=args.bundle_id,
    )
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    cache_dir = keystore.cache_dir_for_source(cache_root, selected.source_id)
    if not (cache_dir / "contact.db").is_file() or not (cache_dir / "message_0.db").is_file():
        raise sr.DeskError(
            "DB_MISSING",
            f"来源 {selected.source_id} 尚未生成完整可读缓存（缺少 contact.db 或 message_0.db）。",
            {"source_id": selected.source_id, "cache_dir": str(cache_dir)},
        )
    manifest_path = args.manifest or args.output.with_suffix(args.output.suffix + ".manifest.json")
    report: Dict[str, Any] = {}
    label = args.label or f"{selected.bundle_id}:{selected.account_id}"
    count, duplicates = snapshot.export(
        cache_dir,
        label,
        args.output,
        match=args.group,
        since=args.since,
        until=args.until,
        contacts=args.contacts,
        report=report,
        source_id=selected.source_id,
        bundle_id=selected.bundle_id,
        manifest_path=manifest_path,
        log_path=args.log_file,
    )
    return _emit(
        {
            "ok": True,
            "source_id": selected.source_id,
            "bundle_id": selected.bundle_id,
            "exported_count": count,
            "duplicates_removed": duplicates,
            "earliest_time_iso": report.get("earliest"),
            "latest_time_iso": report.get("latest"),
            "output": str(args.output),
            "manifest": report.get("manifest_path"),
            "chain_head_sha256": report.get("chain_head_sha256"),
        }
    )


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--home", default=None, help="覆盖主目录（用于离线测试）")
    common.add_argument("--bundle", action="append", default=[], help="限定扫描的 Bundle ID，可重复")
    common.add_argument("--keystore-root", default=None, help="独立密钥库目录")
    common.add_argument("--cache-root", default=None, help="按 source_id 隔离的明文缓存目录")
    common.add_argument("--log-file", default=None, help="结构化 JSONL 诊断日志路径（不含正文/密钥）")

    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_src = sub.add_parser("sources", parents=[common], help="列出跨容器所有账号与逐库密钥就绪状态")
    p_src.set_defaults(func=cmd_sources)

    p_run = sub.add_parser("running", parents=[common], help="枚举所有运行中的微信客户端 PID 与 Bundle ID")
    p_run.set_defaults(func=cmd_running)

    p_aud = sub.add_parser("audit", parents=[common], help="检查单个账号来源的逐分库密钥就绪状态")
    p_aud.add_argument("--source-id", default=None)
    p_aud.add_argument("--account-id", default=None)
    p_aud.add_argument("--bundle-id", default=None)
    p_aud.set_defaults(func=cmd_audit)

    p_dec = sub.add_parser("decrypt", parents=[common], help="按独立密钥库将单个来源解密到隔离缓存")
    p_dec.add_argument("--source-id", default=None)
    p_dec.add_argument("--account-id", default=None)
    p_dec.add_argument("--bundle-id", default=None)
    p_dec.add_argument("--library", default=None, help="SQLCipher 动态库路径")
    p_dec.set_defaults(func=cmd_decrypt)

    p_exp = sub.add_parser("export", parents=[common], help="从隔离缓存导出 JSONL 与配套 manifest.json")
    p_exp.add_argument("--source-id", default=None)
    p_exp.add_argument("--account-id", default=None)
    p_exp.add_argument("--bundle-id", default=None)
    p_exp.add_argument("--output", type=Path, required=True)
    p_exp.add_argument("--manifest", type=Path, default=None)
    p_exp.add_argument("--label", default=None)
    p_exp.add_argument("--group", default="")
    p_exp.add_argument("--contacts", action="store_true")
    p_exp.add_argument("--since", type=dt.date.fromisoformat, default=None)
    p_exp.add_argument("--until", type=dt.date.fromisoformat, default=None)
    p_exp.set_defaults(func=cmd_export)
    return parser


def main() -> int:
    os.umask(0o077)
    parser = build_parser()
    args = parser.parse_args()
    try:
        return args.func(args)
    except sr.DeskError as exc:
        snapshot.append_log(args.log_file, "desk_error", code=exc.code, message=exc.message)
        return _emit({"ok": False, "error": exc.to_dict()}, exit_code=2)
    except Exception as exc:
        snapshot.append_log(args.log_file, "unexpected_error", error_type=type(exc).__name__, message=str(exc))
        return _emit({"ok": False, "error": {"code": "INTERNAL_ERROR", "message": str(exc), "detail": {}}}, exit_code=3)


if __name__ == "__main__":
    sys.exit(main())
