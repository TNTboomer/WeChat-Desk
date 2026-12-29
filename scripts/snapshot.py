"""Read one local text archive or closed, readable v4 SQLite snapshot. No client access."""
from pathlib import Path
import argparse
import csv
import ctypes
import ctypes.util
from contextlib import closing
import datetime as dt
import hashlib
import json
import os
import re
import sqlite3
import sys
import tempfile

TZ = dt.timezone(dt.timedelta(hours=8))
MAX_TEXT = 8 * 1024 * 1024
MANIFEST_SCHEMA = 'wechat-desk-manifest/v1'


def _sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def append_log(log_path, event, **fields):
    """Append a metadata-only JSONL log event (never write message bodies or keys)."""
    if not log_path:
        return
    target = Path(log_path)
    target.parent.mkdir(parents=True, exist_ok=True)
    record = dict(
        timestamp=dt.datetime.now(dt.timezone.utc).isoformat(timespec='seconds'),
        event=event,
        **fields,
    )
    with target.open('a', encoding='utf-8') as fh:
        os.chmod(target, 0o600)
        fh.write(json.dumps(record, ensure_ascii=False, sort_keys=True) + '\n')


def _chain_step(prev_hex, row):
    canonical = json.dumps(
        {
            'source': row.get('source', ''),
            'source_id': row.get('source_id', ''),
            'group_ref': row.get('group_ref', ''),
            'server_id': row.get('server_id', ''),
            'local_id': row.get('local_id', ''),
            'time': row.get('time', ''),
            'text_sha256': hashlib.sha256(row.get('text', '').encode('utf-8')).hexdigest(),
        },
        ensure_ascii=False,
        sort_keys=True,
        separators=(',', ':'),
    ).encode('utf-8')
    return hashlib.sha256(prev_hex.encode('ascii') + b'\n' + canonical).hexdigest()


def files(root):
    """Only accept a flat snapshot or contact/ + message/. Reject ambiguous layouts."""
    options = [(root / 'contact.db', root), (root / 'contact/contact.db', root / 'message')]
    options = [(c, p) for c, p in options if c.is_file() or list(p.glob('message_[0-9]*.db'))]
    if len(options) != 1:
        raise ValueError('请选择一份独立备份。未找到目录结构或存在多份来源。')
    contact, folder = options[0]
    parts = sorted(p for p in folder.glob('message_*.db') if re.fullmatch(r'message_\d+\.db', p.name))
    if not contact.is_file() or not parts:
        raise ValueError('需要 contact.db 和至少一个数字消息分库。')
    if any(p.resolve() != p or not p.is_file() for p in [contact, *parts]):
        raise ValueError('备份含链接或缺少文件。')
    nums = sorted(int(p.stem.split('_')[1]) for p in parts)
    if nums != list(range(len(parts))):
        raise ValueError('消息分库编号不连续，请检查完整性。')
    return [contact, *parts]


def state(paths):
    result = []
    for path in paths:
        for suffix in ('-wal', '-journal'):
            extra = Path(str(path) + suffix)
            if extra.is_symlink() or (extra.exists() and extra.stat().st_size):
                raise ValueError('检测到事务日志。只支持已关闭、独立且完整的静态备份。')
        st = path.stat()
        if st.st_size == 0:
            raise ValueError('备份中有空库。')
        with path.open('rb') as f:
            if f.read(16) != b'SQLite format 3\0':
                raise ValueError('不是可直接读取的 SQLite 备份。未尝试解密。')
        result.append((path, st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns))
    return result


def open_db(path):
    db = sqlite3.connect(path.as_uri() + '?mode=ro&immutable=1', uri=True)
    db.execute('pragma query_only=on')
    db.execute('pragma trusted_schema=off')
    db.execute('pragma temp_store=memory')
    return closing(db)


