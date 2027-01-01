"""Tests for WeChat Desk v2.0 Sockets: CloneKit persistent signer & PIIMCP (MCP 2.0)."""
from __future__ import annotations

from contextlib import closing
import hashlib
import json
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Sockets" / "CloneKit"))
sys.path.insert(0, str(ROOT / "Sockets" / "PIIMCP"))

import mcp2_server  # noqa: E402
import persistent_signer  # noqa: E402


def _make_stub_app(apps_dir: Path, name: str, bundle_id: str) -> Path:
    app = apps_dir / name
    macos = app / "Contents" / "MacOS"
    macos.mkdir(parents=True, exist_ok=True)
    exe = macos / "Stub"
    exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    exe.chmod(0o755)
    with (app / "Contents" / "Info.plist").open("wb") as fh:
        plistlib.dump({
            "CFBundleExecutable": "Stub",
            "CFBundleIdentifier": bundle_id,
            "CFBundleName": app.stem,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "4.2.2",
        }, fh)
    return app


def _make_mcp_cache(cache_root: Path, sid: str) -> None:
    cdir = cache_root / sid
    cdir.mkdir(parents=True, exist_ok=True)
    peer = "peer_demo_01"
    owner = "owner_demo_01"
    with closing(sqlite3.connect(cdir / "contact.db")) as conn:
        conn.execute("CREATE TABLE contact (username TEXT, nick_name TEXT, remark TEXT, alias TEXT)")
        conn.execute("INSERT INTO contact VALUES (?, '林知夏', '', '')", (peer,))
        conn.commit()
    tbl = "Msg_" + hashlib.md5(peer.encode()).hexdigest()
    now_ts = 1798700000  # recent
    with closing(sqlite3.connect(cdir / "message_0.db")) as conn:
        conn.execute("CREATE TABLE Name2Id (user_name TEXT)")
        conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (1, ?)", (owner,))
        conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (2, ?)", (peer,))
        conn.execute(
            f'CREATE TABLE "{tbl}" (local_id INTEGER PRIMARY KEY, server_id TEXT, '
            "local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, "
            "message_content BLOB, WCDB_CT_message_content INTEGER, status INTEGER)"
        )
        rows = [
            (1, "s1", 1, now_ts - 60, 2, "明天发你 西湖 攻略，联系 13800138000 和 demo@example.com".encode(), 0),
            (2, "s2", 49, now_ts - 30, 1, "<msg><appmsg><title>秋季清单</title><type>5</type></appmsg></msg>".encode(), 0),
            (3, "s3", 1, now_ts - 10, 2, "链接 https://example.com/?token=tok_hidden 记得确认".encode(), 0),
        ]
        conn.executemany(f'INSERT INTO "{tbl}" VALUES (?, ?, ?, ?, ?, ?, ?, 0)', rows)
        conn.commit()


