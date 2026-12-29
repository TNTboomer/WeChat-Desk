"""Regression suite for cross-container same-name accounts, isolated keystores,
structured failure classification, provenance manifests, and multi-PID capture binding.

Uses ONLY synthetic throw-away data. Never touches real WeChat containers or keys.
"""
from __future__ import annotations

from contextlib import closing
import datetime as dt
import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

import keystore
import lldb_capture_pid
import snapshot
import source_registry as sr
import sqlcipher_bridge

DEFAULT_BUNDLE = "com.tencent.xinWeChat"
SECOND_BUNDLE = "com.tencent.xinWeChat2"
SAME_ACCOUNT = "wxid_same_acct"
FRIEND = "wxid_friend_same"
KEY_A = "a1" * 32
KEY_B = "b2" * 32
SALT_A = bytes.fromhex("11" * 16)
SALT_B = bytes.fromhex("22" * 16)


def _md5(text: str) -> str:
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def _make_plain_v4_container(
    home: Path,
    bundle_id: str,
    account_id: str,
    message_text: str,
    server_id: str,
    timestamp: int,
    contact_name: str,
) -> Path:
    acct_dir = home / "Library" / "Containers" / bundle_id / "Data" / "Documents" / "xwechat_files" / account_id
    msg_dir = acct_dir / "db_storage" / "message"
    contact_dir = acct_dir / "db_storage" / "contact"
    msg_dir.mkdir(parents=True, exist_ok=True)
    contact_dir.mkdir(parents=True, exist_ok=True)

    tbl = "Msg_" + _md5(FRIEND)
    for idx in (0, 1):
        with closing(sqlite3.connect(msg_dir / f"message_{idx}.db")) as conn:
            conn.execute(
                f'CREATE TABLE "{tbl}" (local_id INTEGER PRIMARY KEY, server_id TEXT, '
                "local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, "
                "message_content BLOB, WCDB_CT_message_content INTEGER, status INTEGER)"
            )
            conn.execute("CREATE TABLE Name2Id (user_name TEXT)")
            conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (1, ?)", (account_id,))
            conn.execute("INSERT INTO Name2Id (rowid, user_name) VALUES (2, ?)", (FRIEND,))
            if idx == 0:
                conn.execute(
                    f'INSERT INTO "{tbl}" VALUES (1, ?, 1, ?, 2, ?, 0, 0)',
                    (server_id, timestamp, message_text.encode("utf-8")),
                )
            conn.commit()

    # Auxiliary message_*.db files that v0.2.2 counted as message shards.
    for aux in ("message_fts.db", "message_resource.db"):
        (msg_dir / aux).write_bytes(b"SQLite format 3\x00" + b"\x00" * 4080)

    with closing(sqlite3.connect(contact_dir / "contact.db")) as conn:
        conn.execute("CREATE TABLE contact (username TEXT, nick_name TEXT, remark TEXT, alias TEXT)")
        conn.execute("INSERT INTO contact VALUES (?, ?, '', '')", (FRIEND, contact_name))
        conn.commit()

    return acct_dir


def _make_fake_encrypted_container(home: Path, bundle_id: str, account_id: str, salt: bytes) -> Path:
    acct_dir = home / "Library" / "Containers" / bundle_id / "Data" / "Documents" / "xwechat_files" / account_id
    msg_dir = acct_dir / "db_storage" / "message"
    contact_dir = acct_dir / "db_storage" / "contact"
    msg_dir.mkdir(parents=True, exist_ok=True)
    contact_dir.mkdir(parents=True, exist_ok=True)
    (msg_dir / "message_0.db").write_bytes(salt + b"\xff" * 4080)
    (contact_dir / "contact.db").write_bytes(salt + b"\xee" * 4080)
    return acct_dir


class DualAccountRegressionTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="wechat_desk_dual_")
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name)
        self.store_root = self.home / "keys"
        self.cache_root = self.home / "cache"
        self.out_dir = self.home / "exports"
        self.out_dir.mkdir()

    def test_01_discover_distinguishes_same_name_across_containers_and_aux_dbs(self) -> None:
        _make_plain_v4_container(self.home, DEFAULT_BUNDLE, SAME_ACCOUNT, "FROM_A", "svr_A_1", 1734250000, "Alice-A")
        _make_plain_v4_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, "FROM_B", "svr_B_1", 1735121542, "Alice-B")

        sources = sr.discover_sources(home=self.home)
        self.assertEqual(len(sources), 2)
        self.assertEqual({s.account_id for s in sources}, {SAME_ACCOUNT})
        self.assertEqual({s.bundle_id for s in sources}, {DEFAULT_BUNDLE, SECOND_BUNDLE})
        self.assertNotEqual(sources[0].source_id, sources[1].source_id)
        for src in sources:
            # 2 numeric shards (message_0/1) vs 4 total message_*.db files (fts/resource are aux)
            self.assertEqual(src.shard_count, 2)
            self.assertEqual(len(src.aux_dbs), 2)
            self.assertEqual(src.matched_message_files, 4)

    def test_02_ambiguous_selection_and_missing_container_never_fallback(self) -> None:
        _make_plain_v4_container(self.home, DEFAULT_BUNDLE, SAME_ACCOUNT, "FROM_A", "svr_A_1", 1734250000, "Alice-A")
        _make_plain_v4_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, "FROM_B", "svr_B_1", 1735121542, "Alice-B")
        sources = sr.discover_sources(home=self.home)

        for ordered in (sources, list(reversed(sources))):
            with self.assertRaises(sr.DeskError) as ctx:
                sr.resolve_source(ordered, account_id=SAME_ACCOUNT)
            self.assertEqual(ctx.exception.code, "SOURCE_AMBIGUOUS")

            picked = sr.resolve_source(ordered, account_id=SAME_ACCOUNT, bundle_id=SECOND_BUNDLE)
            self.assertEqual(picked.bundle_id, SECOND_BUNDLE)

            by_id = sr.resolve_source(ordered, source_id=picked.source_id)
            self.assertEqual(by_id.account_dir, picked.account_dir)

        with self.assertRaises(sr.DeskError) as ctx:
            sr.resolve_source(sources, account_id=SAME_ACCOUNT, bundle_id="com.tencent.xinWeChat.Missing")
        self.assertEqual(ctx.exception.code, "SOURCE_NOT_FOUND")

        with self.assertRaises(sr.DeskError) as ctx:
            sr.validate_bundle_id("../escape")
        self.assertEqual(ctx.exception.code, "INVALID_BUNDLE_ID")

    def test_03_keystore_isolated_and_forbids_basename_or_wildcard_fallback(self) -> None:
        _make_fake_encrypted_container(self.home, DEFAULT_BUNDLE, SAME_ACCOUNT, SALT_A)
        _make_fake_encrypted_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, SALT_B)
        sources = {s.bundle_id: s for s in sr.discover_sources(home=self.home)}
        src_a, src_b = sources[DEFAULT_BUNDLE], sources[SECOND_BUNDLE]

        # Reject wildcard or basename keys on save.
        for bad_key in ("*", "message_0.db"):
            with self.assertRaises(sr.DeskError) as ctx:
                keystore.save_source_keys(self.store_root, src_a, {bad_key: KEY_A})
            self.assertEqual(ctx.exception.code, "KEY_INVALID_FORMAT")

        path_a = keystore.save_source_keys(self.store_root, src_a, {SALT_A.hex(): KEY_A}, verified_salts=[SALT_A.hex()])
        self.assertFalse(path_a.stat().st_mode & 0o077)

        # Audit is per-source: A is ready, B is missing_keys (no misleading global ready!).
        audit_a = keystore.audit_source_keys(src_a, self.store_root)
        audit_b = keystore.audit_source_keys(src_b, self.store_root)
        self.assertEqual(audit_a["overall_status"], "ready")
        self.assertEqual(audit_b["overall_status"], "missing_keys")

        # Cross-source lookup must fail with KEY_SCOPE_MISMATCH.
        store_a = keystore.load_source_keys(self.store_root, src_a.source_id)
        with self.assertRaises(sr.DeskError) as ctx:
            keystore.lookup_key(store_a, src_b.source_id, SALT_A.hex(), "message_0.db")
        self.assertEqual(ctx.exception.code, "KEY_SCOPE_MISMATCH")

        # Missing salt in same source fails with KEY_MISSING even if another salt exists.
        with self.assertRaises(sr.DeskError) as ctx:
            keystore.lookup_key(store_a, src_a.source_id, SALT_B.hex(), "message_0.db")
        self.assertEqual(ctx.exception.code, "KEY_MISSING")

    def test_04_cache_isolation_and_manifest_prove_provenance_and_coverage(self) -> None:
        _make_plain_v4_container(self.home, DEFAULT_BUNDLE, SAME_ACCOUNT, "FROM_CONTAINER_A", "svr_A_001", 1734250000, "Alice-A")
        _make_plain_v4_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, "FROM_CONTAINER_B", "svr_B_001", 1735121542, "Alice-B")
        sources = {s.bundle_id: s for s in sr.discover_sources(home=self.home)}
        src_a, src_b = sources[DEFAULT_BUNDLE], sources[SECOND_BUNDLE]

        meta_a = sqlcipher_bridge.decrypt_source_to_cache(src_a, self.store_root, self.cache_root)
        meta_b = sqlcipher_bridge.decrypt_source_to_cache(src_b, self.store_root, self.cache_root)
        self.assertNotEqual(meta_a["cache_dir"], meta_b["cache_dir"])

        out_a = self.out_dir / "export_a.jsonl"
        out_b = self.out_dir / "export_b.jsonl"
        log_path = self.home / "logs" / "desk.jsonl"
        report_a: dict = {}
        report_b: dict = {}

        snapshot.export(
            Path(meta_a["cache_dir"]),
            "ContainerA",
            out_a,
            contacts=True,
            report=report_a,
            source_id=src_a.source_id,
            bundle_id=src_a.bundle_id,
            manifest_path=self.out_dir / "export_a.manifest.json",
            log_path=log_path,
        )
        snapshot.export(
            Path(meta_b["cache_dir"]),
            "ContainerB",
            out_b,
            contacts=True,
            report=report_b,
            source_id=src_b.source_id,
            bundle_id=src_b.bundle_id,
            manifest_path=self.out_dir / "export_b.manifest.json",
            log_path=log_path,
        )

        row_a = json.loads(out_a.read_text(encoding="utf-8").strip())
        row_b = json.loads(out_b.read_text(encoding="utf-8").strip())
        self.assertEqual((row_a["source_id"], row_a["server_id"], row_a["text"]), (src_a.source_id, "svr_A_001", "FROM_CONTAINER_A"))
        self.assertEqual((row_b["source_id"], row_b["server_id"], row_b["text"]), (src_b.source_id, "svr_B_001", "FROM_CONTAINER_B"))

        man_b = json.loads((self.out_dir / "export_b.manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(man_b["schema"], "wechat-desk-manifest/v1")
        self.assertEqual(man_b["source"]["source_id"], src_b.source_id)
        self.assertEqual(man_b["source"]["bundle_id"], SECOND_BUNDLE)
        self.assertEqual(man_b["coverage"]["exported_count"], 1)
        expected_latest = dt.datetime.fromtimestamp(1735121542, snapshot.TZ).isoformat()
        self.assertEqual(man_b["coverage"]["latest_time_iso"], expected_latest)
        self.assertEqual(len(man_b["shards"]), 2)
        self.assertEqual(len(man_b["integrity"]["chain_head_sha256"]), 64)
        self.assertTrue(log_path.is_file())
        log_text = log_path.read_text(encoding="utf-8")
        self.assertNotIn("FROM_CONTAINER_A", log_text)
        self.assertNotIn("FROM_CONTAINER_B", log_text)

    def test_05_structured_error_classification(self) -> None:
        _make_fake_encrypted_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, SALT_B)
        src_b = sr.discover_sources(home=self.home)[0]

        # (a) Missing keystore -> KEY_MISSING
        with self.assertRaises(sr.DeskError) as ctx:
            sqlcipher_bridge.decrypt_source_to_cache(src_b, self.store_root, self.cache_root)
        self.assertEqual(ctx.exception.code, "KEY_MISSING")

        # (b) Too-short file -> SALT_UNREADABLE (never masked as KEY_MISSING!)
        short_db = Path(src_b.message_shards[0].path)
        short_db.write_bytes(b"123")
        with self.assertRaises(sr.DeskError) as ctx:
            sqlcipher_bridge.decrypt_source_to_cache(src_b, self.store_root, self.cache_root)
        self.assertEqual(ctx.exception.code, "SALT_UNREADABLE")

        # (c) Empty file -> DB_EMPTY
        short_db.write_bytes(b"")
        with self.assertRaises(sr.DeskError) as ctx:
            sqlcipher_bridge.decrypt_source_to_cache(src_b, self.store_root, self.cache_root)
        self.assertEqual(ctx.exception.code, "DB_EMPTY")

        # (d) Restore encrypted shard + add key, simulate wrong key -> KEY_WRONG
        short_db.write_bytes(SALT_B + b"\xff" * 4080)
        keystore.save_source_keys(self.store_root, src_b, {SALT_B.hex(): KEY_B})

        def fail_wrong_key(_src, _key, _salt, _ver, _out):
            raise sr.DeskError("KEY_WRONG", "密钥或加密参数无法打开数据库")

        with self.assertRaises(sr.DeskError) as ctx:
            sqlcipher_bridge.decrypt_source_to_cache(src_b, self.store_root, self.cache_root, decrypt_fn=fail_wrong_key)
        self.assertEqual(ctx.exception.code, "KEY_WRONG")

        # (e) Partial shard failure is never silently swallowed.
        extra_shard = Path(src_b.account_dir) / "db_storage" / "message" / "message_1.db"
        salt_b2 = bytes.fromhex("33" * 16)
        extra_shard.write_bytes(salt_b2 + b"\xaa" * 4080)
        src_b2 = sr.discover_sources(home=self.home)[0]

        def copy_as_plain(src, _key, _salt, _ver, out):
            conn = sqlite3.connect(out)
            conn.execute("CREATE TABLE Name2Id (user_name TEXT)")
            conn.commit()
            conn.close()

        with self.assertRaises(sr.DeskError) as ctx:
            sqlcipher_bridge.decrypt_source_to_cache(src_b2, self.store_root, self.cache_root, decrypt_fn=copy_as_plain)
        self.assertEqual(ctx.exception.code, "PARTIAL_SHARD_FAILURE")
        self.assertEqual(ctx.exception.detail["files"][0]["status"], "decrypted")
        self.assertEqual(ctx.exception.detail["files"][1]["error_code"], "KEY_MISSING")

    def test_06_multi_pid_running_client_mapping_and_lldb_pid_guard(self) -> None:
        ps_sample = "\n".join([
            "101 /Applications/WeChat.app/Contents/MacOS/WeChat",
            "202 /Applications/WeChat2.app/Contents/MacOS/WeChat",
            "303 /Applications/WeChat.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper",
            "404 /usr/bin/python3 script.py",
        ])
        infos = {
            Path("/Applications/WeChat.app"): {"CFBundleIdentifier": DEFAULT_BUNDLE, "CFBundleExecutable": "WeChat"},
            Path("/Applications/WeChat2.app"): {"CFBundleIdentifier": SECOND_BUNDLE, "CFBundleExecutable": "WeChat"},
        }
        clients = sr.parse_running_clients(ps_sample, info_reader=infos.get)
        self.assertEqual([(c.pid, c.bundle_id) for c in clients], [(101, DEFAULT_BUNDLE), (202, SECOND_BUNDLE)])

        # Guard accepts matching PID executable and rejects the other client's PID.
        lldb_capture_pid.verify_pid_executable(
            202,
            "/Applications/WeChat2.app/Contents/MacOS/WeChat",
            command_line="/Applications/WeChat2.app/Contents/MacOS/WeChat",
        )
        with self.assertRaises(ValueError):
            lldb_capture_pid.verify_pid_executable(
                101,
                "/Applications/WeChat2.app/Contents/MacOS/WeChat",
                command_line="/Applications/WeChat.app/Contents/MacOS/WeChat",
            )

    def test_07_cli_sources_and_export_end_to_end(self) -> None:
        _make_plain_v4_container(self.home, DEFAULT_BUNDLE, SAME_ACCOUNT, "CLI_FROM_A", "cli_a_1", 1734250000, "Alice-A")
        _make_plain_v4_container(self.home, SECOND_BUNDLE, SAME_ACCOUNT, "CLI_FROM_B", "cli_b_1", 1735121542, "Alice-B")
        cli = Path(__file__).resolve().parents[1] / "scripts" / "desk_cli.py"
        res = subprocess.run(
            [sys.executable, "-I", "-B", str(cli), "sources", "--home", str(self.home), "--keystore-root", str(self.store_root)],
            capture_output=True,
            text=True,
            check=True,
        )
        payload = json.loads(res.stdout)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["count"], 2)
        second = next(s for s in payload["sources"] if s["bundle_id"] == SECOND_BUNDLE)

        # Ambiguous export by account_id alone fails with exit code 2 and SOURCE_AMBIGUOUS.
        out = self.out_dir / "ambiguous.jsonl"
        bad = subprocess.run(
            [
                sys.executable, "-I", "-B", str(cli), "export",
                "--home", str(self.home), "--account-id", SAME_ACCOUNT,
                "--cache-root", str(self.cache_root), "--output", str(out),
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(bad.returncode, 2)
        self.assertEqual(json.loads(bad.stdout)["error"]["code"], "SOURCE_AMBIGUOUS")
        self.assertFalse(out.exists())

        # Explicit source_id decrypt + export succeeds and proves provenance.
        dec = subprocess.run(
            [
                sys.executable, "-I", "-B", str(cli), "decrypt",
                "--home", str(self.home), "--source-id", second["source_id"],
                "--keystore-root", str(self.store_root), "--cache-root", str(self.cache_root),
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertTrue(json.loads(dec.stdout)["ok"])

        exp = subprocess.run(
            [
                sys.executable, "-I", "-B", str(cli), "export",
                "--home", str(self.home), "--source-id", second["source_id"],
                "--cache-root", str(self.cache_root), "--output", str(out), "--contacts",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        exp_data = json.loads(exp.stdout)
        self.assertTrue(exp_data["ok"])
        self.assertEqual(exp_data["source_id"], second["source_id"])
        self.assertEqual(json.loads(out.read_text(encoding="utf-8"))["text"], "CLI_FROM_B")
        self.assertTrue(Path(exp_data["manifest"]).is_file())


if __name__ == "__main__":
    unittest.main()