def body(value):
    if isinstance(value, bytes):
        if value.startswith(b'\x28\xb5\x2f\xfd'):
            if not hasattr(body, 'lib'):
                path = ctypes.util.find_library('zstd')
                if not path and Path('/opt/homebrew/lib/libzstd.dylib').is_file():
                    path = '/opt/homebrew/lib/libzstd.dylib'
                if not path:
                    raise ValueError('检测到压缩文本，需要系统 libzstd。没有输出不完整文件。')
                lib = ctypes.CDLL(path)
                lib.ZSTD_decompress.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t]
                lib.ZSTD_decompress.restype = ctypes.c_size_t
                body.lib = lib
                body.buf = ctypes.create_string_buffer(MAX_TEXT)
            size = body.lib.ZSTD_decompress(body.buf, MAX_TEXT, value, len(value))
            if size > MAX_TEXT:
                raise ValueError('压缩消息损坏或超过 8 MiB。')
            value = body.buf[:size]
        value = value.decode('utf-8')
    if not isinstance(value, str) or not value.strip():
        raise ValueError('消息内容缺失，导出已停止。')
    return value


def messages(paths, label, match, contacts, start, stop, stats, newest=False, source_id=''):
    stats['duplicates'] = 0
    stats['shards'] = []
    targets = {}
    with open_db(paths[0]) as db:
        for user, remark, nick in db.execute('select username,remark,nick_name from contact'):
            if not user or (not contacts and not user.endswith('@chatroom')):
                continue
            if match.casefold() not in ((remark or '')+' '+(nick or '')).casefold():
                continue
            ref = hashlib.md5(user.encode()).hexdigest()
            targets['Msg_'+ref] = (ref, remark or nick or '未命名会话', user.endswith('@chatroom'))
    seen = {}
    for part in paths[1:]:
        shard_stat = dict(
            name=part.name,
            size_bytes=part.stat().st_size,
            sha256=_sha256_file(part),
            matched_count=0,
            min_time_iso=None,
            max_time_iso=None,
            status='ok',
        )
        with open_db(part) as db:
            tables = {t for t, in db.execute("select name from sqlite_master where type='table'")}
            for t in sorted(tables & targets.keys()):
                ref, name, is_group = targets[t]
                sql = (f'select server_id,local_id,create_time,message_content from "{t}" '
                       'where local_type=1 and create_time>=? and create_time<? order by create_time,local_id')
                if newest:
                    sql = sql.split(" order by ")[0] + " order by create_time desc,local_id desc limit 50"
                for sid, lid, ts, raw in db.execute(sql, (start, stop)):
                    text = re.sub(r'^[a-zA-Z0-9_@.-]{1,90}:\r?\n', '', body(raw), count=1) if is_group else body(raw)
                    if not text.strip():
                        raise ValueError('群文本缺少正文。')
                    key = (ref, sid) if sid else (ref, lid, ts)
                    digest = hashlib.sha256(text.encode()).digest()
                    if key in seen:
                        if seen[key] != (ts, digest):
                            raise ValueError('同编号消息内容冲突，请检查备份。')
                        stats['duplicates'] += 1
                        continue
                    seen[key] = (ts, digest)
                    iso = dt.datetime.fromtimestamp(ts, TZ).isoformat()
                    shard_stat['matched_count'] += 1
                    if shard_stat['min_time_iso'] is None or iso < shard_stat['min_time_iso']:
                        shard_stat['min_time_iso'] = iso
                    if shard_stat['max_time_iso'] is None or iso > shard_stat['max_time_iso']:
                        shard_stat['max_time_iso'] = iso
                    row = dict(source=label.strip(), group=name, group_ref=ref,
                               time=iso, text=text, server_id=str(sid or ''), local_id=str(lid))
                    if source_id:
                        row['source_id'] = source_id
                    yield row
        stats['shards'].append(shard_stat)