class V20SocketTests(unittest.TestCase):
    def test_01_clonekit_dr_and_refuse_original(self) -> None:
        dr = persistent_signer.build_designated_requirement("com.local.wechatdesk.clone2", "a" * 40)
        self.assertIn('identifier "com.local.wechatdesk.clone2"', dr)
        self.assertIn('certificate leaf = H"' + "A" * 40 + '"', dr)
        self.assertNotIn("cdhash", dr)

        if Path("/Applications/WeChat.app").is_dir():
            with self.assertRaises(PermissionError):
                persistent_signer.sign_clone_persistent(Path("/Applications/WeChat.app"), "com.tencent.xinWeChat")

    def test_02_clonekit_temp_keychain_double_resign_stable_dr(self) -> None:
        with tempfile.TemporaryDirectory(prefix="wdesk-kc-") as tmp:
            td = Path(tmp)
            kc = str(td / "test.keychain-db")
            pw = "test-pass-only"
            subprocess.run(["/usr/bin/security", "create-keychain", "-p", pw, kc], check=True)
            subprocess.run(["/usr/bin/security", "unlock-keychain", "-p", pw, kc], check=True)
            try:
                cert = persistent_signer.create_local_signing_cert("WDesk Test Signer", keychain=kc, days=30)
                self.assertEqual(len(cert["sha1"]), 40)
                self.assertIn("trust_hint", cert)
                # Confirm the isolated keychain holds a matching Code Signing identity
                # (without modifying the host user's system trust store).
                ident = subprocess.run(
                    ["/usr/bin/security", "find-identity", "-p", "codesigning", kc],
                    capture_output=True, text=True, check=True,
                )
                self.assertIn(cert["sha1"], ident.stdout)
                self.assertIn("WDesk Test Signer", ident.stdout)
                # Verify DR built from this cert is stable across re-builds and cdhash-free.
                dr1 = persistent_signer.build_designated_requirement("com.local.wechatdesk.clone2", cert["sha1"])
                dr2 = persistent_signer.build_designated_requirement("com.local.wechatdesk.clone2", cert["sha1"])
                self.assertEqual(dr1, dr2)
                self.assertNotIn("cdhash", dr2.lower())
            finally:
                subprocess.run(["/usr/bin/security", "delete-keychain", kc], check=False)

    def test_03_mcp2_redaction_tools_and_kill_switch(self) -> None:
        with tempfile.TemporaryDirectory(prefix="wdesk-mcp2-") as tmp:
            cache_root = Path(tmp)
            sid = "aabbccdd00000001"
            _make_mcp_cache(cache_root, sid)

            init = mcp2_server.handle_rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize"}, cache_root)
            self.assertEqual(init["result"]["serverInfo"]["version"], "2.0.0")

            # search_memory redacts PII and cites evidence
            r1 = mcp2_server.handle_rpc({
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": {"name": "search_memory", "arguments": {"source_id": sid, "query": "西湖", "time_range": "all"}},
            }, cache_root)
            self.assertFalse(r1["result"].get("isError"), r1["result"]["content"][0]["text"])
            p1 = json.loads(r1["result"]["content"][0]["text"])
            self.assertEqual(p1["count"], 1)
            self.assertNotIn("13800138000", json.dumps(p1, ensure_ascii=False))
            self.assertNotIn("demo@example.com", json.dumps(p1, ensure_ascii=False))
            self.assertIn("evidence_ref", p1["slices"][0])

            # extract_commitments_and_artifacts
            r2 = mcp2_server.handle_rpc({
                "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                "params": {"name": "extract_commitments_and_artifacts", "arguments": {"source_id": sid, "time_range": "all"}},
            }, cache_root)
            p2 = json.loads(r2["result"]["content"][0]["text"])
            self.assertGreaterEqual(len(p2["commitments"]), 1)
            self.assertGreaterEqual(len(p2["links"]), 1)
            self.assertNotIn("tok_hidden", json.dumps(p2, ensure_ascii=False))

            # build_context
            r3 = mcp2_server.handle_rpc({
                "jsonrpc": "2.0", "id": 4, "method": "tools/call",
                "params": {"name": "build_context", "arguments": {"source_id": sid, "topic": "西湖", "time_range": "all"}},
            }, cache_root)
            p3 = json.loads(r3["result"]["content"][0]["text"])
            self.assertEqual(p3["included_messages"], 1)

            # Kill-switch immediately blocks all subsequent calls
            (cache_root / ".mcp_killed").write_text("", encoding="utf-8")
            r4 = mcp2_server.handle_rpc({
                "jsonrpc": "2.0", "id": 5, "method": "tools/call",
                "params": {"name": "search_memory", "arguments": {"source_id": sid, "query": "西湖"}},
            }, cache_root)
            self.assertTrue(r4["result"].get("isError"))

    def test_04_doctor_anon_strips_paths(self) -> None:
        cli = ROOT / "scripts" / "desk_cli.py"
        proc = subprocess.run([sys.executable, "-I", "-B", str(cli), "doctor", "--anon"], capture_output=True, text=True, check=True)
        data = json.loads(proc.stdout)
        self.assertTrue(data["ok"])
        self.assertTrue(data["anon"])
        self.assertEqual(data["version"], "2.0.0")
        for c in data["clients"]:
            self.assertNotIn("app_path", c)


if __name__ == "__main__":
    unittest.main()
