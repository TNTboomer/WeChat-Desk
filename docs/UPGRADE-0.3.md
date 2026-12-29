# WeChat Desk 0.3.0 升级说明

本次升级针对 `wechat-exporter v0.2.2` 在双客户端场景下的根因缺陷，重构了来源身份、密钥隔离、缓存命名、错误分类、导出溯源和运行日志。

## 解决了哪些根因

| 原版缺陷 | 0.3.0 修复 |
|---|---|
| 单容器硬编码 `com.tencent.xinWeChat` | `source_registry.py` 扫描所有 `com.tencent.xinWeChat*` 容器并生成唯一 `source_id` |
| 同名账号跨容器回退默认容器 | `resolve_source()` 在歧义时抛 `SOURCE_AMBIGUOUS`、缺失时抛 `SOURCE_NOT_FOUND` |
| `message_*.db` 把 fts/resource 算进分库数 | 精确正则 `^message_\d+\.db$` 区分数字消息分库与辅助库 |
| 扁平 `keys.json` + `basename`/`*` 回退 + 全局“已就绪” | `keystore.py` 按 `<source_id>.json` 隔离存储，只允许精确 `salt_hex` 命中，并逐账号逐分库审计 |
| `decrypted/<account_id>/<basename>` 跨容器覆盖 | `sqlcipher_bridge.py` 输出到 `cache/<source_id>/` 并写 `cache_meta.json` |
| `pkill -TERM -x WeChat` 与按进程名附加 LLDB | `lldb_capture_pid.py` 强制 `--pid` + 可执行路径校验，按 PID 精确附加 |
| 吞掉 `read_salt` 异常、单分库失败静默忽略、混叠报错 | 结构化 `DeskError` 错误码区分 `SALT_UNREADABLE`、`DB_EMPTY`、`KEY_MISSING`、`KEY_WRONG`、`KEY_SCOPE_MISMATCH`、`PARTIAL_SHARD_FAILURE` |
| 导出无来源指纹、无分库覆盖范围与最新时间 | `snapshot.py --write-manifest` 生成 `.manifest.json`（含分库 SHA-256、时间范围、未覆盖原因、哈希链） |
| 仅内存 35 条活动记录 | `DeskLog` 与 `--log-file` 持久化元数据 JSONL 日志（绝不记录聊天正文或密钥） |

## 命令行快速用法

```sh
# 1. 列出跨容器全部账号与逐库密钥审计状态
python3 -I -B scripts/desk_cli.py sources

# 2. 枚举全部运行中的微信客户端 PID 与 Bundle ID
python3 -I -B scripts/desk_cli.py running

# 3. 检查某个 source_id 的密钥状态
python3 -I -B scripts/desk_cli.py audit --source-id <16位source_id>

# 4. 解密到按 source_id 隔离的缓存目录（需要本机 libsqlcipher）
python3 -I -B scripts/desk_cli.py decrypt --source-id <16位source_id> --library /path/to/libsqlcipher.dylib

# 5. 导出 JSONL + 配套 .manifest.json + JSONL 运行日志
python3 -I -B scripts/desk_cli.py export --source-id <16位source_id> --contacts --output out.jsonl --log-file desk.jsonl
```

## 验证命令

```sh
./scripts/test.sh
./scripts/build.sh
```
