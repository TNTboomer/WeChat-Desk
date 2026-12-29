# WeChat Desk

macOS 上的微信多客户端启动器和聊天备份阅读器。适合已经分别安装了工作、个人客户端，或手头有可读聊天备份的用户。

## 版本与更新日志

当前源码版本为 **0.4.0**，完整变更见 [CHANGELOG.md](CHANGELOG.md) 与 [docs/UPGRADE-0.3.md](docs/UPGRADE-0.3.md)。

0.4.0 已形成一体化 macOS 桌面工具箱（`WeChat Desk.app`）：
- **客户端**：多签名多微信一键多开、签名核验、本机备注与定时启动
- **解密中心**：`SQLCipher` / `LLDB` / `zstd` 实时检测，支持多签名多微信 & 同签名多账号的独立 `source_id` 管理、按目标 PID 安全抓取密钥、手动导入密钥（`keys.json` / 64 位口令）及一键解密
- **聊天阅读**：应用内双列气泡预览、会话搜索/分类、关键词筛选，一键导出 **JSONL / CSV / TXT / HTML + `.manifest.json`**（含来源指纹、分库哈希、时间范围与消息哈希链）
- **离线备份**：保留原有静态明文快照与 CSV/JSON/JSONL 归档阅档

## 相关文档

- [EXPORT-WORKFLOW.md](EXPORT-WORKFLOW.md)

## 下载 0.1.0

[Apple 芯片版 · 约 1.1 MB](https://github.com/TNTboomer/WeChat-Desk/raw/refs/heads/main/WeChat-Desk-macOS-arm64.zip) · [完整源码 ZIP](https://github.com/TNTboomer/WeChat-Desk/raw/refs/heads/main/WeChat-Desk-source.zip)

需要 macOS 13 或更高版本。应用采用本机临时签名，尚未通过 Apple 公证。若系统无法验证，可安装 Apple Command Line Tools 后，解压源码并双击「构建并运行.command」。

## 使用方法

### 一键启动多个客户端

在「客户端」中扫描已安装的微信，勾选要一起打开的应用，点击「一键启动」。已运行的应用会跳过。可为每份应用设置本机备注，也可以在菜单栏切换。登录启动、每天定时启动均可在「自动运行」中开启。

双开需要已安装两份标识不同的客户端，并单独配置各自的账号和存储。只有一份微信时，本版本不会创建第二份隔离环境。运行状态仅表示应用进程已启动。

### 阅读和导出聊天备份

- 已有 CSV、JSON 或 JSONL 文件时，打开「离线阅档」，在本机浏览器中选择文件，即可按会话、日期或关键词筛选。
- 已有可读的微信 4.x SQLite 静态备份时，在「离线阅档」填写来源备注，选择一份备份，导出到新的 JSONL 文件。默认仅导出群文本，可勾选其他可匹配的会话。转换需要 Python 3，压缩文本还需要 libzstd。
- 每次处理一个账号。备份应包含 contact.db 和从 message_0.db 开始的连续分库，可平铺存放或分别位于 contact 和 message 子目录。记录截至备份中的最后一条可匹配文本。0.1.0 不支持从运行中的微信实时同步消息。

## 测试与校验

Mac 微信 4.2.1（270692）已验证客户端识别。源码目录中运行 `./scripts/test.sh` 可执行本地测试，需要 Swift、Python 3 和 Node.js 18+。

应用包 SHA-256 为 `05e20eb1c131e5fec7a68b3ca95f61548c03f17c38f7c5caacb06351b93bebbf`。

## 授权与许可

请仅处理本人有权访问的数据，妥善保管导出的明文文件，提交问题时请勿附上真实聊天记录或账号信息。

本项目独立开发，与微信官方无关联。参考 wechat-exporter v0.2.2 的 CSV 格式和 v4 数据结构。项目采用 [MIT 许可](LICENSE)，原项目声明见 [THIRD_PARTY_LICENSE](THIRD_PARTY_LICENSE)。
