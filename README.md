# WeChat Desk

> **把分散在多台电脑、多个微信里的对话，温柔地收回到一只轻巧的原生 macOS 玻璃盒子里。**

WeChat Desk 是一款专为 macOS 打造的原生微信工具箱（SwiftUI + 零依赖 Python 3）。它不臃肿、不联网、不篡改官方微信客户端，让你在一个安静、直观的桌面界面里完成：**一键多开与分身续签、多账号严格隔离解密、昵称级极速阅读、年度/季度/多年词云报告、跨设备备份智能合并，以及只读连接 AI（MCP）。**

---

## 为什么做 WeChat Desk？

很多人同时拥有工作号与个人号，也可能在旧 Mac、Windows 电脑或不同版本的微信里存下过几份零散的备份。过去想翻找一段聊天记录，往往会遇到三件事：

1. **多账号串号**：同名账号目录跨容器存放时，普通导出工具容易把密钥或缓存混在一起。
2. **软件笨重难用**：为了读几句聊天记录，不得不打开数百 MB 的重型框架应用，界面还写满让人困惑的工程术语。
3. **回忆锁在文件夹里**：想做一次年度回顾、合并旧电脑备份，或把一段讨论整理给 AI 总结，缺乏顺手的出口。

WeChat Desk 选择了一条更克制的路——**轻原生、强隔离、重直觉、留出口**。主界面遵循 macOS 26 **Liquid Glass** 液态玻璃质感（在 macOS 13–15 上自动平滑回退至毛玻璃材质），打开就能看懂，不堆砌多余的说明文字。

---

## 0.6.0 核心亮点

- **原生液态玻璃界面**：浮层侧边栏、通透聊天气泡、统一色相徽章头像，支持 `⌘⇧P` 一键隐私打码，方便截屏或演示。
- **进程内 SQLite3 极速读取**：预览聊天记录不再反复启动子进程或重复计算全库哈希；配合 `libzstd` 解压与真 SQL 分页，切换会话几乎零卡顿。
- **真实昵称与自定义备注**：自动解析 `contact.db` 中的本人昵称、微信号与联系人备注，也支持为每个账号单独重命名，告别冷冰冰的 `wxid_`。
- **一键多开 + 分身创建与续签**：支持扫描并一键启动多份独立微信；内置「新建分身」与安全「续签」（仅作用于分身应用，绝不修改官方原版 `/Applications/WeChat.app`）。
- **年度 / 季度 / 多年回忆报告**：应用内原生 Swift Charts 展示 24 小时作息、近期活跃趋势与「那年今日」；一键生成**纯离线、自带 SVG 词云**的玻璃质感 HTML 报告，无任何外部 CDN 请求。
- **跨设备 / 跨版本智能合并**：自动识别 WeChat 3.x / 4.x（Mac / Windows 平铺、分目录、`db_storage`）以及 JSONL / CSV / JSON 导出文件，智能去重；遇到内容冲突时显式标记并同时保留，绝不静默丢数据。
- **只读 AI 出口与 MCP 服务**：对话页一键「复制给 AI」（`⌘⇧C`，可选自动脱敏）；设置页一键复制本地只读 MCP 配置，让 Codex、Claude Code 等工具安全检索**已解密**的本地缓存。

---

## 对比一览

| 能力 | 传统命令行导出器 | 重型跨平台客户端 | **WeChat Desk 0.6.0** |
| :--- | :---: | :---: | :---: |
| 原生 macOS 液态玻璃体验 | — | 较重（Electron 等） | **原生 SwiftUI** |
| 跨容器同名账号严格隔离 | 易串号 | 视实现而定 | **`source_id` + `salt` 双重隔离** |
| 运行中微信 WAL 最新消息 | 常需退出微信 | 视实现而定 | **私有临时快照安全读取** |
| 增量解密跳过未变化分库 | 少见 | 部分支持 | **支持** |
| 一键分身创建与安全续签 | — | — | **内置（不改原版）** |
| 跨 PC / 3.x / 4.x 智能合并 | — | 少见 | **支持并保留冲突** |
| 纯离线年度/季度/多年词云报告 | — | 部分支持 | **原生图表 + SVG 报告** |
| 只读本地 MCP 接口 | — | — | **零依赖内置** |

---

## 30 秒快速上手

### 环境要求

- **系统**：macOS 13 或更高版本（macOS 26 及以上自动启用原生 Liquid Glass）
- **组件**：系统自带 Python 3 与 Apple Command Line Tools；实时解密建议安装 `sqlcipher` 与 `zstd`：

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

> 应用采用本机临时签名（ad-hoc），尚未经过 Apple 公证。从 Releases 下载后若遇系统提示，可右键打开，或在终端执行源码构建。

### 首次使用三步走

1. 打开 **系统设置 → 隐私与安全性 → 完全磁盘访问权限**，勾选 **WeChat Desk**。
2. 切到「**聊天**」，选中账号后点击「**一键解密**」（首次授权仅短暂重启该目标微信，其他微信保持在线）。
3. 切到「**回顾**」查看活跃节奏与「那年今日」，或一键生成年度/季度/多年词云报告。

---

## 功能漫游

### 聊天与 AI 协作

- 双列玻璃布局：左侧按「全部 / 好友 / 群聊 / 号」快速过滤并搜索昵称或备注，右侧支持消息内搜索与「加载更早」分页。
- **一键复制给 AI**（`⌘⇧C`）：整理为干净的 Markdown 对话，可在导出面板开启自动脱敏，把昵称替换为「联系人 1 / 联系人 2」。
- **多格式导出**：一键输出 **HTML / TXT / CSV / JSONL** 及配套 `.manifest.json` 溯源清单（包含来源标识、覆盖范围、最新记录时间与哈希链）。
- **隐私打码**（`⌘⇧P`）：随时一键模糊头像、昵称与消息正文。

