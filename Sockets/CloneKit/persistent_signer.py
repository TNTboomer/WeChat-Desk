"""CloneKit persistent local code-signing certificate helper.

Replaces `codesign --sign -` (whose `cdhash` Designated Requirement resets macOS TCC
permissions on every renew) with a per-machine 10-year self-signed Code Signing
certificate in the user's login keychain and an explicit DR pinned to:
    identifier "<bundle_id>" and certificate leaf = H"<cert_sha1>"

Never modifies `/Applications/WeChat.app` and never uses a Developer ID certificate
for signing WeChat clones.
"""
from __future__ import annotations

import os
from pathlib import Path
import re
import subprocess
import tempfile
from typing import Any, Dict, Optional

DEFAULT_CERT_NAME = "WeChat Desk Local Signer"
DEFAULT_ORIGINAL_APP = "/Applications/WeChat.app"
BUNDLE_RE = re.compile(r"^[A-Za-z0-9.-]+$")


def find_cert_sha1(cert_name: str = DEFAULT_CERT_NAME, keychain: Optional[str] = None) -> Optional[str]:
    """Return the SHA-1 leaf fingerprint of the local signing cert if present."""
    cmd = ["/usr/bin/security", "find-certificate", "-c", cert_name, "-Z", "-a"]
    if keychain:
        cmd.append(keychain)
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        return None
    m = re.search(r"SHA-1 hash:\s*([0-9A-Fa-f]{40})", proc.stdout)
    return m.group(1).upper() if m else None


def build_designated_requirement(bundle_id: str, cert_sha1: str) -> str:
    """Construct an explicit cdhash-free Designated Requirement string."""
    bid = bundle_id.strip()
    fp = cert_sha1.strip().upper()
    if not BUNDLE_RE.fullmatch(bid):
        raise ValueError(f"Invalid bundle_id: {bid!r}")
    if not re.fullmatch(r"[0-9A-F]{40}", fp):
        raise ValueError(f"Invalid SHA-1 fingerprint: {fp!r}")
    return f'=designated => identifier "{bid}" and certificate leaf = H"{fp}"'


def create_local_signing_cert(
    cert_name: str = DEFAULT_CERT_NAME,
    *,
    keychain: Optional[str] = None,
    days: int = 3650,
    openssl_bin: str = "/opt/homebrew/bin/openssl",
) -> Dict[str, Any]:
    """Generate a 10-year self-signed Code Signing certificate and import into a keychain."""
    existing = find_cert_sha1(cert_name, keychain=keychain)
    if existing:
        return {"cert_name": cert_name, "sha1": existing, "created": False}

    # Prefer macOS system LibreSSL (/usr/bin/openssl) for maximum compatibility with `security import`,
    # otherwise add `-legacy` when using Homebrew OpenSSL 3/4.
    openssl = "/usr/bin/openssl" if Path("/usr/bin/openssl").is_file() else openssl_bin
    with tempfile.TemporaryDirectory(prefix="wdesk-cert-") as tmp:
        td = Path(tmp)
        cfg = td / "cs.cnf"
        cfg.write_text(
            f"[req]\n"
            f"distinguished_name = dn\n"
            f"x509_extensions = ext\n"
            f"prompt = no\n"
            f"[dn]\n"
            f"CN = {cert_name}\n"
            f"[ext]\n"
            f"basicConstraints = critical,CA:FALSE\n"
            f"keyUsage = critical,digitalSignature\n"
            f"extendedKeyUsage = critical,codeSigning\n",
            encoding="utf-8",
        )
        key_path = td / "key.pem"
        crt_path = td / "crt.pem"
        p12_path = td / "signer.p12"
        pass_val = os.urandom(12).hex()

        gen = subprocess.run(
            [
                openssl, "req", "-x509", "-newkey", "rsa:2048",
                "-nodes", "-days", str(days), "-config", str(cfg),
                "-keyout", str(key_path), "-out", str(crt_path),
            ],
            capture_output=True, text=True, check=False,
        )
        if gen.returncode != 0:
            raise RuntimeError(f"openssl req failed: {gen.stderr.strip()}")

        p12_cmd = [
            openssl, "pkcs12", "-export",
            "-inkey", str(key_path), "-in", str(crt_path),
            "-out", str(p12_path), "-passout", f"pass:{pass_val}",
            "-name", cert_name,
        ]
        if openssl != "/usr/bin/openssl":
            p12_cmd.append("-legacy")
        p12 = subprocess.run(p12_cmd, capture_output=True, text=True, check=False)
        if p12.returncode != 0:
            raise RuntimeError(f"openssl pkcs12 failed: {p12.stderr.strip()}")

        imp_cmd = ["/usr/bin/security", "import", str(p12_path), "-P", pass_val, "-T", "/usr/bin/codesign"]
        if keychain:
            imp_cmd += ["-k", keychain]
        imp = subprocess.run(imp_cmd, capture_output=True, text=True, check=False)
        if imp.returncode != 0:
            raise RuntimeError(f"security import failed: {(imp.stderr or imp.stdout).strip()}")

    sha1 = find_cert_sha1(cert_name, keychain=keychain)
    if not sha1:
        raise RuntimeError("Certificate imported but SHA-1 lookup failed")
    return {
        "cert_name": cert_name,
        "sha1": sha1,
        "created": True,
        "trust_hint": "请在钥匙串访问中将该本机证书的「代码签名」设为「始终信任」（或由用户主动执行 trust-cert）。",
    }


def sign_clone_persistent(
    app_path: Path,
    bundle_id: str,
    *,
    cert_name: str = DEFAULT_CERT_NAME,
    keychain: Optional[str] = None,
) -> Dict[str, Any]:
    """Sign a cloned bundle using the persistent cert and explicit cdhash-free DR."""
    app = app_path.resolve()
    if str(app) == DEFAULT_ORIGINAL_APP:
        raise PermissionError("Refusing to modify official /Applications/WeChat.app")
    sha1 = find_cert_sha1(cert_name, keychain=keychain)
    if not sha1:
        raise RuntimeError(f"Local signing cert '{cert_name}' not found")
    dr = build_designated_requirement(bundle_id, sha1)
    # Sign by SHA-1 hash so codesign finds the exact cert reliably even with self-signed certs.
    cmd = ["/usr/bin/codesign", "--force", "--deep", "--sign", sha1, "--requirements", dr]
    if keychain:
        cmd += ["--keychain", keychain]
    cmd.append(str(app))
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"codesign failed: {(proc.stderr or proc.stdout).strip()}")
    return {"app_path": str(app), "bundle_id": bundle_id, "cert_sha1": sha1, "designated_requirement": dr}


def read_designated_requirement(app_path: Path) -> str:
    proc = subprocess.run(["/usr/bin/codesign", "-d", "-r", "-", str(app_path)], capture_output=True, text=True, check=False)
    return ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
