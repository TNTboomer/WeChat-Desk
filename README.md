# WeChat Desk

适用于 macOS 13 及以上的轻量 SwiftUI 工具。集中启动已安装的微信客户端，按来源导出和筛选可读备份中的聊天文本。非官方项目。

## 下载

[下载 Mac 应用（Apple 芯片，约 1.1 MB）](https://github.com/TNTboomer/WeChat-Desk/raw/refs/heads/main/WeChat-Desk-macOS-arm64.zip) · [完整项目源码](https://github.com/TNTboomer/WeChat-Desk/raw/refs/heads/main/WeChat-Desk-source.zip)

应用包 SHA-256 为 `05e20eb1c131e5fec7a68b3ca95f61548c03f17c38f7c5caacb06351b93bebbf`。

## 快速开始

- 有 Apple 芯片版压缩包时，解压后将 WeChat Desk.app 移到应用程序，打开后勾选客户端，点击「一键启动」。本地构建使用临时签名，未获 Apple 公证。系统无法验证时可从源码构建。
- 从源码安装可双击「构建并运行.command」，也可以在项目目录执行 `./scripts/build.sh`。需要 Apple Command Line Tools。构建结果位于 dist，架构与构建机器一致。
- 已运行的应用会跳过。可在每行的更多菜单设置本机备注。不同应用标识不保证数据隔离，请确认各自已有独立存储。同一客户端的额外实例可能共享数据或自行关闭。
- 「自动运行」提供登录启动、打开时批量启动和每日定时启动。默认关闭，错过时间不补跑。每 30 分钟及启动前验证签名，异常时跳过。校验完整性不能证明发布者可信，请只选可信应用。
- 「离线阅档」中填写来源备注，选择单份已关闭的可读 v4 SQLite 备份目录。支持平铺的 contact.db 与 message_0.db 等连续分库，或 contact 和 message 两个子目录。只导出群文本，勾选附加选项可包含联系人表能匹配的非群会话。选择新的 JSONL 路径，勿放在源目录。用随附的本地阅档页打开文件，按来源分别筛选。
- 已有 CSV、JSON 或 JSONL 可直接打开阅档页。SQLite 转换用系统 Python 3，压缩文本还需 libzstd。导出只覆盖可读快照内可匹配的文本，最新时间不代表客户端实时状态。无附件、语音、图片或完整发送人还原。不要提交聊天数据或任何本地配置。

不创建、修改或重签微信，不读取进程密钥或解密数据库。客户端识别已在 Mac 微信 4.2.1 (270692) 测试。独立项目，参考 wechat-exporter v0.2.2 的 CSV 格式和 v4 数据结构，保留原 MIT 声明，见 THIRD_PARTY_LICENSE。

## 开发

`./scripts/test.sh` 使用 Swift、Python 3 和 Node.js 18+ 运行本地测试。可加 `--scan` 只读检查已安装应用的版本和签名，不启动客户端。
