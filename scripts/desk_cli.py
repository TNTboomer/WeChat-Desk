#!/usr/bin/env python3
"""Unified JSON CLI for WeChat Desk 2.0.0 — discovery, APFS capture/cleanup,
SQLCipher vault, reports, smart merge, clone tools, doctor (--anon), and MCP 2.0.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import sys
from typing import Any, Dict, List, Optional

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import backup_merger  # noqa: E402
import chat_reader  # noqa: E402
import client_tools  # noqa: E402
import key_setup  # noqa: E402
import keystore  # noqa: E402
import report_engine  # noqa: E402
import snapshot  # noqa: E402
import source_registry as sr  # noqa: E402
import sqlcipher_bridge  # noqa: E402


def _emit(payload: Dict[str, Any], exit_code: int = 0) -> int:
    print(json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True))
    return exit_code


def _load_sources(args: argparse.Namespace) -> List[sr.AccountSource]:
    bundles = args.bundle if args.bundle else None
    return sr.discover_sources(home=args.home, bundles=bundles)


def _cache_summary(cache_root: Path, source_id: str) -> Dict[str, Any]:
    cdir = keystore.cache_dir_for_source(cache_root, source_id)
    meta_file = cdir / "cache_meta.json"
    ready = (cdir / "contact.db").is_file() and (cdir / "message_0.db").is_file()
    summary: Dict[str, Any] = {
        "cache_dir": str(cdir),
        "ready": ready,
        "shard_ok": 0,
        "shard_failed": 0,
        "latest_time_iso": None,
        "owner_nickname": "",
        "owner_alias": "",
    }
    if meta_file.is_file():
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
            summary["shard_ok"] = int(meta.get("shard_ok") or 0)
            summary["shard_failed"] = int(meta.get("shard_failed") or 0)
            summary["owner_nickname"] = str(meta.get("owner_nickname") or "")
            summary["owner_alias"] = str(meta.get("owner_alias") or "")
            max_unix: Optional[int] = None
            for f in meta.get("files") or []:
                ts = f.get("max_time_unix")
                if isinstance(ts, int):
                    max_unix = ts if max_unix is None else max(max_unix, ts)
            if max_unix is not None:
                summary["latest_time_iso"] = dt.datetime.fromtimestamp(max_unix, chat_reader.TZ).isoformat()
        except (OSError, ValueError):
            pass
    return summary


def cmd_env(args: argparse.Namespace) -> int:
    return _emit({"ok": True, "env": key_setup.check_environment()})


def cmd_doctor(args: argparse.Namespace) -> int:
    """Friendly structured environment & clone health report (supports `--anon` for GitHub Issues)."""
    env = key_setup.check_environment()
    apps_dir = Path("/Applications")
    clones = []
    if apps_dir.is_dir():
        for app in sorted(apps_dir.glob("WeChat*.app")):
            try:
                info = client_tools.inspect_signature(app)
                if args.anon:
                    info = {
                        "bundle_id": info["bundle_id"],
                        "version": info["version"],
                        "build": info["build"],
                        "is_original": info["is_original"],
                        "state": info["state"],
                        "signature_valid": info["signature_valid"],
                    }
                clones.append(info)
            except sr.DeskError:
                continue
    return _emit({"ok": True, "version": "2.0.0", "anon": bool(args.anon), "env": env, "clients": clones})


def cmd_cleanup_temp(args: argparse.Namespace) -> int:
    """Remove leftover temporary readable WeChat clones and report bytes freed."""
    root = Path(args.readable_root) if args.readable_root else None
    freed = key_setup.cleanup_readable_clients(readable_root=root)
    return _emit({"ok": True, "freed_bytes": freed, "freed_mb": round(freed / (1024 * 1024), 2)})


def cmd_sources(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    sources = _load_sources(args)
    items = []
    for src in sources:
        audit = keystore.audit_source_keys(src, store_root)
        items.append({**src.to_dict(), "key_audit": audit, "cache": _cache_summary(cache_root, src.source_id)})
    snapshot.append_log(args.log_file, "sources_scanned", count=len(items))
    return _emit({"ok": True, "count": len(items), "sources": items, "env": key_setup.check_environment()})


def cmd_running(args: argparse.Namespace) -> int:
    clients = [c.to_dict() for c in sr.discover_running_clients()]
    snapshot.append_log(args.log_file, "running_clients_scanned", count=len(clients))
    return _emit({"ok": True, "count": len(clients), "clients": clients})


def cmd_audit(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)
    audit = keystore.audit_source_keys(selected, store_root)
    snapshot.append_log(args.log_file, "source_audited", source_id=selected.source_id, status=audit["overall_status"])
    return _emit({"ok": True, "audit": audit})


def cmd_capture_key(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    readable_root = Path(args.readable_root) if args.readable_root else None
    progress_lines: List[str] = []

    def log_cb(msg: str) -> None:
        progress_lines.append(msg)
        snapshot.append_log(args.log_file, "key_capture_progress", bundle_id=args.bundle_id, message=msg)

    result = key_setup.capture_keys_for_bundle(
        args.bundle_id,
        Path(args.app_path),
        home=Path(args.home) if args.home else None,
        store_root=store_root,
        readable_root=readable_root,
        library=args.library,
        timeout=args.timeout,
        progress=log_cb,
    )
    snapshot.append_log(args.log_file, "key_captured", bundle_id=args.bundle_id, accounts=len(result["accounts"]))
    return _emit({"ok": True, **result, "progress": progress_lines})


def cmd_import_key(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)
    if args.passphrase_hex:
        res = key_setup.import_passphrase_for_source(selected, args.passphrase_hex, store_root, library=args.library)
    elif args.keys_json:
        res = key_setup.import_keys_json_for_source(selected, Path(args.keys_json), store_root, library=args.library)
    else:
        raise sr.DeskError("KEY_INVALID_FORMAT", "请提供 --passphrase-hex 或 --keys-json。")
    snapshot.append_log(args.log_file, "key_imported", source_id=selected.source_id, verified=res.get("verified_count", 0))
    return _emit({"ok": True, "result": res})


def cmd_decrypt(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)
    meta = sqlcipher_bridge.decrypt_source_to_cache(
        selected,
        store_root,
        cache_root,
        library=args.library,
        allow_wal_snapshot=not args.reject_wal,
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


def cmd_unlock(args: argparse.Namespace) -> int:
    """True one-click flow: decrypt immediately if keys work; otherwise capture & decrypt."""
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)

    try:
        meta = sqlcipher_bridge.decrypt_source_to_cache(
            selected, store_root, cache_root, library=args.library, allow_wal_snapshot=True
        )
        snapshot.append_log(args.log_file, "unlock_reused_key", source_id=selected.source_id, shard_ok=meta["shard_ok"])
        return _emit({"ok": True, "captured": False, "cache": meta})
    except sr.DeskError as exc:
        if exc.code not in ("KEY_MISSING", "KEY_WRONG", "KEY_SCOPE_MISMATCH"):
            raise
        if not args.app_path:
            raise sr.DeskError(
                "KEY_REQUIRED",
                "尚未获取此账号的访问密钥，请点击「一键解密」并允许重启对应微信以完成授权。",
                {"source_id": selected.source_id, "bundle_id": selected.bundle_id, "underlying_code": exc.code},
            ) from exc

    cap_logs: List[str] = []

    def log_cb(msg: str) -> None:
        cap_logs.append(msg)
        snapshot.append_log(args.log_file, "key_capture_progress", bundle_id=selected.bundle_id, message=msg)

    key_setup.capture_keys_for_bundle(
        selected.bundle_id,
        Path(args.app_path),
        home=Path(args.home) if args.home else None,
        store_root=store_root,
        readable_root=Path(args.readable_root) if args.readable_root else None,
        library=args.library,
        timeout=args.timeout,
        progress=log_cb,
    )
    meta = sqlcipher_bridge.decrypt_source_to_cache(
        selected, store_root, cache_root, library=args.library, allow_wal_snapshot=True
    )
    snapshot.append_log(args.log_file, "unlock_captured_and_decrypted", source_id=selected.source_id, shard_ok=meta["shard_ok"])
    return _emit({"ok": True, "captured": True, "cache": meta, "progress": cap_logs})


def cmd_decrypt_all(args: argparse.Namespace) -> int:
    store_root = Path(args.keystore_root) if args.keystore_root else keystore.default_keystore_root()
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    sources = _load_sources(args)
    results = []
    for src in sources:
        try:
            meta = sqlcipher_bridge.decrypt_source_to_cache(src, store_root, cache_root, library=args.library)
            results.append({"source_id": src.source_id, "bundle_id": src.bundle_id, "account_id": src.account_id, "ok": True, "shard_ok": meta["shard_ok"], "cache_dir": meta["cache_dir"]})
        except sr.DeskError as exc:
            results.append({"source_id": src.source_id, "bundle_id": src.bundle_id, "account_id": src.account_id, "ok": False, "error": exc.to_dict()})
    succeeded = sum(1 for r in results if r["ok"])
    snapshot.append_log(args.log_file, "decrypt_all_completed", total=len(results), succeeded=succeeded)
    return _emit({"ok": True, "total": len(results), "succeeded": succeeded, "results": results})


def _resolve_cache_target(args: argparse.Namespace) -> Dict[str, str]:
    cache_root = Path(args.cache_root) if args.cache_root else keystore.default_cache_root()
    if args.cache_dir:
        return {"cache_dir": str(Path(args.cache_dir)), "source_id": args.source_id or "", "bundle_id": args.bundle_id or "", "account_id": args.account_id or ""}
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)
    cdir = keystore.cache_dir_for_source(cache_root, selected.source_id)
    return {"cache_dir": str(cdir), "source_id": selected.source_id, "bundle_id": selected.bundle_id, "account_id": selected.account_id}


def cmd_conversations(args: argparse.Namespace) -> int:
    target = _resolve_cache_target(args)
    rows = chat_reader.list_conversations(Path(target["cache_dir"]), query=args.query, kind=args.kind)
    return _emit({"ok": True, **target, "count": len(rows), "conversations": rows})


def cmd_messages(args: argparse.Namespace) -> int:
    target = _resolve_cache_target(args)
    usernames = [args.username] if args.username else None
    rows, _shards, duplicates = chat_reader.read_messages(
        Path(target["cache_dir"]),
        usernames=usernames,
        source_id=target["source_id"],
        bundle_id=target["bundle_id"],
        account_id=target["account_id"],
        query=args.query,
        since=args.since,
        until=args.until,
        text_only=args.text_only,
        limit=args.limit,
        newest_first=args.newest_first,
    )
    return _emit({"ok": True, **target, "count": len(rows), "duplicates_removed": duplicates, "messages": rows})


def cmd_export_multi(args: argparse.Namespace) -> int:
    target = _resolve_cache_target(args)
    formats = [f for f in args.formats.split(",") if f.strip()]
    usernames = args.username if args.username else None
    result = chat_reader.export_multi(
        Path(target["cache_dir"]),
        Path(args.output_dir),
        formats,
        source_id=target["source_id"],
        bundle_id=target["bundle_id"],
        account_id=target["account_id"],
        usernames=usernames,
        query=args.query,
        since=args.since,
        until=args.until,
        text_only=args.text_only,
        base_name=args.name,
    )
    snapshot.append_log(
        args.log_file,
        "export_multi_completed",
        source_id=target["source_id"],
        formats=",".join(formats),
        exported_count=result["exported_count"],
        latest_time_iso=result["latest_time_iso"],
    )
    return _emit({"ok": True, **target, **result})


def cmd_report(args: argparse.Namespace) -> int:
    target = _resolve_cache_target(args)
    res = report_engine.generate_report(
        Path(target["cache_dir"]),
        Path(args.output),
        scope=args.scope,
        value=args.value or "",
        owner_label=args.owner_label or target["account_id"],
        source_id=target["source_id"],
        bundle_id=target["bundle_id"],
        account_id=target["account_id"],
    )
    snapshot.append_log(args.log_file, "report_generated", scope=args.scope, total_messages=res["total_messages"])
    return _emit({"ok": True, **res})


def cmd_detect_backup(args: argparse.Namespace) -> int:
    items = [backup_merger.detect_backup(Path(p)) for p in args.paths]
    return _emit({"ok": True, "backups": items})


def cmd_merge_backups(args: argparse.Namespace) -> int:
    res = backup_merger.merge_backups(
        [Path(p) for p in args.paths],
        Path(args.output_dir),
        output_name=args.name,
    )
    snapshot.append_log(
        args.log_file,
        "backups_merged",
        source_count=res["source_count"],
        merged_count=res["merged_count"],
        conflict_count=res["conflict_count"],
    )
    return _emit({"ok": True, **res})


def cmd_client_slot(args: argparse.Namespace) -> int:
    return _emit({"ok": True, **client_tools.next_clone_slot(Path(args.apps_dir))})


def cmd_client_clone(args: argparse.Namespace) -> int:
    res = client_tools.create_clone(
        Path(args.source_app),
        Path(args.dest_app),
        args.bundle_id,
        display_name=args.display_name,
        sign=not args.no_sign,
    )
    snapshot.append_log(args.log_file, "client_cloned", bundle_id=args.bundle_id)
    return _emit({"ok": True, **res})


def cmd_client_resign(args: argparse.Namespace) -> int:
    res = client_tools.resign_clone(Path(args.app_path), allow_original=args.allow_original)
    snapshot.append_log(args.log_file, "client_resigned", bundle_id=res["bundle_id"], valid=res["signature_valid"])
    return _emit({"ok": True, **res})


def cmd_client_signature(args: argparse.Namespace) -> int:
    res = client_tools.inspect_signature(Path(args.app_path))
    return _emit({"ok": True, **res})


def cmd_export(args: argparse.Namespace) -> int:
    sources = _load_sources(args)
    selected = sr.resolve_source(sources, source_id=args.source_id, account_id=args.account_id, bundle_id=args.bundle_id)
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
    common.add_argument("--home", default=None)
    common.add_argument("--bundle", action="append", default=[])
    common.add_argument("--keystore-root", default=None)
    common.add_argument("--cache-root", default=None)
    common.add_argument("--log-file", default=None)

    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("env", parents=[common]).set_defaults(func=cmd_env)
    p_doc = sub.add_parser("doctor", parents=[common])
    p_doc.add_argument("--anon", action="store_true", help="Strip local paths for anonymous GitHub issue reports.")
    p_doc.set_defaults(func=cmd_doctor)

    p_clean = sub.add_parser("cleanup-temp", parents=[common])
    p_clean.add_argument("--readable-root", default=None)
    p_clean.set_defaults(func=cmd_cleanup_temp)
    sub.add_parser("sources", parents=[common]).set_defaults(func=cmd_sources)
    sub.add_parser("running", parents=[common]).set_defaults(func=cmd_running)

    p_aud = sub.add_parser("audit", parents=[common])
    p_aud.add_argument("--source-id", default=None)
    p_aud.add_argument("--account-id", default=None)
    p_aud.add_argument("--bundle-id", default=None)
    p_aud.set_defaults(func=cmd_audit)

    p_cap = sub.add_parser("capture-key", parents=[common])
    p_cap.add_argument("--bundle-id", required=True)
    p_cap.add_argument("--app-path", required=True)
    p_cap.add_argument("--readable-root", default=None)
    p_cap.add_argument("--library", default=None)
    p_cap.add_argument("--timeout", type=int, default=180)
    p_cap.set_defaults(func=cmd_capture_key)

    p_imp = sub.add_parser("import-key", parents=[common])
    p_imp.add_argument("--source-id", default=None)
    p_imp.add_argument("--account-id", default=None)
    p_imp.add_argument("--bundle-id", default=None)
    p_imp.add_argument("--passphrase-hex", default=None)
    p_imp.add_argument("--keys-json", default=None)
    p_imp.add_argument("--library", default=None)
    p_imp.set_defaults(func=cmd_import_key)

    p_dec = sub.add_parser("decrypt", parents=[common])
    p_dec.add_argument("--source-id", default=None)
    p_dec.add_argument("--account-id", default=None)
    p_dec.add_argument("--bundle-id", default=None)
    p_dec.add_argument("--library", default=None)
    p_dec.add_argument("--reject-wal", action="store_true")
    p_dec.set_defaults(func=cmd_decrypt)

    p_unl = sub.add_parser("unlock", parents=[common])
    p_unl.add_argument("--source-id", default=None)
    p_unl.add_argument("--account-id", default=None)
    p_unl.add_argument("--bundle-id", default=None)
    p_unl.add_argument("--app-path", default=None)
    p_unl.add_argument("--readable-root", default=None)
    p_unl.add_argument("--library", default=None)
    p_unl.add_argument("--timeout", type=int, default=180)
    p_unl.set_defaults(func=cmd_unlock)

    p_dall = sub.add_parser("decrypt-all", parents=[common])
    p_dall.add_argument("--library", default=None)
    p_dall.set_defaults(func=cmd_decrypt_all)

    p_conv = sub.add_parser("conversations", parents=[common])
    p_conv.add_argument("--source-id", default=None)
    p_conv.add_argument("--account-id", default=None)
    p_conv.add_argument("--bundle-id", default=None)
    p_conv.add_argument("--cache-dir", default=None)
    p_conv.add_argument("--query", default="")
    p_conv.add_argument("--kind", default="all")
    p_conv.set_defaults(func=cmd_conversations)

    p_msg = sub.add_parser("messages", parents=[common])
    p_msg.add_argument("--source-id", default=None)
    p_msg.add_argument("--account-id", default=None)
    p_msg.add_argument("--bundle-id", default=None)
    p_msg.add_argument("--cache-dir", default=None)
    p_msg.add_argument("--username", default=None)
    p_msg.add_argument("--query", default="")
    p_msg.add_argument("--since", type=dt.date.fromisoformat, default=None)
    p_msg.add_argument("--until", type=dt.date.fromisoformat, default=None)
    p_msg.add_argument("--text-only", action="store_true")
    p_msg.add_argument("--limit", type=int, default=200)
    p_msg.add_argument("--newest-first", action="store_true")
    p_msg.set_defaults(func=cmd_messages)

    p_em = sub.add_parser("export-multi", parents=[common])
    p_em.add_argument("--source-id", default=None)
    p_em.add_argument("--account-id", default=None)
    p_em.add_argument("--bundle-id", default=None)
    p_em.add_argument("--cache-dir", default=None)
    p_em.add_argument("--username", action="append", default=[])
    p_em.add_argument("--query", default="")
    p_em.add_argument("--since", type=dt.date.fromisoformat, default=None)
    p_em.add_argument("--until", type=dt.date.fromisoformat, default=None)
    p_em.add_argument("--text-only", action="store_true")
    p_em.add_argument("--formats", default="jsonl,csv,txt,html")
    p_em.add_argument("--output-dir", required=True)
    p_em.add_argument("--name", default=None)
    p_em.set_defaults(func=cmd_export_multi)

    p_rep = sub.add_parser("report", parents=[common])
    p_rep.add_argument("--source-id", default=None)
    p_rep.add_argument("--account-id", default=None)
    p_rep.add_argument("--bundle-id", default=None)
    p_rep.add_argument("--cache-dir", default=None)
    p_rep.add_argument("--scope", choices=["year", "quarter", "multi_year", "all"], default="year")
    p_rep.add_argument("--value", default="")
    p_rep.add_argument("--owner-label", default="")
    p_rep.add_argument("--output", required=True)
    p_rep.set_defaults(func=cmd_report)

    p_det = sub.add_parser("detect-backup", parents=[common])
    p_det.add_argument("paths", nargs="+")
    p_det.set_defaults(func=cmd_detect_backup)

    p_mrg = sub.add_parser("merge-backups", parents=[common])
    p_mrg.add_argument("--output-dir", required=True)
    p_mrg.add_argument("--name", default="merged")
    p_mrg.add_argument("paths", nargs="+")
    p_mrg.set_defaults(func=cmd_merge_backups)

    p_slot = sub.add_parser("client-slot", parents=[common])
    p_slot.add_argument("--apps-dir", default="/Applications")
    p_slot.set_defaults(func=cmd_client_slot)

    p_cln = sub.add_parser("client-clone", parents=[common])
    p_cln.add_argument("--source-app", required=True)
    p_cln.add_argument("--dest-app", required=True)
    p_cln.add_argument("--bundle-id", required=True)
    p_cln.add_argument("--display-name", default=None)
    p_cln.add_argument("--no-sign", action="store_true")
    p_cln.set_defaults(func=cmd_client_clone)

    p_rsg = sub.add_parser("client-resign", parents=[common])
    p_rsg.add_argument("--app-path", required=True)
    p_rsg.add_argument("--allow-original", action="store_true")
    p_rsg.set_defaults(func=cmd_client_resign)

    p_sig = sub.add_parser("client-signature", parents=[common])
    p_sig.add_argument("--app-path", required=True)
    p_sig.set_defaults(func=cmd_client_signature)

    p_exp = sub.add_parser("export", parents=[common])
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
