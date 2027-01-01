import Foundation

public struct DemoMessage: Identifiable, Sendable {
    public let id: String
    public let accountId: String
    public let chatId: String
    public let chatName: String
    public let senderName: String
    public let isSelf: Bool
    public let timestampUnix: Int64
    public let kind: String // text | link | file | quote | image
    public let body: String
    public let subtitle: String
}

public struct DemoArchive: Sendable {
    public let accounts: [(id: String, name: String, subtitle: String)]
    public let contacts: [(id: String, name: String, isGroup: Bool)]
    public let messages: [DemoMessage]
}

/// Zero-privacy synthetic `--demo` data generator:
/// 3 simulated accounts (including cross-container same-name), 20 fictional contacts,
/// and 5,000 natural witty Chinese messages with quotes, links, files, and fake PII samples.
public enum SyntheticArchiveGenerator {
    public static func generate(messageCount: Int = 5000, now: Date = Date()) -> DemoArchive {
        let accounts: [(String, String, String)] = [
            ("demo_main", "日常号（演示）", "个人生活 · 跨年归档"),
            ("demo_work", "工作号（演示）", "同名目录 · 独立隔离"),
            ("demo_win", "旧电脑合并备份（演示）", "Windows 3.x/4.x 历史合集"),
        ]
        let names = [
            ("c01", "林知夏", false), ("c02", "陈予安", false), ("c03", "周牧远", false),
            ("c04", "沈念初", false), ("c05", "陆星河", false), ("c06", "江亦舟", false),
            ("c07", "苏晚晴", false), ("c08", "许景明", false), ("c09", "唐嘉禾", false),
            ("c10", "顾听雨", false), ("c11", "产品打磨小分队", true), ("c12", "周末徒步俱乐部", true),
            ("c13", "深夜咖啡研究社", true), ("c14", "Mac 效率控", true), ("c15", "读书与电影", true),
            ("c16", "摄影器材交流群", true), ("c17", "家人群", true), ("c18", "设计评审会", true),
            ("c19", "书影音备忘", false), ("c20", "AI 实验室", true),
        ]

        let textSamples = [
            "周末去西湖边走走吧，顺便带胶片机拍夕阳",
            "这版液态玻璃的留白刚刚好，看着真舒服",
            "明天下午三点记得对一下设计稿的细节，别迟到了",
            "刚刚泡了一杯浅烘耶加雪菲，柑橘风味很明亮",
            "这个架构拆分非常干净，三个月后回来改也不头疼",
            "我答应你下周二之前把整理好的书单发过来",
            "深夜十一点突然想通了一个纠结两天的 bug，太爽了",
            "刚看完《小王子》，还是最喜欢那句驯养的定义",
            "下个月打算去京都看红叶，提前做个轻松的攻略",
            "好的收到，今晚就把合并脚本的测试用例补全",
            "把这段聊天脱敏后发给 AI 总结一下重点吧",
            "旧电脑里的三年备份居然真的无缝合并到一起了",
        ]
        let linkSamples = [
            ("Swift 并发最佳实践", "Apple 开发者文档"),
            ("如何设计安静克制的桌面软件", "设计随笔周刊"),
            ("SQLite FTS5 全文检索指南", "工程手记"),
            ("秋季徒步轻量化装备清单", "户外杂志"),
        ]
        let fileSamples = [
            ("2027_年度阅读清单.pdf", "1.8 MB"),
            ("产品架构草图_v2.key", "6.4 MB"),
            ("周末露营路线.gpx", "420 KB"),
        ]
        // Synthetic placeholder data strictly for demonstrating PII redaction
        let piiDemo = "演示联系方式：13800138000，邮箱 demo@example.com，测试链接 https://example.com/share?token=demo_tok_987654"

        let nowTs = Int64(now.timeIntervalSince1970)
        let threeYears: Int64 = 3 * 365 * 86400
        var msgs: [DemoMessage] = []
        msgs.reserveCapacity(messageCount)

        for i in 0..<messageCount {
            let contact = names[i % names.count]
            let acct = accounts[(i / 17) % accounts.count]
            // Deterministic pseudo-spread over 3 years
            let offset = Int64((i * 19_301 + 7919) % Int(threeYears))
            let ts = nowTs - offset
            let isSelf = (i % 3 == 0)
            let sender = isSelf ? "我" : contact.1

            let kind: String
            let body: String
            let sub: String
            if i == 42 || i == 1042 {
                kind = "text"; body = piiDemo; sub = ""
            } else if i % 19 == 0 {
                let lk = linkSamples[i % linkSamples.count]
                kind = "link"; body = lk.0; sub = lk.1
            } else if i % 37 == 0 {
                let fl = fileSamples[i % fileSamples.count]
                kind = "file"; body = fl.0; sub = fl.1
            } else if i % 23 == 0 {
                kind = "quote"; body = "完全同意这个思路"; sub = textSamples[(i + 3) % textSamples.count]
            } else {
                kind = "text"; body = textSamples[i % textSamples.count]; sub = ""
            }

            msgs.append(DemoMessage(
                id: "demo_msg_\(i)",
                accountId: acct.0,
                chatId: contact.0,
                chatName: contact.1,
                senderName: sender,
                isSelf: isSelf,
                timestampUnix: ts,
                kind: kind,
                body: body,
                subtitle: sub
            ))
        }
        msgs.sort { $0.timestampUnix > $1.timestampUnix }
        return DemoArchive(accounts: accounts, contacts: names, messages: msgs)
    }
}
