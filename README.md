# WeChat Desk

> **把分散在多台电脑、多个微信里的对话，温柔地收回到一只轻巧的原生 macOS 玻璃盒子里。**

WeChat Desk **1.0** 是一款专为 macOS 打造的原生微信工具箱（SwiftUI + 零依赖 Python 3）。它不臃肿、不联网、不篡改官方微信客户端，却能让你在一个安静、通透、带一点极客幽默感的界面里完成：

**一键多开与分身续签 · 多账号严格隔离解密 · 昵称与富卡片极速阅读 · 活跃热力图与年度/季度/多年词云报告 · 跨设备备份智能合并 · 只读 AI（MCP）出口。**

---

## 为什么做 WeChat Desk？

很多人同时用着工作号和个人号，也可能在旧 Mac、Windows 或不同版本的微信里存下过几份零散备份。过去想翻一段聊天记录，往往会卡在三件小事上：

1. **多账号串号**：同名账号跨容器存放时，普通导出器容易把密钥或缓存混在一起。
2. **软件笨重难用**：为了读几句聊天记录，不得不打开几百 MB 的重型客户端，界面还写满让人困惑的工程术语。
3. **回忆锁在文件夹里**：想看看自己的聊天作息、做一份年度回顾、合并旧电脑备份，或者把一段讨论脱敏交给 AI 总结，缺乏顺手的出口。

WeChat Desk 选择了一条更克制的路——**轻原生、强隔离、重直觉、有一点幽默感**。主界面遵循 macOS 26 **Liquid Glass** 液态玻璃质感（macOS 13–15 自动平滑回退至毛玻璃），打开就能看懂。

---

## 1.0 亮点一览

- **原生液态玻璃界面**：浮层五栏侧边栏、通透聊天气泡、日期分隔胶囊、徽章头像，支持 `⌘⇧P` 一键隐私打码、`⌘F` 瞬时搜消息。
- **进程内 SQLite3 极速读取**：按分库批量扫描（每个 `.db` 仅打开一次，较逐表打开提速数十倍），配合 `libzstd` 解压与真 SQL 分页，几十万条消息也能顺滑翻阅。
- **富卡片告别 XML 乱码**：自动解析引用回复、文件、链接、合并转发、小程序、红包、转账与拍一拍/撤回等系统提示，以原生卡片和胶囊清爽呈现；导出、词云与 MCP 同步去噪。
- **真实昵称与自定义备注**：自动解析本人昵称与联系人备注，也支持为每个账号单独重命名。
- **有一点极客趣味的「回顾」与 1.0 报告**：
  - 原生 **GitHub 风格活跃热力图**、24 小时节奏柱状图、消息构成比例条与「那年今日」回顾卡片。
  - 根据真实聊天节奏解锁 **聊天人格徽章**（如 `🌙 深夜思想家`、`🔥 连续签到传奇`、`📡 信号发射塔`、`⚖️ 双向奔赴派`）与 **打字量折算彩蛋**（如 `约 2.4 本《小王子》`）。
  - 一键生成 **年度 / 季度 / 多年 / 全部** 单文件 HTML 报告：自带纯 SVG 词云 + SVG 热力图 + 自动深浅色适配，零外部 CDN（以及一个给好奇开发者的 `console.log` 小彩蛋）。
- **一键多开 + 分身创建与安全续签**：自动分配 `WeChatN.app` 与独立 `com.tencent.xinWeChatN` 标识，支持后台签名健康提醒与一键续签；**官方 `/Applications/WeChat.app` 永远受到保护，不会被修改或重签**。
- **跨设备 / 跨版本智能合并**：自动识别 WeChat 3.x / 4.x（Mac / Windows 平铺、分目录、`db_storage`）与 JSONL / CSV / JSON 导出文件，智能去重；遇到内容冲突时显式标记并保留双方副本，绝不静默丢数据。
- **只读 AI 出口与 MCP 服务**：对话页 `⌘⇧C` 一键复制 Markdown 给 AI（支持脱敏）；设置页一键复制本地只读 MCP 配置，并提供组件健康「体检」圆点。

---

## 对比一览

| 能力 | 传统命令行导出器 | 重型跨平台客户端 | **WeChat Desk 1.0** |
| :--- | :---: | :---: | :---: |
| 原生 macOS 液态玻璃体验 | — | 较重（Electron 等） | **原生 SwiftUI** |
| 跨容器同名账号严格隔离 | 易串号 | 视实现而定 | **`source_id` + `salt` 双重隔离** |
| 运行中微信 WAL 最新消息 | 常需退出微信 | 视实现而定 | **私有临时快照安全读取** |
| 引用 / 文件 / 链接富卡片 | 常显示原始 XML | 支持 | **原生卡片 + 导出同步去噪** |
| 一键分身创建与安全续签 | — | — | **内置（不改原版）** |
| 跨 PC / 3.x / 4.x 智能合并 | — | 少见 | **支持并保留冲突** |
| 热力图 / 词云 / 人格徽章报告 | — | 部分支持 | **原生面板 + 离线 HTML** |
| 只读本地 MCP 接口 | — | — | **零依赖内置** |

