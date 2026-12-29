"""Unit & integration tests for WeChat Desk v0.6.0 modules.

Uses ONLY synthetic throw-away data. Never touches real WeChat containers,
real chat histories, keys, or `/Applications/WeChat*.app`.
"""
from __future__ import annotations

from contextlib import closing
import csv
import datetime as dt
import hashlib
import json
from pathlib import Path
import plistlib
import sqlite3
import tempfile
import unittest

import backup_merger
import client_tools
import keystore
import mcp_server
import report_engine
import source_registry as sr
import sqlcipher_bridge

OWNER = "wxid_owner_demo"
FRIEND = "wxid_friend_demo"
GROUP = "99999999@chatroom"
KEY_DEMO = "c3" * 32
TZ = dt.timezone(dt.timedelta(hours=8))


def _md5(text: str) -> str:
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def _make_plain_v4_dir(
    root: Path,
    *,
    layout: str = "flat",
    owner_nick: str = "演示号",
    owner_alias: str = "demo_alias",
    messages: list[tuple[str, str, int, int, str]] | None = None,
) -> Path:
    """Create a synthetic plaintext v4 DB directory in flat/nested/account_dir layout."""
    if layout == "flat":
        contact_dir = root
        msg_dir = root
    elif layout == "nested":
        contact_dir = root / "contact"
        msg_dir = root / "message"
    elif layout == "account_dir":
        contact_dir = root / "db_storage" / "contact"
        msg_dir = root / "db_storage" / "message"
    else:
        raise ValueError(layout)
    contact_dir.mkdir(parents=True, exist_ok=True)
    msg_dir.mkdir(parents=True, exist_ok=True)

    with closing(sqlite3.connect(contact_dir / "contact.db")) as conn:
        conn.execute("CREATE TABLE contact (username TEXT, nick_name TEXT, remark TEXT, alias TEXT)")
        conn.execute("INSERT INTO contact VALUES (?, ?, '', ?)", (OWNER, owner_nick, owner_alias))
        conn.execute("INSERT INTO contact VALUES (?, '小李', '李工', 'li_demo')", (FRIEND,))
        conn.execute("INSERT INTO contact VALUES (?, '研发交流群', '', '')", (GROUP,))
        conn.commit()

    rows = messages if messages is not None else [
        (FRIEND, "srv_1", 1736000000, 1, "周末去爬山吗，顺便聊聊项目进度"),
        (FRIEND, "srv_2", 1736000060, 2, "好的没问题，带上相机拍风景，project planning"),
        (GROUP, "srv_3", 1744000000, 2, f"{FRIEND}:\n大家明天上午十点评审设计稿设计稿"),
    ]
    with closing(sqlite3.connect(msg_dir / "message_0.db")) as conn:
        conn.execute("CREATE TABLE Name2Id (user_name TEXT)")
        conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (1, ?)", (OWNER,))
        conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (2, ?)", (FRIEND,))
        tables_created: set[str] = set()
        for idx, (peer, sid, ts, sender_rid, text) in enumerate(rows, 1):
            tbl = "Msg_" + _md5(peer)
            if tbl not in tables_created:
                conn.execute(
                    f'CREATE TABLE "{tbl}" (local_id INTEGER PRIMARY KEY, server_id TEXT, '
                    "local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, "
                    "message_content BLOB, WCDB_CT_message_content INTEGER, status INTEGER)"
                )
                tables_created.add(tbl)
            conn.execute(
                f'INSERT INTO "{tbl}" VALUES (?, ?, 1, ?, ?, ?, 0, 0)',
                (idx, sid, ts, sender_rid, text.encode("utf-8")),
            )
        conn.commit()
    return root


def _make_v3_dir(root: Path) -> Path:
    msg_dir = root / "Message"
    contact_dir = root / "Contact"
    msg_dir.mkdir(parents=True, exist_ok=True)
    contact_dir.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(contact_dir / "wccontact_new2.db")) as conn:
        conn.execute("CREATE TABLE WCContact (m_nsUsrName TEXT, nickname TEXT, m_nsRemark TEXT)")
        conn.execute("INSERT INTO WCContact VALUES (?, '小李', '李工')", (FRIEND,))
        conn.commit()
    tbl = "Chat_" + _md5(FRIEND)
    with closing(sqlite3.connect(msg_dir / "msg_0.db")) as conn:
        conn.execute(
            f'CREATE TABLE "{tbl}" (mesLocalID INTEGER, mesSvrID INTEGER, msgCreateTime INTEGER, '
            "messageType INTEGER, mesDes INTEGER, msgContent TEXT)"
        )
        # Duplicate of v4 srv_1
        conn.execute(f'INSERT INTO "{tbl}" VALUES (1, 1001, 1736000000, 1, 0, ?)', ("老电脑同步的同一条消息",))
        # Unique historical message from 2022
        conn.execute(f'INSERT INTO "{tbl}" VALUES (2, 1002, 1650000000, 1, 1, ?)', ("2022年的旧消息",))
        conn.commit()
    return root


