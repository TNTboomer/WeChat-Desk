"""Multi-container WeChat source identity, running-client mapping, and structured errors.

Pure Python standard library only. Never modifies WeChat data or processes.
"""
from __future__ import annotations

from dataclasses import asdict, dataclass, field
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple

SQLITE_MAGIC = b"SQLite format 3\x00"
SALT_LEN = 16
DEFAULT_BUNDLE_ID = "com.tencent.xinWeChat"
BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")
WECHAT_BUNDLE_RE = re.compile(r"^com\.tencent\.xinWeChat[A-Za-z0-9._-]*$")
SHARD_RE = re.compile(r"^message_(\d+)\.db$")
SOURCE_ID_RE = re.compile(r"^[0-9a-f]{16}$")


class DeskError(Exception):
    """Structured error carrying a stable machine-readable code and details."""

    def __init__(self, code: str, message: str, detail: Optional[Dict[str, Any]] = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.detail = detail or {}

    def to_dict(self) -> Dict[str, Any]:
        return {"code": self.code, "message": self.message, "detail": self.detail}


@dataclass(frozen=True)
class DbFileInfo:
    path: str
    name: str
    role: str  # "message_shard" | "aux_message" | "contact" | "session"
    size_bytes: int
    exists: bool
    is_plaintext_sqlite: bool
    salt_hex: Optional[str]
    sha256: Optional[str]
    has_wal: bool
    error_code: Optional[str] = None
    error_message: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class AccountSource:
    source_id: str
    bundle_id: str
    container_path: str
    account_dir: str
    account_id: str
    version: str = "v4"
    message_shards: List[DbFileInfo] = field(default_factory=list)
    aux_dbs: List[DbFileInfo] = field(default_factory=list)
    contact_db: Optional[DbFileInfo] = None
    session_db: Optional[DbFileInfo] = None

    @property
    def shard_count(self) -> int:
        return len(self.message_shards)

    @property
    def matched_message_files(self) -> int:
        return len(self.message_shards) + len(self.aux_dbs)

    @property
    def all_db_files(self) -> List[DbFileInfo]:
        out = list(self.message_shards) + list(self.aux_dbs)
        if self.contact_db is not None:
            out.append(self.contact_db)
        if self.session_db is not None:
            out.append(self.session_db)
        return out

    def to_dict(self) -> Dict[str, Any]:
        return {
            "source_id": self.source_id,
            "bundle_id": self.bundle_id,
            "container_path": self.container_path,
            "account_dir": self.account_dir,
            "account_id": self.account_id,
            "version": self.version,
            "shard_count": self.shard_count,
            "aux_db_count": len(self.aux_dbs),
            "matched_message_files": self.matched_message_files,
            "message_shards": [d.to_dict() for d in self.message_shards],
            "aux_dbs": [d.to_dict() for d in self.aux_dbs],
            "contact_db": self.contact_db.to_dict() if self.contact_db else None,
            "session_db": self.session_db.to_dict() if self.session_db else None,
        }


@dataclass(frozen=True)
class RunningClient:
    pid: int
    bundle_id: str
    app_path: str
    executable: str

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


def validate_bundle_id(bundle_id: str) -> str:
    value = (bundle_id or "").strip()
    if not BUNDLE_ID_RE.fullmatch(value):
        raise DeskError(
            "INVALID_BUNDLE_ID",
            f"无效的 Bundle ID: {bundle_id!r}",
            {"bundle_id": bundle_id},
        )
    return value


def compute_source_id(bundle_id: str, account_dir: str) -> str:
    """Deterministic identity binding container bundle ID and canonical account path."""
    canonical = os.path.realpath(os.path.expanduser(account_dir))
    seed = f"{bundle_id}\0{canonical}".encode("utf-8")
    return hashlib.sha256(seed).hexdigest()[:16]


def validate_source_id(source_id: str) -> str:
    value = (source_id or "").strip().lower()
    if not SOURCE_ID_RE.fullmatch(value):
        raise DeskError(
            "INVALID_SOURCE_ID",
            f"无效的 source_id: {source_id!r}",
            {"source_id": source_id},
        )
    return value


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _has_sidecar_wal(path: Path) -> bool:
    for suffix in ("-wal", "-journal"):
        side = Path(str(path) + suffix)
        try:
            if side.is_symlink():
                return True
            if side.exists() and side.stat().st_size > 0:
                return True
        except OSError:
            return True
    return False


def inspect_db_file(path: str | Path, role: str, include_hash: bool = False) -> DbFileInfo:
    """Read header, size, salt, and WAL state without modifying the file."""
    p = Path(path)
    name = p.name
    if not p.exists():
        return DbFileInfo(
            path=str(p),
            name=name,
            role=role,
            size_bytes=0,
            exists=False,
            is_plaintext_sqlite=False,
            salt_hex=None,
            sha256=None,
            has_wal=False,
            error_code="DB_MISSING",
            error_message=f"数据库文件不存在: {name}",
        )
    try:
        size = p.stat().st_size
    except OSError as exc:
        return DbFileInfo(
            path=str(p),
            name=name,
            role=role,
            size_bytes=0,
            exists=True,
            is_plaintext_sqlite=False,
            salt_hex=None,
            sha256=None,
            has_wal=False,
            error_code="DB_UNREADABLE",
            error_message=f"无法读取文件状态: {name} ({exc})",
        )

    has_wal = _has_sidecar_wal(p)
    if size == 0:
        return DbFileInfo(
            path=str(p),
            name=name,
            role=role,
            size_bytes=0,
            exists=True,
            is_plaintext_sqlite=False,
            salt_hex=None,
            sha256=None,
            has_wal=has_wal,
            error_code="DB_EMPTY",
            error_message=f"数据库文件为空: {name}",
        )

    try:
        with p.open("rb") as fh:
            header = fh.read(SALT_LEN)
    except OSError as exc:
        return DbFileInfo(
            path=str(p),
            name=name,
            role=role,
            size_bytes=size,
            exists=True,
            is_plaintext_sqlite=False,
            salt_hex=None,
            sha256=None,
            has_wal=has_wal,
            error_code="SALT_UNREADABLE",
            error_message=f"无法读取数据库头部/盐值: {name} ({exc})",
        )

    if len(header) < SALT_LEN:
        return DbFileInfo(
            path=str(p),
            name=name,
            role=role,
            size_bytes=size,
            exists=True,
            is_plaintext_sqlite=False,
            salt_hex=None,
            sha256=_sha256_file(p) if include_hash else None,
            has_wal=has_wal,
            error_code="SALT_UNREADABLE",
            error_message=f"文件过小，无法读取 16 字节盐值: {name} ({len(header)} 字节)",
        )

    is_plain = header == SQLITE_MAGIC
    salt_hex = None if is_plain else header.hex()
    digest = _sha256_file(p) if include_hash else None
    return DbFileInfo(
        path=str(p),
        name=name,
        role=role,
        size_bytes=size,
        exists=True,
        is_plaintext_sqlite=is_plain,
        salt_hex=salt_hex,
        sha256=digest,
        has_wal=has_wal,
    )


def _scan_container_v4(
    bundle_id: str,
    container_data: Path,
    include_hash: bool = False,
) -> List[AccountSource]:
    xwechat_root = container_data / "Documents" / "xwechat_files"
    if not xwechat_root.is_dir():
        return []

    found: List[AccountSource] = []
    try:
        entries = sorted(xwechat_root.iterdir(), key=lambda p: p.name)
    except OSError:
        return []

    for acct_dir in entries:
        if not acct_dir.is_dir():
            continue
        msg_dir = acct_dir / "db_storage" / "message"
        if not msg_dir.is_dir():
            continue
        try:
            db_candidates = sorted(
                p for p in msg_dir.iterdir()
                if p.is_file() and p.name.startswith("message_") and p.name.endswith(".db")
            )
        except OSError:
            continue
        if not db_candidates:
            continue

        shards: List[DbFileInfo] = []
        aux_dbs: List[DbFileInfo] = []
        for candidate in db_candidates:
            if SHARD_RE.fullmatch(candidate.name):
                shards.append(inspect_db_file(candidate, "message_shard", include_hash=include_hash))
            else:
                aux_dbs.append(inspect_db_file(candidate, "aux_message", include_hash=include_hash))

        shards.sort(key=lambda info: int(SHARD_RE.fullmatch(info.name).group(1)))  # type: ignore[union-attr]

        contact_path = acct_dir / "db_storage" / "contact" / "contact.db"
        session_path = acct_dir / "db_storage" / "session" / "session.db"
        contact_info = (
            inspect_db_file(contact_path, "contact", include_hash=include_hash)
            if contact_path.exists() else None
        )
        session_info = (
            inspect_db_file(session_path, "session", include_hash=include_hash)
            if session_path.exists() else None
        )

        canonical_acct = os.path.realpath(str(acct_dir))
        found.append(
            AccountSource(
                source_id=compute_source_id(bundle_id, canonical_acct),
                bundle_id=bundle_id,
                container_path=os.path.realpath(str(container_data)),
                account_dir=canonical_acct,
                account_id=acct_dir.name,
                version="v4",
                message_shards=shards,
                aux_dbs=aux_dbs,
                contact_db=contact_info,
                session_db=session_info,
            )
        )
    return found


def discover_sources(
    home: Optional[Path | str] = None,
    bundles: Optional[Sequence[str]] = None,
    extra_containers: Optional[Sequence[Tuple[str, Path | str]]] = None,
    include_hash: bool = False,
) -> List[AccountSource]:
    """Discover all WeChat 4.x accounts across containers without deduplicating by account_id."""
    targets: List[Tuple[str, Path]] = []
    if extra_containers is not None:
        for bundle_id, container_path in extra_containers:
            valid = validate_bundle_id(bundle_id)
            targets.append((valid, Path(container_path)))
    else:
        base_home = Path(home) if home is not None else Path.home()
        containers_root = base_home / "Library" / "Containers"
        if bundles is not None:
            for bundle_id in dict.fromkeys(bundles):
                valid = validate_bundle_id(bundle_id)
                targets.append((valid, containers_root / valid / "Data"))
        elif containers_root.is_dir():
            try:
                names = sorted(p.name for p in containers_root.iterdir() if p.is_dir())
            except OSError:
                names = []
            for name in names:
                if WECHAT_BUNDLE_RE.fullmatch(name):
                    targets.append((name, containers_root / name / "Data"))

    seen_source_ids = set()
    results: List[AccountSource] = []
    for bundle_id, container_data in targets:
        for source in _scan_container_v4(bundle_id, container_data, include_hash=include_hash):
            if source.source_id in seen_source_ids:
                continue
            seen_source_ids.add(source.source_id)
            results.append(source)
    return results


def resolve_source(
    sources: Sequence[AccountSource],
    *,
    source_id: Optional[str] = None,
    account_id: Optional[str] = None,
    bundle_id: Optional[str] = None,
) -> AccountSource:
    """Resolve exactly one AccountSource. Never falls back to a default container."""
    if source_id:
        target = validate_source_id(source_id)
        matches = [s for s in sources if s.source_id == target]
        if len(matches) == 1:
            return matches[0]
        raise DeskError(
            "SOURCE_NOT_FOUND",
            f"未找到指定的 source_id ({target})，不会自动切换到其他账号或容器。",
            {"source_id": target, "available_source_ids": [s.source_id for s in sources]},
        )

    if bundle_id is not None:
        bundle_id = validate_bundle_id(bundle_id)

    matches = list(sources)
    if bundle_id is not None:
        matches = [s for s in matches if s.bundle_id == bundle_id]
    if account_id is not None:
        matches = [s for s in matches if s.account_id == account_id]

    if not matches:
        raise DeskError(
            "SOURCE_NOT_FOUND",
            "指定的账号或容器来源不可用，未自动切换到其他同名账号。",
            {"bundle_id": bundle_id, "account_id": account_id},
        )
    if len(matches) > 1:
        candidates = [
            {"source_id": s.source_id, "bundle_id": s.bundle_id, "account_id": s.account_id}
            for s in matches
        ]
        raise DeskError(
            "SOURCE_AMBIGUOUS",
            "存在多个匹配来源（可能是跨容器同名账号），请明确指定 source_id 或 bundle_id。",
            {"bundle_id": bundle_id, "account_id": account_id, "candidates": candidates},
        )
    return matches[0]


def _default_info_reader(app_path: Path) -> Optional[Dict[str, Any]]:
    plist_path = app_path / "Contents" / "Info.plist"
    try:
        with plist_path.open("rb") as fh:
            data = plistlib.load(fh)
        return data if isinstance(data, dict) else None
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None


def parse_running_clients(
    ps_output: str,
    info_reader: Callable[[Path], Optional[Dict[str, Any]]] = _default_info_reader,
) -> List[RunningClient]:
    """Parse `ps -axo pid=,args=` output and map every WeChat PID to its app bundle."""
    found: List[RunningClient] = []
    seen_pids = set()
    for raw_line in ps_output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        if pid in seen_pids:
            continue
        command = parts[1].strip()
        marker = ".app/Contents/MacOS/"
        idx = command.find(marker)
        if idx < 0:
            continue
        app_path_str = command[: idx + 4]
        exe_part = command[idx + len(marker) :].split(" ", 1)[0]
        if not exe_part or "/" in exe_part:
            continue
        # Ignore helper processes inside Frameworks/Helpers
        if ".app/" in app_path_str[:-4]:
            continue
        app_path = Path(app_path_str)
        info = info_reader(app_path)
        if not info:
            continue
        bundle_id = str(info.get("CFBundleIdentifier") or "")
        expected_exe = str(info.get("CFBundleExecutable") or "")
        if not WECHAT_BUNDLE_RE.fullmatch(bundle_id):
            continue
        if expected_exe and exe_part != expected_exe:
            continue
        seen_pids.add(pid)
        found.append(
            RunningClient(
                pid=pid,
                bundle_id=bundle_id,
                app_path=os.path.realpath(app_path_str),
                executable=os.path.realpath(str(app_path / "Contents" / "MacOS" / exe_part)),
            )
        )
    found.sort(key=lambda c: (c.bundle_id, c.pid))
    return found


def discover_running_clients() -> List[RunningClient]:
    """Enumerate all currently running WeChat client instances with PID and bundle ID."""
    proc = subprocess.run(
        ["/bin/ps", "-axo", "pid=,args="],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return []
    return parse_running_clients(proc.stdout)