def archive_rows(path):
    """UTF-8 text archives only. Never open another path named by a record."""
    with path.open('r', encoding='utf-8-sig', newline='') as f:
        ext = path.suffix.lower()
        if ext == '.csv':
            reader = csv.DictReader(f)
            if not reader.fieldnames or len(set(reader.fieldnames)) != len(reader.fieldnames):
                raise ValueError('CSV 表头为空或重复。')
            yield from reader
        elif ext == '.json':
            data = json.load(f)
            if not isinstance(data, list):
                raise ValueError('JSON 必须是消息数组。')
            yield from data
        elif ext in ('.jsonl', '.ndjson'):
            for line in f:
                if line.strip():
                    yield json.loads(line)
        else:
            raise ValueError('请选择 CSV、JSON 或 JSONL 文件。')


def read_archive(path, match, start, stop, stats, expected=()):
    identity, seen = None, {}
    stats['duplicates'] = 0
    for index, raw in enumerate(archive_rows(path), 1):
        if not isinstance(raw, dict) or None in raw:
            raise ValueError('第 %d 条记录格式错误。' % index)

        def field(*names):
            for key in names:
                if key not in raw:
                    continue
                v = raw[key]
                if v is None:
                    return ''
                if type(v) not in (str, int):
                    raise ValueError('第 %d 条字段类型错误。' % index)
                return str(v)
            return ''

        source = field('source', '导出账号名称').strip()
        owner = field('account', '导出账号内部标识').strip()
        if not (source or owner):
            raise ValueError('缺少来源标识，不能核对账号。')
        if identity is not None and identity != (source, owner):
            raise ValueError('文件混合了多个来源或账号，已停止读取。')
        identity = source, owner
        if expected and source not in expected:
            raise ValueError('文件来源与当前客户端标签不一致。请在独立阅档中核对，不要改写来源。')
        name = field('group', '会话名称', 'conversation').strip()
        ref = field('group_ref', '会话内部标识', 'session_id')
        t = field('time', 'ISO8601时间', '完整本地时间').strip()
        if not name or not re.match(r'^\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d', t):
            raise ValueError('第 %d 条缺少会话或时间。' % index)
        try:
            dtm = dt.datetime.fromisoformat(t[:-1]+'+00:00' if t.endswith('Z') else t)
        except ValueError:
            raise ValueError('第 %d 条时间无效。' % index) from None
        if dtm.tzinfo is None:
            dtm = dtm.replace(tzinfo=TZ)
        when = dtm.astimezone(TZ).isoformat()
        if match.casefold() not in name.casefold() or not start <= dtm.timestamp() < stop:
            continue
        kind = field('kind', '类型', 'local_type') or '文本'
        if kind.casefold() not in ('1', '文本', 'text', '文字', '文本消息'):
            continue
        text = field('text', '内容')
        if not text.strip():
            continue
        sender = field('sender', '发送者')
        sid, lid = field('server_id','服务端消息ID'), field('local_id','本地消息ID')
        key = None
        if sid not in ('','0'):
            key = ('server',sid)
        elif lid not in ('','0'):
            key = ('local',lid,when)
        if key:
            key = (ref or name, key)
            signature = when, sender, hashlib.sha256(text.encode()).digest()
            if key in seen:
                if seen[key] != signature:
                    raise ValueError('相同消息编号的内容冲突。')
                stats['duplicates'] += 1
                continue
            seen[key] = signature
        yield dict(source=source, account=owner, group=name, group_ref=ref, time=when,
                   kind=kind, sender=sender, text=text, server_id=sid, local_id=lid)
    if identity is None:
        raise ValueError('导出文件为空，未取得消息。')


def archive_state(path):
    st = path.stat()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


def checked_records(root, label, match, contacts, start, stop, stats, newest, expected, source_id=''):
    if root.is_file():
        before = archive_state(root)
        try:
            yield from read_archive(root, match, start, stop, stats, expected)
        except (UnicodeError, json.JSONDecodeError, csv.Error) as exc:
            raise ValueError('导出文件格式错误，请核对 UTF-8 编码与文件内容。') from exc
        if archive_state(root) != before or root.is_symlink():
            raise ValueError('文件在读取期间发生变化，请重新读取。')
        stats.setdefault('shards', [dict(
            name=root.name,
            size_bytes=root.stat().st_size,
            sha256=_sha256_file(root),
            matched_count=None,
            min_time_iso=None,
            max_time_iso=None,
            status='archive_file',
        )])
    else:
        paths = files(root)
        before = state(paths)
        yield from messages(paths, label, match, contacts, start, stop, stats, newest=newest, source_id=source_id)
        if state(files(root)) != before:
            raise ValueError('读取期间来源变化，请重新读取。')


