# WeChat Desk

> **一座拥有苹果原生意蕴的本地私人微信记忆馆 · 带隐私闸门的 AI 入口 · 优雅可控的分身工作台。**

WeChat Desk **2.0** 是一款轻盈、零外置依赖、100% 本地离线的原生 macOS 应用（SwiftUI Liquid Glass + 内嵌 `SQLCipher` / `libzstd` + 插座式模块化核心）。即使微信未来升级，已经归档的历史记录依然可以完整阅读、毫秒级搜索、生成回顾并安全连接 AI。

---

## 2.0 四栏原生体验

| 一级导航 | 定位 | 核心亮点 |
| :--- | :--- | :--- |
| **对话** | 高频主舞台 | `⌘K` 全局记忆搜索（支持 `from:`、`in:`、`type:`、`since:`）；富卡片告别 XML 乱码；`⌘⇧C` 正文 PII 脱敏复制 |
| **记忆** | 温润的个人回顾 | GitHub 风格活跃热力图、24 小时节奏、聊天人格徽章、那年今日、纯离线 SVG 词云与深浅色 HTML 报告 |
| **分身** | 可控的多开工作台 | 一键多开与新建分身；`CloneKit` 支持本机 10 年持久自签名证书与固定 DR（告别每次重签重置 TCC 权限） |
| **AI 闸门** | 本地隐私防火墙 | 实时脱敏预览、作用域白名单、越权审批弹窗、菜单栏一键熔断开关与完整调用审计日志 |

左下角固定 **统一数据源胶囊**：随时切换本机金库、导入与合并历史备份（3.x / 4.x / JSONL / CSV / JSON），或一键进入内置 **5,000 条合成演示档案（`--demo`）** 零隐私体验。偏好设置回归标准 **`⌘,`** 窗口。

---

## 隐私与四级安全边界

1. **L1 密钥隔离**：加密主密钥仅存 macOS Keychain（`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`）。
2. **L2 加密档案与索引**：本地 `search_index.db` 使用 SQLCipher 256-bit Raw Key 加密；数据目录自动排除 **Time Machine** 备份并写入 `.metadata_never_index` 禁用 Spotlight 索引。
3. **L3 临时副本抓完即焚**：抓钥临时副本采用 APFS `clonefile(2)` 零拷贝创建，结束后在 `defer`/`finally` 中立即清理，启动时自动清扫遗留孤儿目录。
4. **L4 明文导出提示**：用户主动导出的 HTML / Markdown 文件明确标注为独立明文副本。

- **MCP 2.0（`Sockets/PIIMCP/mcp2_server.py`）**：提供 `search_memory`、`extract_commitments_and_artifacts`、`build_context` 三个高密度记忆工具，默认强制执行身份证（Mod 11-2）、银行卡（Luhn）、手机号、邮箱、凭据 URL 脱敏并附带 `evidence_ref`；触发状态栏熔断后立即拦截所有调用。

> **诚实边界说明**：WeChat Desk 不绕过 macOS TCC，不修改官方 `/Applications/WeChat.app`，也不承诺“永久免重签”或“永不封号”。涉及系统权限与版本兼容均提供匿名诊断命令 `desk_cli.py doctor --anon`。

---

## 快速构建、测试与体验

```bash
# 运行 Swift、Golden Corpus（52 条合成 XML 契约）、Python、Socket 与 Node 全部测试
./scripts/test.sh

# 构建并内嵌 libsqlcipher / libcrypto / libzstd（@rpath 改写）
./scripts/build.sh

# 零隐私体验 5,000 条模拟对话
"dist/WeChat Desk.app/Contents/MacOS/WeChatDesk" --demo
```

---

## 工程与插座式矩阵

- `Sources/Core/`：安全、APFS、Keychain、SQLCipher、流式 `WeChatXMLParser`、CJK FTS5、PII 脱敏、AI 闸门与 `--demo` 合成生成器（零 SwiftUI 依赖）
- `Sockets/ArchiveCore/`：跨版本合并与离线 HTML 报告插座边界
- `Sockets/CloneKit/`：本机持久自签名证书与 DR 锁定（`persistent_signer.py`）
- `Sockets/PIIMCP/`：隐私闸门保护的 MCP 2.0 协议服务（`mcp2_server.py`）
- `Packaging/bundle_frameworks.sh`：内嵌动态库与 `@rpath` 校验

更多文档：[ARCHITECTURE.md](ARCHITECTURE.md) · [docs/ADR-v2.0.md](docs/ADR-v2.0.md) · [SECURITY.md](SECURITY.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [CHANGELOG.md](CHANGELOG.md)

---

## 许可

本项目独立开发，与腾讯及微信官方无任何关联。参考 [wechat-exporter](https://github.com/liangyeshier/wechat-exporter)（见 [THIRD_PARTY_LICENSE](THIRD_PARTY_LICENSE)），基于 [MIT 许可](LICENSE) 开源。