### 回顾与词云报告

- 内置 Swift Charts 原生可视化：总消息数、活跃天数、对话数、最活跃时段、24 小时节奏柱状图、近期 90 天趋势曲线与「那年今日」回顾卡片。
- 一键导出 **年度 / 季度 / 多年 / 全部** 单文件 HTML 记忆报告，内嵌零依赖 SVG 词云，可离线永久保存或分享截图。

### 一键多开与分身续签

- 自动发现 `/Applications` 与 `~/Applications` 下的微信客户端，支持菜单栏快捷切换、登录启动与每天定时启动。
- **新建分身**：自动分配 `WeChatN.app` 与独立 `com.tencent.xinWeChatN` 标识，执行本机临时签名并校验。
- **安全续签**：当启用「定期检查分身签名」后，若发现分身签名失效，界面会温和提醒你在「多开」页一键续签。**官方 `/Applications/WeChat.app` 永远受到保护，不会被修改或重签。**

### 跨设备备份智能合并

- 同时拖入或选择两份及以上来源：WeChat 4.x 平铺 / 分目录 / `db_storage` 目录、WeChat 3.x 明文快照，以及 JSONL / CSV / JSON 归档文件。
- 自动按 `(会话, server_id)` 或 `(会话, 时间戳, 文本哈希)` 去重；若发现同一条消息在不同来源中内容不一致，会写入冲突标记并保留双方副本，同时生成 `.merge_manifest.json` 供核对。
- 页面右上角保留「**离线阅档**」入口，随时浏览历史 CSV / JSON / JSONL 归档。

### 连接 AI 工具（只读 MCP）

在「**设置 → 连接 AI 工具**」点击「**复制配置**」，粘贴到你的 MCP 客户端配置中即可：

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

提供 4 个严格只读工具：`list_accounts`、`list_conversations`、`search_messages`、`get_stats`。MCP 服务**永不接触**加密密钥或运行中的微信原库，仅查询已经解密的本地缓存。

---

## 架构概览

```mermaid
flowchart LR
    subgraph Sources["本机微信与备份（严格只读）"]
        W1["WeChat.app / 分身客户端"]
        B1["3.x / 4.x 备份与归档"]
    end

    subgraph Core["隔离核心（Python 3 零依赖）"]
        R["source_registry.py<br/>source_id 身份注册"]
        K["keystore.py<br/>source_id + salt 隔离"]
        D["sqlcipher_bridge.py<br/>WAL 临时快照 + 增量解密"]
        M["backup_merger.py<br/>跨设备去重与冲突保留"]
        P["report_engine.py<br/>SVG 词云与周期报告"]
        C["client_tools.py<br/>分身克隆与安全续签"]
        MCP["mcp_server.py<br/>只读本地 MCP"]
    end

    subgraph UI["原生界面（SwiftUI · Liquid Glass）"]
        LS["LocalStore.swift<br/>进程内 SQLite3 + libzstd"]
        APP["聊天 / 回顾 / 多开 / 合并 / 设置"]
    end

    W1 --> R --> K --> D --> LS --> APP
    B1 --> M --> APP
    D --> P --> APP
    D --> MCP
    C --> APP
```

---

## 隐私与安全承诺

1. **绝不修改原始数据**：所有扫描、备份与解密都在私有临时快照中进行，不会向微信原始数据库写入或残留 `-wal` / `-shm` 文件。
2. **严格账号与密钥隔离**：以 `source_id = sha256(bundle_id + "\0" + realpath(account_dir))[:16]` 作为唯一身份，彻底消除同名账号跨容器串号与通配符密钥误配。
3. **100% 本地离线**：应用无遥测、无埋点、无远端服务，生成的 HTML 报告也不包含任何外部链接或字体 CDN。
4. **日志最小化**：本地诊断日志位于 `~/Library/Application Support/WeChat Desk/logs/app.jsonl`，仅记录操作状态与元数据，**永不写入消息正文、昵称或密钥**。
5. **不碰官方原版**：分身创建与续签均默认拒绝修改官方 `/Applications/WeChat.app`。

---

## 测试与验证

在源码目录运行完整测试套件（涵盖 Swift、Python 与 Node 阅档测试，全部使用合成数据）：

```bash
./scripts/test.sh
```

历史技术文档见：[CHANGELOG.md](CHANGELOG.md)、[EXPORT-WORKFLOW.md](EXPORT-WORKFLOW.md)、[docs/UPGRADE-0.3.md](docs/UPGRADE-0.3.md)。

---

## 路线图

- [ ] 头像图片本地缓存（`head_image.db`）解码与圆角渲染
- [ ] 多关键词主题聚类与年度对比卡片
- [ ] 更丰富的消息类型预览（引用消息、链接卡片摘要、语音时长）

---

## 致谢与许可

请仅处理本人有权访问的数据，妥善保管导出的明文文件；提交 Issue 时请勿附上真实聊天记录、昵称或账号信息。

本项目独立开发，与腾讯及微信官方无任何关联。感谢开源社区的启发与参考：
- [wechat-exporter](https://github.com/liangyeshier/wechat-exporter)（v0.2.2 CSV 格式与 v4 数据结构参考，见 [THIRD_PARTY_LICENSE](THIRD_PARTY_LICENSE)）
- [Moect](https://github.com/mofan6/Moect)（macOS 密钥抓取思路参考）
- [WeFlow](https://github.com/hicccc77/WeFlow) 与 [WeChatTweak](https://github.com/sunnyyoung/WeChatTweak)（产品交互与多开体验灵感）

本项目基于 [MIT 许可](LICENSE) 开源。
