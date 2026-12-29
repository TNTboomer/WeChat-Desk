"""Multi-instance WeChat clone creation, signature health checks, and safe renewal.

Inspired by WeChatTweak's multi-instance workflow, while keeping the original
Apple-signed `/Applications/WeChat.app` untouched. Operations only act on clones
or explicitly confirmed user-selected bundles.
"""
from __future__ import annotations

import datetime as dt
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
from typing import Any, Dict, List, Optional

import source_registry as sr

DEFAULT_ORIGINAL_BUNDLE = "com.tencent.xinWeChat"
BUNDLE_RE = re.compile(r"^com\.tencent\.xinWeChat[A-Za-z0-9._-]*$")


def _codesign(args: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(["/usr/bin/codesign", *args], capture_output=True, text=True, check=False)


def inspect_signature(app_path: Path) -> Dict[str, Any]:
    """Return structured signature & version health for a WeChat `.app` bundle."""
    app = app_path.resolve()
    info = sr._default_info_reader(app)
    if not info:
        raise sr.DeskError("APP_INVALID", f"无法读取应用 Info.plist: {app}")
    bundle_id = str(info.get("CFBundleIdentifier") or "")
    version = str(info.get("CFBundleShortVersionString") or "")
    build = str(info.get("CFBundleVersion") or "")
    display = _codesign(["--display", "--verbose=2", str(app)])
    verify = _codesign(["--verify", "--deep", "--strict", str(app)])
    out = (display.stdout or "") + "\n" + (display.stderr or "")
    is_adhoc = "Signature=adhoc" in out
    authority = ""
    for line in out.splitlines():
        if line.startswith("Authority="):
            authority = line.split("=", 1)[1].strip()
            break
    ident = ""
    for line in out.splitlines():
        if line.startswith("Identifier="):
            ident = line.split("=", 1)[1].strip()
            break

    is_original = bundle_id == DEFAULT_ORIGINAL_BUNDLE and str(app) == "/Applications/WeChat.app"
    valid = display.returncode == 0 and verify.returncode == 0 and (ident == bundle_id if ident else True)
    if not valid:
        state = "broken"
    elif is_adhoc:
        state = "adhoc_ok"
    else:
        state = "official_ok"
    return {
        "app_path": str(app),
        "bundle_id": bundle_id,
        "version": version,
        "build": build,
        "is_original": is_original,
        "is_adhoc": is_adhoc,
        "authority": authority,
        "signature_valid": valid,
        "state": state,
        "checked_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
    }


def next_clone_slot(apps_dir: Path = Path("/Applications")) -> Dict[str, str]:
    """Suggest the next unused `WeChatN.app` name and `com.tencent.xinWeChatN` bundle id."""
    used_names = {p.name.lower() for p in apps_dir.iterdir()} if apps_dir.is_dir() else set()
    existing_bundles = set()
    if apps_dir.is_dir():
        for p in apps_dir.glob("*.app"):
            info = sr._default_info_reader(p)
            if info and info.get("CFBundleIdentifier"):
                existing_bundles.add(str(info["CFBundleIdentifier"]))
    idx = 2
    while idx < 50:
        name = f"WeChat{idx}.app"
        bundle = f"com.tencent.xinWeChat{idx}"
        if name.lower() not in used_names and bundle not in existing_bundles:
            return {"app_name": name, "bundle_id": bundle, "dest_path": str(apps_dir / name)}
        idx += 1
    raise sr.DeskError("NO_FREE_SLOT", "已达到最大分身数量限制。")


def _rewrite_info_plist(plist_path: Path, bundle_id: str, display_name: str) -> None:
    with plist_path.open("rb") as fh:
        data = plistlib.load(fh)
    data["CFBundleIdentifier"] = bundle_id
    data["CFBundleName"] = display_name
    data["CFBundleDisplayName"] = display_name
    with plist_path.open("wb") as fh:
        plistlib.dump(data, fh)


def create_clone(
    source_app: Path,
    dest_app: Path,
    bundle_id: str,
    display_name: Optional[str] = None,
    *,
    sign: bool = True,
) -> Dict[str, Any]:
    """Clone a WeChat `.app` with a distinct Bundle ID and optional ad-hoc signature.

    Never modifies `source_app`. Refuses to overwrite an existing destination or reuse
    the default `com.tencent.xinWeChat` bundle identifier.
    """
    src = source_app.resolve()
    dst = dest_app.absolute()
    bundle_id = bundle_id.strip()
    if not BUNDLE_RE.fullmatch(bundle_id) or bundle_id == DEFAULT_ORIGINAL_BUNDLE:
        raise sr.DeskError(
            "INVALID_BUNDLE_ID",
            f"分身 Bundle ID 必须为独立的 com.tencent.xinWeChat* 标识，收到 {bundle_id!r}。",
        )
    if not src.is_dir() or src.suffix.lower() != ".app":
        raise sr.DeskError("APP_NOT_FOUND", f"源应用不存在: {src}")
    if dst.exists():
        raise sr.DeskError("OUTPUT_EXISTS", f"目标路径已存在，未覆盖: {dst}")

    name = (display_name or dst.stem).strip() or dst.stem
    dst.parent.mkdir(parents=True, exist_ok=True)
    staging = dst.parent / f".{dst.name}.staging"
    if staging.exists():
        shutil.rmtree(staging, ignore_errors=True)

    copy_proc = subprocess.run(["/usr/bin/ditto", str(src), str(staging)], capture_output=True, text=True, check=False)
    if copy_proc.returncode != 0:
        shutil.rmtree(staging, ignore_errors=True)
        raise sr.DeskError("COPY_FAILED", f"复制应用失败: {(copy_proc.stderr or copy_proc.stdout).strip()[-400:]}")

    try:
        plist_path = staging / "Contents" / "Info.plist"
        if not plist_path.is_file():
            raise sr.DeskError("APP_INVALID", "源应用缺少 Contents/Info.plist")
        _rewrite_info_plist(plist_path, bundle_id, name)

        if sign:
            sig = _codesign(["--force", "--deep", "--sign", "-", str(staging)])
            if sig.returncode != 0:
                raise sr.DeskError("SIGN_FAILED", f"签名失败: {(sig.stderr or sig.stdout).strip()[-400:]}")
            ver = _codesign(["--verify", "--deep", "--strict", str(staging)])
            if ver.returncode != 0:
                raise sr.DeskError("SIGN_FAILED", f"签名校验失败: {(ver.stderr or ver.stdout).strip()[-400:]}")
        os.replace(staging, dst)
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise

    return {
        "app_path": str(dst),
        "bundle_id": bundle_id,
        "display_name": name,
        "signed": sign,
        "created_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
    }


def resign_clone(app_path: Path, *, allow_original: bool = False) -> Dict[str, Any]:
    """Renew the ad-hoc signature of a cloned WeChat bundle.

    Refuses to re-sign the original `/Applications/WeChat.app` unless `allow_original=True`.
    """
    app = app_path.resolve()
    info = sr._default_info_reader(app)
    if not info:
        raise sr.DeskError("APP_INVALID", f"无法读取应用 Info.plist: {app}")
    bundle_id = str(info.get("CFBundleIdentifier") or "")
    if not BUNDLE_RE.fullmatch(bundle_id):
        raise sr.DeskError("INVALID_BUNDLE_ID", f"非微信应用标识: {bundle_id!r}")
    if bundle_id == DEFAULT_ORIGINAL_BUNDLE and str(app) == "/Applications/WeChat.app" and not allow_original:
        raise sr.DeskError(
            "REFUSE_ORIGINAL_APP",
            "为保护官方应用，默认不对原始 /Applications/WeChat.app 重新签名。请对分身应用执行续签。",
        )
    sig = _codesign(["--force", "--deep", "--sign", "-", str(app)])
    if sig.returncode != 0:
        raise sr.DeskError("SIGN_FAILED", f"续签失败: {(sig.stderr or sig.stdout).strip()[-400:]}")
    return inspect_signature(app)
