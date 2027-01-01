import Foundation

/// Backward-compatible view-facing adapter over the single-source `WeChatXMLParser`.
/// Eliminates duplicate hand-written regex parsing while preserving existing view contracts.
struct ParsedMessage: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case text
        case quote
        case link
        case file
        case forward
        case miniProgram
        case transfer
        case redPacket
        case media
        case system
    }

    let style: Style
    let displayText: String
    let title: String
    let subtitle: String
    let badge: String
}

enum MessageParser {
    static let kindLabels: [Int: String] = [
        1: "文本", 3: "图片", 34: "语音", 42: "名片", 43: "视频",
        47: "表情", 48: "位置", 49: "应用消息", 50: "通话",
        10000: "系统消息", 10002: "撤回"
    ]

    static func stripGroupPrefix(_ text: String) -> String {
        WeChatXMLParser.stripGroupPrefix(text)
    }

    static func parse(raw: String, baseType: Int, isGroup: Bool) -> ParsedMessage {
        let c = WeChatXMLParser.parse(raw: raw, baseType: baseType, isGroup: isGroup)
        let style: ParsedMessage.Style
        switch c.kind {
        case .text: style = .text
        case .quote: style = .quote
        case .link: style = .link
        case .file: style = .file
        case .forward: style = .forward
        case .miniProgram: style = .miniProgram
        case .transfer: style = .transfer
        case .redPacket: style = .redPacket
        case .system, .revoked: style = .system
        default: style = .media
        }
        return ParsedMessage(style: style, displayText: c.displayText, title: c.title, subtitle: c.subtitle, badge: c.badge)
    }
}
