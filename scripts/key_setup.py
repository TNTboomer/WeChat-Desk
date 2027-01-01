"""Per-client, per-account safe key setup for multi-signature macOS WeChat.

Guarantees:
1. Never modifies original `/Applications/WeChat*.app` bundles.
2. Uses a separate ad-hoc-signed readable copy per `bundle_id`.
3. Stops ONLY PIDs belonging to the target `bundle_id` (never `pkill -TERM -x WeChat`).
4. Attaches LLDB strictly by PID via `lldb_capture_pid.py`.
5. Derives & stores keys independently per `source_id` (`keys/<source_id>.json`, mode 0600).
   Supports both multi-signature multi-WeChat AND same-signature multi-account.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
from typing import Any, Callable, Dict, List, Optional

import keystore
import source_registry as sr
import sqlcipher_bridge

ProgressFn = Optional[Callable[[str], None]]


def default_readable_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "WeChat Desk" / "readable-clients"


def _emit(cb: ProgressFn, msg: str) -> None:
    if cb is not None:
        cb(msg)


def _safe_bundle_dir_name(bundle_id: str) -> str:
    return sr.validate_bundle_id(bundle_id).replace("/", "_")


def _source_fingerprint(app_path: Path, exe_name: str = "WeChat") -> str:
    exe = app_path / "Contents" / "MacOS" / exe_name
    st = exe.stat()
    return f"{st.st_size}:{st.st_mtime_ns}"


def _lldb_python_path() -> str:
    lldb = shutil.which("lldb") or "/usr/bin/lldb"
    proc = subprocess.run([lldb, "-P"], capture_output=True, text=True, check=False)
    lines = [ln.strip() for ln in proc.stdout.splitlines() if ln.strip()]
    if proc.returncode != 0 or not lines:
        raise sr.DeskError(
            "LLDB_UNAVAILABLE",
            "未检测到 LLDB Python 模块，请安装 Xcode Command Line Tools（xcode-select --install）。",
        )
    return lines[-1]


def check_environment() -> Dict[str, Any]:
    """Return non-destructive availability report for decrypt/capture/decompress deps."""
    sqlcipher_path: Optional[str] = None
    try:
        sqlcipher_path = sqlcipher_bridge.find_sqlcipher_library()
    except sr.DeskError:
        sqlcipher_path = None

    zstd_path: Optional[str] = None
    for candidate in (
        "/opt/homebrew/lib/libzstd.dylib",
        "/usr/local/lib/libzstd.dylib",
    ):
        if Path(candidate).is_file():
            zstd_path = candidate
            break

    lldb_ok = False
    lldb_py = ""
    try:
        lldb_py = _lldb_python_path()
        lldb_ok = Path(lldb_py).is_dir()
    except sr.DeskError:
        lldb_ok = False

    return {
        "sqlcipher": {"available": bool(sqlcipher_path), "path": sqlcipher_path},
        "zstd": {"available": bool(zstd_path), "path": zstd_path},
        "lldb": {"available": lldb_ok, "python_path": lldb_py or None},
        "brew": {"available": Path("/opt/homebrew/bin/brew").is_file() or bool(shutil.which("brew"))},
    }


def cleanup_readable_clients(readable_root: Optional[Path] = None, bundle_id: Optional[str] = None) -> int:
    """Remove temporary readable WeChat clones and return total bytes freed."""
    root = readable_root or default_readable_root()
    targets = [root / _safe_bundle_dir_name(bundle_id)] if bundle_id else [root]
    freed = 0
    for target in targets:
        if not target.exists():
            continue
        for dirpath, _dirnames, filenames in os.walk(target):
            for fname in filenames:
                try:
                    freed += (Path(dirpath) / fname).lstat().st_size
                except OSError:
                    pass
        shutil.rmtree(target, ignore_errors=True)
    return freed


def _clone_app_apfs(src: Path, dst: Path) -> subprocess.CompletedProcess:
    """Prefer APFS Copy-on-Write (`cp -cR`); fall back to `ditto` when unsupported."""
    cp = subprocess.run(["/bin/cp", "-cR", str(src), str(dst)], capture_output=True, text=True, check=False)
    if cp.returncode == 0:
        return cp
    shutil.rmtree(dst, ignore_errors=True)
    return subprocess.run(["/usr/bin/ditto", str(src), str(dst)], capture_output=True, text=True, check=False)


def prepare_readable_copy(
    source_app: Path,
    bundle_id: str,
    *,
    readable_root: Optional[Path] = None,
    progress: ProgressFn = None,
) -> Path:
    """Create/update an ad-hoc-signed user-directory copy of one specific WeChat bundle."""
    bundle_id = sr.validate_bundle_id(bundle_id)
    app = source_app.resolve()
    if not app.is_dir() or app.suffix.lower() != ".app":
        raise sr.DeskError("APP_NOT_FOUND", f"未找到微信应用包: {source_app}", {"app_path": str(source_app)})

    info = sr._default_info_reader(app)
    if not info:
        raise sr.DeskError("APP_INVALID", f"无法读取应用 Info.plist: {app}", {"app_path": str(app)})
    actual_bundle = str(info.get("CFBundleIdentifier") or "")
    exe_name = str(info.get("CFBundleExecutable") or "WeChat")
    if actual_bundle != bundle_id:
        raise sr.DeskError(
            "APP_BUNDLE_MISMATCH",
            f"应用标识不匹配：期望 {bundle_id}，实际 {actual_bundle}。",
            {"expected": bundle_id, "actual": actual_bundle},
        )

    root = (readable_root or default_readable_root()) / _safe_bundle_dir_name(bundle_id)
    root.mkdir(parents=True, exist_ok=True)
    copy_app = root / app.name
    marker = root / "source-version.txt"
    fingerprint = _source_fingerprint(app, exe_name)
    current = marker.read_text(encoding="utf-8").strip() if marker.is_file() else ""

    if current != fingerprint or not copy_app.is_dir():
        _emit(progress, f"正在复制 {app.name} 到用户目录（原始应用不会被修改）…")
        staging = root / (app.name + ".staging")
        if staging.exists():
            shutil.rmtree(staging, ignore_errors=True)
        proc = _clone_app_apfs(app, staging)
        if proc.returncode != 0:
            raise sr.DeskError("COPY_FAILED", f"复制应用失败: {(proc.stderr or proc.stdout).strip()[-500:]}")
        if copy_app.exists():
            shutil.rmtree(copy_app, ignore_errors=True)
        os.replace(staging, copy_app)
        marker.write_text(fingerprint, encoding="utf-8")

    _emit(progress, f"正在为 {bundle_id} 的独立副本写入临时签名…")
    sign = subprocess.run(
        ["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(copy_app)],
        capture_output=True,
        text=True,
        check=False,
    )
    if sign.returncode != 0:
        raise sr.DeskError("SIGN_FAILED", f"签名副本失败: {(sign.stderr or sign.stdout).strip()[-500:]}")
    return copy_app


def stop_bundle_only(bundle_id: str, *, timeout: float = 12.0, progress: ProgressFn = None) -> List[int]:
    """Gracefully terminate ONLY running PIDs belonging to `bundle_id`."""
    bundle_id = sr.validate_bundle_id(bundle_id)
    targets = [c for c in sr.discover_running_clients() if c.bundle_id == bundle_id]
    if not targets:
        return []
    pids = [t.pid for t in targets]
    _emit(progress, f"正在仅退出 {bundle_id}（PID {pids}），其他微信客户端保持运行…")
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.time() + timeout
    while time.time() < deadline:
        remaining = [c.pid for c in sr.discover_running_clients() if c.bundle_id == bundle_id]
        if not remaining:
            return pids
        time.sleep(0.25)
    remaining = [c.pid for c in sr.discover_running_clients() if c.bundle_id == bundle_id]
    raise sr.DeskError(
        "APP_STOP_TIMEOUT",
        f"客户端 {bundle_id} 未完全退出（PID {remaining}），请手动退出该客户端后重试。",
        {"bundle_id": bundle_id, "remaining_pids": remaining},
    )


def _derive_and_save_for_sources(
    sources: List[sr.AccountSource],
    passphrase: bytes,
    store_root: Path,
    *,
    library: Optional[str] = None,
    captured_from_pid: Optional[int] = None,
    progress: ProgressFn = None,
) -> List[Dict[str, Any]]:
    """Derive per-salt keys independently for every AccountSource and verify one shard per account."""
    if len(passphrase) != 32:
        raise sr.DeskError("KEY_INVALID_FORMAT", f"口令长度应为 32 字节，实际 {len(passphrase)} 字节。")

    cipher: Optional[sqlcipher_bridge.SqlCipherLib] = None
    try:
        lib_path = sqlcipher_bridge.find_sqlcipher_library(library)
        cipher = sqlcipher_bridge.SqlCipherLib(lib_path)
    except sr.DeskError:
        cipher = None

    results: List[Dict[str, Any]] = []
    for src in sources:
        salt_map: Dict[str, str] = {}
        verified_salts: List[str] = []
        failed_salts: List[Dict[str, str]] = []
        for db in src.all_db_files:
            if not db.exists or db.is_plaintext_sqlite or not db.salt_hex:
                continue
            key_hex = keystore.derive_raw_key(passphrase, bytes.fromhex(db.salt_hex), kdf_iter=256000)
            salt_map[db.salt_hex] = key_hex
            if cipher is not None:
                with tempfile.TemporaryDirectory(prefix="wdesk-verify-") as tmp:
                    try:
                        cipher.decrypt_raw_key(Path(db.path), key_hex, db.salt_hex, src.version, Path(tmp) / "v.db")
                        verified_salts.append(db.salt_hex)
                    except sr.DeskError as exc:
                        failed_salts.append({"name": db.name, "code": exc.code, "message": exc.message})
        saved_path = keystore.save_source_keys(
            store_root,
            src,
            salt_map,
            verified_salts=verified_salts,
            captured_from_pid=captured_from_pid,
        )
        _emit(progress, f"已保存 {src.bundle_id}/{src.account_id} ({len(salt_map)} 个库，已验证 {len(verified_salts)} 个)")
        results.append(
            {
                "source_id": src.source_id,
                "bundle_id": src.bundle_id,
                "account_id": src.account_id,
                "keystore_path": str(saved_path),
                "derived_count": len(salt_map),
                "verified_count": len(verified_salts),
                "failed": failed_salts,
            }
        )
    return results


def capture_keys_for_bundle(
    bundle_id: str,
    app_path: Path,
    *,
    home: Optional[Path] = None,
    store_root: Optional[Path] = None,
    readable_root: Optional[Path] = None,
    library: Optional[str] = None,
    timeout: int = 180,
    keep_readable_copy: bool = False,
    progress: ProgressFn = None,
) -> Dict[str, Any]:
    """Capture passphrase for ONE specific bundle via target-PID LLDB and derive keys per account."""
    bundle_id = sr.validate_bundle_id(bundle_id)
    target_store = store_root or keystore.default_keystore_root()
    sources = [s for s in sr.discover_sources(home=home, bundles=[bundle_id])]
    if not sources:
        raise sr.DeskError(
            "SOURCE_NOT_FOUND",
            f"容器 {bundle_id} 中未找到可识别的微信账号消息库，请先在该客户端登录。",
            {"bundle_id": bundle_id},
        )

    copy_app = prepare_readable_copy(app_path, bundle_id, readable_root=readable_root, progress=progress)
    try:
        return _capture_with_copy(
            bundle_id=bundle_id,
            copy_app=copy_app,
            sources=sources,
            target_store=target_store,
            library=library,
            timeout=timeout,
            progress=progress,
        )
    finally:
        if not keep_readable_copy:
            freed = cleanup_readable_clients(readable_root=readable_root, bundle_id=bundle_id)
            _emit(progress, f"已自动清理临时副本（释放约 {freed // (1024 * 1024)} MB）")


def _capture_with_copy(
    *,
    bundle_id: str,
    copy_app: Path,
    sources: List[sr.AccountSource],
    target_store: Path,
    library: Optional[str],
    timeout: int,
    progress: ProgressFn,
) -> Dict[str, Any]:
    info = sr._default_info_reader(copy_app) or {}
    exe_name = str(info.get("CFBundleExecutable") or "WeChat")
    copy_exe = copy_app / "Contents" / "MacOS" / exe_name

    stop_bundle_only(bundle_id, progress=progress)

    _emit(progress, f"正在启动 {bundle_id} 独立副本并等待新进程…")
    existing_pids = {c.pid for c in sr.discover_running_clients()}
    subprocess.run(["/usr/bin/open", "-n", str(copy_app)], check=False, capture_output=True)

    target_pid: Optional[int] = None
    real_copy_exe = os.path.realpath(str(copy_exe))
    deadline = time.time() + 30.0
    while time.time() < deadline:
        for client in sr.discover_running_clients():
            if client.bundle_id == bundle_id and client.executable == real_copy_exe and client.pid not in existing_pids:
                target_pid = client.pid
                break
        if target_pid is not None:
            break
        time.sleep(0.25)

    if target_pid is None:
        raise sr.DeskError(
            "COPY_LAUNCH_TIMEOUT",
            f"等待 {bundle_id} 副本启动超时，请确认已允许启动并在副本中完成登录。",
            {"bundle_id": bundle_id, "copy_app": str(copy_app)},
        )

    helper = Path(__file__).resolve().parent / "lldb_capture_pid.py"
    if not helper.is_file():
        raise sr.DeskError("HELPER_MISSING", f"缺少密钥捕获助手: {helper}")

    fd, out_file = tempfile.mkstemp(prefix="wdesk-pass-", suffix=".json")
    os.close(fd)
    os.chmod(out_file, 0o600)
    env = os.environ.copy()
    env["PYTHONPATH"] = _lldb_python_path()
    _emit(progress, f"正在按 PID={target_pid} 附加 LLDB 捕获口令（请在弹窗中点击登录并等待聊天列表加载）…")
    try:
        proc = subprocess.run(
            [
                "/usr/bin/python3",
                str(helper),
                "--pid",
                str(target_pid),
                "--executable",
                real_copy_exe,
                "--bundle-id",
                bundle_id,
                "--output",
                out_file,
                "--timeout",
                str(timeout),
            ],
            capture_output=True,
            text=True,
            env=env,
            check=False,
            timeout=timeout + 30,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or "未知错误").strip()
            raise sr.DeskError(
                "KEY_CAPTURE_FAILED",
                f"从 PID={target_pid} ({bundle_id}) 捕获口令失败：{detail[-600:]}",
                {"bundle_id": bundle_id, "pid": target_pid, "returncode": proc.returncode},
            )
        payload = json.loads(Path(out_file).read_text(encoding="utf-8"))
        passphrase = bytes.fromhex(payload.get("passphrase", ""))
    finally:
        try:
            os.unlink(out_file)
        except OSError:
            pass

    results = _derive_and_save_for_sources(
        sources,
        passphrase,
        target_store,
        library=library,
        captured_from_pid=target_pid,
        progress=progress,
    )
    return {"bundle_id": bundle_id, "pid": target_pid, "accounts": results}


def import_passphrase_for_source(
    source: sr.AccountSource,
    passphrase_hex: str,
    store_root: Path,
    *,
    library: Optional[str] = None,
) -> Dict[str, Any]:
    """Import a 64-hex (32-byte) PBKDF passphrase strictly for one AccountSource."""
    raw = (passphrase_hex or "").strip().lower()
    if len(raw) != 64:
        raise sr.DeskError("KEY_INVALID_FORMAT", "口令需为 64 位十六进制字符（32 字节）。")
    try:
        passphrase = bytes.fromhex(raw)
    except ValueError as exc:
        raise sr.DeskError("KEY_INVALID_FORMAT", f"口令不是有效十六进制字符串: {exc}") from exc
    items = _derive_and_save_for_sources([source], passphrase, store_root, library=library)
    return items[0]


def import_keys_json_for_source(
    source: sr.AccountSource,
    json_path: Path,
    store_root: Path,
    *,
    library: Optional[str] = None,
) -> Dict[str, Any]:
    """Import a `{salt_hex: key_hex}` JSON file, keeping ONLY salts that match THIS source."""
    try:
        raw_obj = json.loads(json_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise sr.DeskError("KEYSTORE_CORRUPT", f"无法读取导入的密钥文件: {exc}") from exc
    if not isinstance(raw_obj, dict):
        raise sr.DeskError("KEYSTORE_CORRUPT", "导入文件应为 JSON 对象（{salt_hex: key_hex} 或 wechat-desk-keystore/v1）。")
    mapping = raw_obj.get("keys") if raw_obj.get("schema") == keystore.KEYSTORE_SCHEMA else raw_obj
    if not isinstance(mapping, dict):
        raise sr.DeskError("KEYSTORE_CORRUPT", "密钥文件中缺少有效的 salt -> key 映射。")

    source_salts = {d.salt_hex.lower() for d in source.all_db_files if d.salt_hex}
    lowered = {str(k).strip().lower(): str(v).strip() for k, v in mapping.items() if isinstance(v, str)}
    matched = {salt: lowered[salt] for salt in source_salts if salt in lowered}
    if not matched:
        raise sr.DeskError(
            "KEY_SCOPE_MISMATCH",
            "导入的密钥文件中没有任何 salt 与当前账号的数据库匹配，已拒绝写入（防止跨账号误配）。",
            {"source_id": source.source_id, "source_salt_count": len(source_salts)},
        )

    cipher: Optional[sqlcipher_bridge.SqlCipherLib] = None
    try:
        cipher = sqlcipher_bridge.SqlCipherLib(sqlcipher_bridge.find_sqlcipher_library(library))
    except sr.DeskError:
        cipher = None

    verified: List[str] = []
    if cipher is not None:
        with tempfile.TemporaryDirectory(prefix="wdesk-imp-") as tmp:
            for db in source.all_db_files:
                if not db.salt_hex or db.salt_hex not in matched:
                    continue
                try:
                    cipher.decrypt_raw_key(
                        Path(db.path),
                        keystore.normalize_key_hex(matched[db.salt_hex]),
                        db.salt_hex,
                        source.version,
                        Path(tmp) / "v.db",
                    )
                    verified.append(db.salt_hex)
                except sr.DeskError:
                    pass

    saved = keystore.save_source_keys(store_root, source, matched, verified_salts=verified)
    return {
        "source_id": source.source_id,
        "bundle_id": source.bundle_id,
        "account_id": source.account_id,
        "keystore_path": str(saved),
        "matched_count": len(matched),
        "verified_count": len(verified),
        "ignored_entries": len(lowered) - len(matched),
    }