def _make_fake_app(apps_dir: Path, name: str, bundle_id: str, version: str = "4.2.1") -> Path:
    app = apps_dir / name
    contents = app / "Contents"
    macos = contents / "MacOS"
    macos.mkdir(parents=True, exist_ok=True)
    exe = macos / "WeChatStub"
    exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    exe.chmod(0o755)
    plist = {
        "CFBundleExecutable": "WeChatStub",
        "CFBundleIdentifier": bundle_id,
        "CFBundleName": app.stem,
        "CFBundleDisplayName": app.stem,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": "270692",
        "CFBundlePackageType": "APPL",
    }
    with (contents / "Info.plist").open("wb") as fh:
        plistlib.dump(plist, fh)
    return app


class V06FeatureTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="wechat_desk_v06_")
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)

    def test_01_client_tools_slot_clone_signature_and_refusal(self) -> None:
        apps = self.root / "Apps"
        apps.mkdir()
        orig = _make_fake_app(apps, "WeChat.app", "com.tencent.xinWeChat")
        _make_fake_app(apps, "WeChat2.app", "com.tencent.xinWeChat2")

        slot = client_tools.next_clone_slot(apps)
        self.assertEqual(slot["app_name"], "WeChat3.app")
        self.assertEqual(slot["bundle_id"], "com.tencent.xinWeChat3")

        dest = Path(slot["dest_path"])
        cloned = client_tools.create_clone(orig, dest, slot["bundle_id"], "工作微信", sign=True)
        self.assertEqual(cloned["bundle_id"], "com.tencent.xinWeChat3")
        self.assertTrue(cloned["signed"])

        sig = client_tools.inspect_signature(dest)
        self.assertTrue(sig["signature_valid"])
        self.assertTrue(sig["is_adhoc"])
        self.assertEqual(sig["state"], "adhoc_ok")
        self.assertEqual(sig["bundle_id"], "com.tencent.xinWeChat3")

        # Resign succeeds on clone
        resigned = client_tools.resign_clone(dest)
        self.assertTrue(resigned["signature_valid"])

        # Refuse reusing official bundle id for clone
        with self.assertRaises(sr.DeskError) as ctx:
            client_tools.create_clone(orig, apps / "Bad.app", "com.tencent.xinWeChat", sign=False)
        self.assertEqual(ctx.exception.code, "INVALID_BUNDLE_ID")

        # Refuse non-WeChat bundle id on resign
        other = _make_fake_app(apps, "Other.app", "com.example.other")
        with self.assertRaises(sr.DeskError) as ctx2:
            client_tools.resign_clone(other)
        self.assertEqual(ctx2.exception.code, "INVALID_BUNDLE_ID")

        # Refuse re-signing official /Applications/WeChat.app if present
        if Path("/Applications/WeChat.app").is_dir():
            with self.assertRaises(sr.DeskError) as ctx3:
                client_tools.resign_clone(Path("/Applications/WeChat.app"))
            self.assertEqual(ctx3.exception.code, "REFUSE_ORIGINAL_APP")

    def test_02_report_engine_bounds_keywords_and_offline_html(self) -> None:
        since, until, label = report_engine.period_bounds("year", "2026")
        self.assertEqual((since, until), (dt.date(2026, 1, 1), dt.date(2026, 12, 31)))
        self.assertIn("2026", label)

        q_since, q_until, q_label = report_engine.period_bounds("quarter", "2025-Q2")
        self.assertEqual((q_since, q_until), (dt.date(2025, 4, 1), dt.date(2025, 6, 30)))
        self.assertIn("2", q_label)

        m_since, m_until, m_label = report_engine.period_bounds("multi_year", "2026-2024")
        self.assertEqual((m_since, m_until), (dt.date(2024, 1, 1), dt.date(2026, 12, 31)))
        self.assertIn("2024", m_label)

        a_since, a_until, _ = report_engine.period_bounds("all")
        self.assertIsNone(a_since)
        self.assertIsNone(a_until)

        with self.assertRaises(sr.DeskError):
            report_engine.period_bounds("decade", "2020s")

        kws = dict(report_engine.extract_keywords([
            "周末爬山真开心 周末爬山带相机",
            "周末爬山风景很好 SwiftUI Liquid Glass",
            "Liquid Glass 设计非常优雅",
            "<msg><appmsg><title>ignored</title></appmsg></msg>",
        ]))
        self.assertIn("周末爬山", kws)
        self.assertIn("liquid", kws)
        self.assertNotIn("appmsg", kws)

        cache = _make_plain_v4_dir(self.root / "cache_report")
        out_html = self.root / "reports" / "2025.html"
        summary = report_engine.generate_report(
            cache, out_html, scope="year", value="2025", owner_label="测试号 <script>"
        )
        self.assertEqual(summary["total_messages"], 3)
        html_doc = out_html.read_text(encoding="utf-8")
        self.assertIn("<svg viewBox=\"0 0 840 350\"", html_doc)
        self.assertNotIn("https://", html_doc)
        self.assertNotIn("http://", html_doc)
        self.assertNotIn("测试号 <script>", html_doc)
        self.assertIn("&lt;script&gt;", html_doc)

    def test_03_backup_merger_detection_dedup_and_conflicts(self) -> None:
        v4_flat = _make_plain_v4_dir(self.root / "b_flat", layout="flat")
        v4_nested = _make_plain_v4_dir(self.root / "b_nested", layout="nested")
        v4_acct = _make_plain_v4_dir(self.root / "b_acct", layout="account_dir")
        v3_dir = _make_v3_dir(self.root / "b_v3")

        jsonl_path = self.root / "export.jsonl"
        jsonl_rows = [
            # Exact duplicate of v3 srv 1001
            {
                "conversation": "李工",
                "username": FRIEND,
                "server_id": "1001",
                "timestamp_unix": 1736000000,
                "text": "老电脑同步的同一条消息",
                "is_self": False,
                "sender": "李工",
            },
            # Conflict with v4 srv_1 (same server_id & conversation, different text!)
            {
                "conversation": "李工",
                "username": FRIEND,
                "server_id": "srv_1",
                "timestamp_unix": 1736000000,
                "text": "内容冲突版本",
                "is_self": True,
                "sender": "我",
            },
            # Unique archive row
            {
                "conversation": "李工",
                "username": FRIEND,
                "server_id": "srv_archive_only",
                "timestamp_unix": 1740000000,
                "text": "仅在归档中的记录",
                "is_self": False,
                "sender": "李工",
            },
        ]
        jsonl_path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in jsonl_rows) + "\n", encoding="utf-8")

        csv_path = self.root / "export.csv"
        with csv_path.open("w", encoding="utf-8", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=["conversation", "server_id", "timestamp_unix", "text", "sender"])
            w.writeheader()
            w.writerow({
                "conversation": "李工",
                "server_id": "srv_csv_only",
                "timestamp_unix": 1741000000,
                "text": "来自 CSV 的消息",
                "sender": "李工",
            })

        json_path = self.root / "export.json"
        json_path.write_text("[]", encoding="utf-8")

        self.assertEqual(backup_merger.detect_backup(v4_flat)["format"], "v4_flat")
        self.assertEqual(backup_merger.detect_backup(v4_nested)["format"], "v4_nested")
        self.assertEqual(backup_merger.detect_backup(v4_acct)["format"], "v4_account_dir")
        self.assertEqual(backup_merger.detect_backup(v3_dir)["format"], "v3_plaintext")
        self.assertEqual(backup_merger.detect_backup(jsonl_path)["format"], "archive_jsonl")
        self.assertEqual(backup_merger.detect_backup(csv_path)["format"], "archive_csv")
        self.assertEqual(backup_merger.detect_backup(json_path)["format"], "archive_json")

        # Encrypted / non-plaintext v4 dir flagged as unreadable and refused during merge
        enc = self.root / "b_enc"
        enc.mkdir()
        (enc / "contact.db").write_bytes(b"\x99" * 4096)
        (enc / "message_0.db").write_bytes(b"\x88" * 4096)
        self.assertFalse(backup_merger.detect_backup(enc)["readable"])
        with self.assertRaises(sr.DeskError) as ctx:
            backup_merger.merge_backups([enc, jsonl_path], self.root / "out_bad")
        self.assertEqual(ctx.exception.code, "DB_NOT_PLAINTEXT")

        out_dir = self.root / "merged_out"
        res = backup_merger.merge_backups([v4_flat, v3_dir, jsonl_path, csv_path], out_dir, output_name="demo_merge")
        # 3 (v4) + 2 (v3) + 3 (jsonl) + 1 (csv) = 9 total scanned; 1 exact dup skipped; 1 conflict kept
        self.assertEqual(res["duplicates_removed"], 1)
        self.assertEqual(res["conflict_count"], 1)
        self.assertEqual(res["merged_count"], 8)
        manifest = json.loads(Path(res["manifest"]).read_text(encoding="utf-8"))
        self.assertEqual(manifest["schema"], "wechat-desk-merge/v1")
        self.assertEqual(manifest["summary"]["conflict_count"], 1)
        merged_lines = [json.loads(line) for line in Path(res["output"]).read_text(encoding="utf-8").splitlines()]
        self.assertTrue(any(r.get("conflict_duplicate") for r in merged_lines))

        # Refuse overwriting existing output
        with self.assertRaises(sr.DeskError) as ctx2:
            backup_merger.merge_backups([v4_flat, jsonl_path], out_dir, output_name="demo_merge")
        self.assertEqual(ctx2.exception.code, "OUTPUT_EXISTS")

    def test_04_mcp_server_readonly_jsonrpc(self) -> None:
        cache_root = self.root / "mcp_cache"
        sid = "abcdef0123456789"
        cdir = cache_root / sid
        _make_plain_v4_dir(cdir, layout="nested", owner_nick="MCP测试号")
        (cdir / "cache_meta.json").write_text(
            json.dumps({"source_id": sid, "bundle_id": "com.tencent.xinWeChat", "owner_nickname": "MCP测试号", "shard_ok": 1}),
            encoding="utf-8",
        )

        init = mcp_server.handle_rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize"}, cache_root)
        self.assertEqual(init["result"]["serverInfo"]["name"], "wechat-desk-local")
        self.assertIsNone(mcp_server.handle_rpc({"jsonrpc": "2.0", "method": "notifications/initialized"}, cache_root))

        tools = mcp_server.handle_rpc({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, cache_root)
        names = {t["name"] for t in tools["result"]["tools"]}
        self.assertEqual(names, {"list_accounts", "list_conversations", "search_messages", "get_stats"})

        accts_resp = mcp_server.handle_rpc(
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "list_accounts", "arguments": {}}},
            cache_root,
        )
        accts = json.loads(accts_resp["result"]["content"][0]["text"])
        self.assertEqual(accts["accounts"][0]["owner_nickname"], "MCP测试号")

        convs_resp = mcp_server.handle_rpc(
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "list_conversations", "arguments": {"source_id": sid}}},
            cache_root,
        )
        convs = json.loads(convs_resp["result"]["content"][0]["text"])
        self.assertGreaterEqual(len(convs["conversations"]), 2)

        msgs_resp = mcp_server.handle_rpc(
            {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "search_messages", "arguments": {"source_id": sid, "query": "爬山"}}},
            cache_root,
        )
        msgs = json.loads(msgs_resp["result"]["content"][0]["text"])
        self.assertEqual(msgs["count"], 1)

        stats_resp = mcp_server.handle_rpc(
            {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "get_stats", "arguments": {"source_id": sid, "scope": "all"}}},
            cache_root,
        )
        stats = json.loads(stats_resp["result"]["content"][0]["text"])
        self.assertEqual(stats["total_messages"], 3)

        bad_resp = mcp_server.handle_rpc(
            {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "search_messages", "arguments": {"source_id": "nonexistent00000"}}},
            cache_root,
        )
        self.assertTrue(bad_resp["result"].get("isError"))

    def test_05_real_sqlcipher_incremental_skip_and_owner_profile(self) -> None:
        import ctypes
        try:
            lib_path = sqlcipher_bridge.find_sqlcipher_library()
        except sr.DeskError:
            self.skipTest("libsqlcipher not available on this host")

        cipher = sqlcipher_bridge.SqlCipherLib(lib_path)
        home = self.root / "home"
        acct_dir = home / "Library" / "Containers" / "com.tencent.xinWeChat" / "Data" / "Documents" / "xwechat_files" / f"{OWNER}_abc1"
        msg_dir = acct_dir / "db_storage" / "message"
        contact_dir = acct_dir / "db_storage" / "contact"
        msg_dir.mkdir(parents=True, exist_ok=True)
        contact_dir.mkdir(parents=True, exist_ok=True)

        c_path = contact_dir / "contact.db"
        db = ctypes.c_void_p()
        assert cipher.open_v2(str(c_path).encode("utf-8"), ctypes.byref(db), 6, None) == 0
        try:
            assert cipher._exec(db, f'PRAGMA key = "x\'{KEY_DEMO}\'"') == 0
            for stmt in sqlcipher_bridge.SQLCIPHER_PRAGMAS["v4"]:
                assert cipher._exec(db, stmt) == 0
            assert cipher._exec(
                db,
                "CREATE TABLE contact (username TEXT, nick_name TEXT, remark TEXT, alias TEXT); "
                f"INSERT INTO contact VALUES ('{OWNER}', '我的昵称', '', 'my_alias'); "
                f"INSERT INTO contact VALUES ('{FRIEND}', '好友A', '', '');",
            ) == 0
        finally:
            cipher.close(db)

        m_path = msg_dir / "message_0.db"
        tbl = "Msg_" + _md5(FRIEND)
        mdb = ctypes.c_void_p()
        assert cipher.open_v2(str(m_path).encode("utf-8"), ctypes.byref(mdb), 6, None) == 0
        try:
            assert cipher._exec(mdb, f'PRAGMA key = "x\'{KEY_DEMO}\'"') == 0
            for stmt in sqlcipher_bridge.SQLCIPHER_PRAGMAS["v4"]:
                assert cipher._exec(mdb, stmt) == 0
            assert cipher._exec(mdb, "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;") == 0
            assert cipher._exec(
                mdb,
                "CREATE TABLE Name2Id (user_name TEXT); "
                f"INSERT INTO Name2Id (rowid, user_name) VALUES (1, '{OWNER}'), (2, '{FRIEND}'); "
                f'CREATE TABLE "{tbl}" (local_id INTEGER PRIMARY KEY, server_id TEXT, '
                "local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, "
                "message_content TEXT, WCDB_CT_message_content INTEGER, status INTEGER); "
                f"INSERT INTO \"{tbl}\" VALUES (1, 's1', 1, 1736000000, 2, 'hello', 0, 0);",
            ) == 0
            assert cipher._exec(mdb, "PRAGMA wal_checkpoint(TRUNCATE);") == 0

            src = sr.discover_sources(home=home)[0]
            store_root = self.root / "keys"
            cache_root = self.root / "cache"
            smap = {d.salt_hex: KEY_DEMO for d in src.all_db_files if d.salt_hex}
            keystore.save_source_keys(store_root, src, smap)

            # First run decrypts both DBs and resolves owner nickname/alias
            first = sqlcipher_bridge.decrypt_source_to_cache(
                src, store_root, cache_root, library=lib_path, include_hash=False
            )
            self.assertEqual(first["shard_ok"], 1)
            self.assertEqual(first.get("owner_nickname"), "我的昵称")
            self.assertEqual(first.get("owner_alias"), "my_alias")
            self.assertEqual(first.get("owner_wxid"), OWNER)

            # Second run hits incremental skip (cached_unchanged)
            second = sqlcipher_bridge.decrypt_source_to_cache(
                src, store_root, cache_root, library=lib_path, include_hash=False
            )
            msg_entry = next(d for d in second["files"] if d["name"] == "message_0.db")
            self.assertEqual(msg_entry["status"], "cached_unchanged")

            # New WAL commit invalidates incremental cache and gets picked up
            assert cipher._exec(
                mdb,
                f"INSERT INTO \"{tbl}\" VALUES (2, 's2', 1, 1736000100, 2, 'wal_update', 0, 0);",
            ) == 0
            third = sqlcipher_bridge.decrypt_source_to_cache(
                src, store_root, cache_root, library=lib_path, include_hash=False, allow_wal_snapshot=True
            )
            msg_entry3 = next(d for d in third["files"] if d["name"] == "message_0.db")
            self.assertNotEqual(msg_entry3["status"], "cached_unchanged")
            self.assertEqual(msg_entry3["row_count"], 2)
        finally:
            cipher.close(mdb)


if __name__ == "__main__":
    unittest.main()