---

## 30 秒快速上手

### 环境要求

- **系统**：macOS 13 或更高版本（macOS 26+ 自动启用原生 Liquid Glass）
- **组件**：系统 Python 3 与 Apple Command Line Tools；实时解密建议安装：

```bash
brew install sqlcipher zstd
```

### 从源码构建

```bash
git clone https://github.com/TNTboomer/WeChat-Desk.git
cd WeChat-Desk
./scripts/build.sh
open "dist/WeChat Desk.app"
```

> 应用采用本机临时签名（ad-hoc），尚未通过 Apple 公证。在 [Releases](https://github.com/TNTboomer/WeChat-Desk/releases/tag/v1.0.0) 下载后若遇系统提示，可右键打开，或在终端执行 `./scripts/build.sh` 本地构建。

### 首次使用三步走

1. 打开 **系统设置 → 隐私与安全性 → 完全磁盘访问权限**，勾选 **WeChat Desk**。
2. 切到「**聊天**」，选中账号并点击「**一键解密**」（首次授权仅短暂重启该目标微信，其他微信保持在线）。
3. 切到「**回顾**」看看你的热力图、聊天人格和「那年今日」，顺手导出一份年度词云报告。

---

## 连接 AI 工具（只读 MCP）

在「**设置 → 连接 AI 工具**」点击「**复制配置**」，粘贴到 Codex / Claude Code 等 MCP 客户端即可：

```json
{
  "mcpServers": {
    "wechat-desk": {
      "command": "/usr/bin/python3",
      "args": ["-I", "-B", "/Applications/WeChat Desk.app/Contents/Resources/mcp_server.py"]
    }
  }
}
```

提供 4 个严格只读工具：`list_accounts`、`list_conversations`、`search_messages`、`get_stats`。MCP 服务**永不接触**加密密钥或运行中的微信原库，仅检索已解密的本地缓存。

命令行也内置了健康检查：

```bash
/usr/bin/python3 -I -B "/Applications/WeChat Desk.app/Contents/Resources/desk_cli.py" doctor
```

---

## 工程结构（教科书式精简）

项目保持零重型依赖，核心逻辑与界面完全分层，方便任何人快速上手或二次开发。详见 [ARCHITECTURE.md](ARCHITECTURE.md)：

```text
Sources/
├── Core/     # 纯逻辑与 SQLite3 数据层（无 SwiftUI 依赖，可独立单测）
├── Theme/    # macOS 26 Liquid Glass 原语（含 macOS 13–15 回退）
└── Views/    # 薄视图层：App / Chat / Insights / Merge / Archive / Help
scripts/      # 零依赖 Python 3 后端（注册、密钥、解密、解析、报告、合并、MCP）
Tests/        # Swift 单测 + Python 回归 + Node 阅档测试（全合成数据）
```

---

## 隐私与安全承诺

1. **绝不修改原始数据**：所有扫描、备份与解密都在私有 `0600` 临时快照中完成，不会向微信原始数据库写入或残留 `-wal` / `-shm`。
2. **严格账号与密钥隔离**：以 `source_id = sha256(bundle_id + "\0" + realpath(account_dir))[:16]` 作为唯一身份，彻底杜绝同名账号跨容器串号。
3. **100% 本地离线**：零遥测、零埋点、零远端服务，生成的 HTML 报告没有任何外部链接或字体 CDN。
4. **日志最小化**：本地诊断日志仅记录元数据与状态，**永不写入消息正文、昵称或密钥**。
5. **不碰官方原版**：分身创建与续签默认拒绝修改 `/Applications/WeChat.app`。

---

## 测试与文档

```bash
./scripts/test.sh
```

更多文档：[ARCHITECTURE.md](ARCHITECTURE.md) · [CHANGELOG.md](CHANGELOG.md) · [EXPORT-WORKFLOW.md](EXPORT-WORKFLOW.md) · [docs/UPGRADE-0.3.md](docs/UPGRADE-0.3.md)

---

## 致谢与许可

请仅处理本人有权访问的数据，妥善保管导出的明文文件；提交 Issue 时请勿附上真实聊天记录、昵称或账号信息。

本项目独立开发，与腾讯及微信官方无任何关联。感谢开源社区的启发与参考：
- [wechat-exporter](https://github.com/liangyeshier/wechat-exporter)（v0.2.2 CSV 格式与 v4 数据结构参考，见 [THIRD_PARTY_LICENSE](THIRD_PARTY_LICENSE)）
- [Moect](https://github.com/mofan6/Moect)（macOS 密钥抓取思路参考）
- [WeFlow](https://github.com/hicccc77/WeFlow) 与 [WeChatTweak](https://github.com/sunnyyoung/WeChatTweak)（产品交互与多开体验灵感）

> *Made with ☕, Swift, and a healthy paranoia about privacy.*

本项目基于 [MIT 许可](LICENSE) 开源。