def recent(root, label, match='', contacts=False, expected=()):
    import heapq
    if root.is_symlink() or not label.strip():
        raise ValueError('请选择单份可读目录。')
    root = root.resolve(strict=True)
    rows = checked_records(root, label, match, contacts, 0, 253402264800, {}, True, expected)
    def previews():
        for row in rows:
            if len(row['text']) > 1500:
                row['text'] = row['text'][:1500] + '…'
            yield row
    return heapq.nlargest(50, previews(), key=lambda r: (
        dt.datetime.fromisoformat(r['time']), int(r['local_id']) if r['local_id'].isdigit() else 0))


def export(root, label, output, match='', since=None, until=None, contacts=False, report=None, expected=(),
           source_id='', bundle_id='', manifest_path=None, log_path=None):
    if root.is_symlink():
        raise ValueError('请直接选择备份目录。')
    root = root.resolve(strict=True)
    if not (root.is_dir() or root.is_file()) or not label.strip() or len(label) > 80:
        raise ValueError('请选择目录，并提供 1 至 80 字的来源名称。')
    output = output.absolute()
    if output.exists() or output.is_symlink():
        raise ValueError('输出已存在，请换一个文件名。')
    if output.suffix.lower() != '.jsonl' or root in output.resolve().parents:
        raise ValueError('请在源目录外指定 .jsonl 文件。')
    if since and until and since > until:
        raise ValueError('起始日期晚于结束日期。')
    if manifest_path is not None:
        manifest_path = Path(manifest_path).absolute()
        if manifest_path.exists() or manifest_path.is_symlink():
            raise ValueError('清单文件已存在，请换一个文件名。')
    start = int(dt.datetime.combine(since, dt.time(), TZ).timestamp()) if since else 0
    stop = int(dt.datetime.combine(until, dt.time(), TZ).timestamp()) + 86400 if until else 253402264800
    stats, count = {}, 0
    earliest, latest = '', ''
    chain_head = '0' * 64
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / 'data'
        with stage.open('x', encoding='utf-8') as out:
            os.chmod(stage, 0o600)
            for row in checked_records(root, label, match, contacts, start, stop, stats, False, expected, source_id=source_id):
                out.write(json.dumps(row, ensure_ascii=False)+'\n')
                count += 1
                when = row['time']
                if not earliest or when < earliest:
                    earliest = when
                if not latest or when > latest:
                    latest = when
                chain_head = _chain_step(chain_head, row)
                if report is not None:
                    report['latest'] = max(report.get('latest', ''), when)
        if not count:
            raise ValueError('未找到匹配的会话文本。没有生成空结果。')
        os.link(stage, output)

    if report is not None:
        report['earliest'] = earliest
        report['latest'] = latest
        report['chain_head_sha256'] = chain_head
        report['shards'] = stats.get('shards', [])

    if manifest_path is not None:
        uncovered = ['仅包含文本消息 (local_type=1)']
        if not contacts:
            uncovered.append('未包含非群会话（未启用 --contacts）')
        if match:
            uncovered.append(f'已按会话关键词筛选: {match}')
        if since or until:
            uncovered.append(f'已按日期范围筛选: {since.isoformat() if since else "*"} ~ {until.isoformat() if until else "*"}')
        manifest = {
            'schema': MANIFEST_SCHEMA,
            'generated_at': dt.datetime.now(dt.timezone.utc).isoformat(timespec='seconds'),
            'source': {
                'source_id': source_id or None,
                'bundle_id': bundle_id or None,
                'input_path': str(root),
                'input_kind': 'archive_file' if root.is_file() else 'plaintext_snapshot',
                'label': label.strip(),
            },
            'shards': stats.get('shards', []),
            'coverage': {
                'since': since.isoformat() if since else None,
                'until': until.isoformat() if until else None,
                'group_filter': match or None,
                'contacts_included': bool(contacts),
                'exported_count': count,
                'duplicates_removed': stats.get('duplicates', 0),
                'earliest_time_iso': earliest or None,
                'latest_time_iso': latest or None,
                'uncovered_reasons': uncovered,
            },
            'output': {
                'path': str(output),
                'size_bytes': output.stat().st_size,
                'sha256': _sha256_file(output),
            },
            'integrity': {
                'chain_algorithm': 'SHA-256(previous_record_hash + canonical_row)',
                'chain_head_sha256': chain_head,
            },
        }
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + '\n', encoding='utf-8')
        os.chmod(manifest_path, 0o600)
        if report is not None:
            report['manifest_path'] = str(manifest_path)

    append_log(
        log_path,
        'export_completed',
        source_id=source_id or None,
        bundle_id=bundle_id or None,
        input_path=str(root),
        exported_count=count,
        duplicates_removed=stats.get('duplicates', 0),
        latest_time_iso=latest or None,
        manifest_path=str(manifest_path) if manifest_path else None,
    )
    return count, stats['duplicates']


def main():
    p = argparse.ArgumentParser(description='从单一 CSV、JSON、JSONL 或可读 SQLite 静态备份导出文本，日期按北京时间计算。')
    p.add_argument('directory', type=Path)
    p.add_argument('--source', required=True, help='自定义来源名称，请勿填入密码等隐私信息')
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument('--output', type=Path)
    mode.add_argument('--recent', action='store_true', help='只在标准输出预览最近 50 条文本')
    p.add_argument('--group', default='', help='仅匹配会话名称或备注中含此词的群')
    p.add_argument('--expect-source', action='append', default=[])
    p.add_argument('--source-id', default='', help='绑定来源唯一 ID（写入输出与清单）')
    p.add_argument('--bundle-id', default='', help='来源客户端 Bundle ID（写入清单）')
    p.add_argument('--manifest', type=Path, default=None, help='导出配套 provenance/覆盖范围清单路径')
    p.add_argument('--write-manifest', action='store_true', help='在输出文件旁生成 .manifest.json 清单')
    p.add_argument('--log-file', type=Path, default=None, help='追加结构化 JSONL 诊断日志（不含聊天正文或密钥）')
    p.add_argument('--contacts', action='store_true', help='同时包含联系人表中可匹配的非群会话')
    p.add_argument('--since', type=dt.date.fromisoformat)
    p.add_argument('--until', type=dt.date.fromisoformat)
    a = p.parse_args()
    os.umask(0o077)
    try:
        if a.recent:
            rows = recent(a.directory, a.source, a.group, a.contacts, a.expect_source)
            append_log(a.log_file, 'preview_completed', input_path=str(a.directory), preview_count=len(rows))
            print(json.dumps(rows))
            return
        manifest_path = a.manifest
        if manifest_path is None and a.write_manifest:
            manifest_path = a.output.with_suffix(a.output.suffix + '.manifest.json')
        report = {}
        n, dup = export(
            a.directory, a.source, a.output, a.group, a.since, a.until, a.contacts, report, a.expect_source,
            source_id=a.source_id, bundle_id=a.bundle_id, manifest_path=manifest_path, log_path=a.log_file,
        )
        suffix = f' 清单 {report["manifest_path"]}' if report.get('manifest_path') else ''
        print(f'已保存 {n} 条文本，最新 {report["latest"]}，去重 {dup} 条。{suffix}')
    except (ValueError, sqlite3.Error, OSError, OverflowError) as e:
        reason = str(e) if type(e) is ValueError else '请检查目录权限、SQLite 结构、文本编码及输出位置。'
        append_log(a.log_file, 'operation_failed', input_path=str(a.directory), error_type=type(e).__name__, reason=reason)
        print('导出未完成。' + reason, file=sys.stderr)
        sys.exit(2)


if __name__ == '__main__':
    main()
