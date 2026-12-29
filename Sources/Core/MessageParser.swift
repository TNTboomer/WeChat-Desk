import Foundation

/// Structured representation of a parsed WeChat message so SwiftUI views can render
/// clean native cards (quotes, links, files, forwards, transfers, system pills) instead of raw XML.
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
        guard let range = text.range(of: #"^[a-zA-Z0-9_@.-]{1,90}:\r?\n"#, options: .regularExpression) else {
            return text
        }
        return String(text[range.upperBound...])
    }

    static func unescapeXML(_ raw: String) -> String {
        var s = raw
        if let start = s.range(of: "<![CDATA["), let end = s.range(of: "]]>", range: start.upperBound..<s.endIndex) {
            s = String(s[start.upperBound..<end.lowerBound])
        }
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&apos;", "'"), ("&#x20;", " ")
        ]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func xmlField(_ xml: String, tag: String) -> String {
        let pattern = "<\(tag)(?:\\s[^>]*)?>(.*?)</\(tag)>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return ""
        }
        let range = NSRange(xml.startIndex..., in: xml)
        guard let m = re.firstMatch(in: xml, range: range), let r = Range(m.range(at: 1), in: xml) else {
            return ""
        }
        return unescapeXML(String(xml[r]))
    }

    static func xmlRawField(_ xml: String, tag: String) -> String {
        let pattern = "<\(tag)(?:\\s[^>]*)?>(.*?)</\(tag)>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return ""
        }
        let range = NSRange(xml.startIndex..., in: xml)
        guard let m = re.firstMatch(in: xml, range: range), let r = Range(m.range(at: 1), in: xml) else {
            return ""
        }
        return String(xml[r])
    }

    static func xmlAttr(_ xml: String, tag: String, attr: String) -> String {
        let pattern = "<\(tag)\\b[^>]*\\b\(attr)=[\"']([^\"']*)[\"']"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return ""
        }
        let range = NSRange(xml.startIndex..., in: xml)
        guard let m = re.firstMatch(in: xml, range: range), let r = Range(m.range(at: 1), in: xml) else {
            return ""
        }
        return unescapeXML(String(xml[r]))
    }

    static func parse(raw: String, baseType: Int, isGroup: Bool) -> ParsedMessage {
        var text = raw
        if isGroup && (baseType == 1 || baseType == 49) {
            text = stripGroupPrefix(text)
        }

        if baseType == 1 {
            return ParsedMessage(style: .text, displayText: text, title: "", subtitle: "", badge: "")
        }

        if baseType == 49 {
            return parseAppMessage(text)
        }

        if baseType == 10000 || baseType == 10002 {
            let sysText = parseSystemMessage(text, baseType: baseType)
            return ParsedMessage(style: .system, displayText: sysText, title: "", subtitle: "", badge: "")
        }

        if baseType == 48 {
            let label = xmlAttr(text, tag: "location", attr: "label")
            let poi = xmlAttr(text, tag: "location", attr: "poiname")
            let name = !poi.isEmpty ? poi : label
            return ParsedMessage(
                style: .media,
                displayText: name.isEmpty ? "[位置]" : "[位置] \(name)",
                title: name.isEmpty ? "位置" : name,
                subtitle: name != label ? label : "",
                badge: "mappin.and.ellipse"
            )
        }

        if baseType == 42 {
            let nick = xmlAttr(text, tag: "msg", attr: "nickname")
            return ParsedMessage(
                style: .media,
                displayText: nick.isEmpty ? "[名片]" : "[名片] \(nick)",
                title: nick.isEmpty ? "联系人名片" : nick,
                subtitle: "名片",
                badge: "person.text.rectangle"
            )
        }

        switch baseType {
        case 3:
            return ParsedMessage(style: .media, displayText: "[图片]", title: "图片", subtitle: "", badge: "photo")
        case 34:
            return ParsedMessage(style: .media, displayText: "[语音]", title: "语音消息", subtitle: "", badge: "waveform")
        case 43:
            return ParsedMessage(style: .media, displayText: "[视频]", title: "视频", subtitle: "", badge: "play.rectangle")
        case 47:
            return ParsedMessage(style: .media, displayText: "[表情]", title: "表情", subtitle: "", badge: "face.smiling")
        case 50:
            return ParsedMessage(style: .media, displayText: "[通话]", title: "语音 / 视频通话", subtitle: "", badge: "phone")
        default:
            let label = kindLabels[baseType] ?? "消息"
            let clean = (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("<"))
                ? text.trimmingCharacters(in: .whitespacesAndNewlines)
                : "[\(label)]"
            return ParsedMessage(style: .media, displayText: clean, title: label, subtitle: "", badge: "bubble")
        }
    }

    private static func parseAppMessage(_ xml: String) -> ParsedMessage {
        guard xml.contains("<") else {
            let t = xml.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedMessage(style: .text, displayText: t.isEmpty ? "[应用消息]" : t, title: "", subtitle: "", badge: "")
        }
        let appType = xmlField(xml, tag: "type")
        let title = xmlField(xml, tag: "title")
        let des = xmlField(xml, tag: "des")
        let source = xmlField(xml, tag: "sourcedisplayname")

        switch appType {
        case "57":
            let referRaw = xmlRawField(xml, tag: "refermsg")
            var quoteBody = xmlField(referRaw, tag: "content")
            if quoteBody.contains("<msg") || quoteBody.contains("<?xml") {
                quoteBody = xmlField(quoteBody, tag: "title")
            }
            let quoteSnip = String(quoteBody.replacingOccurrences(of: "\n", with: " ").prefix(48))
            let display = quoteSnip.isEmpty ? (title.isEmpty ? "[引用消息]" : title) : "\(title)（回复：\(quoteSnip)）"
            return ParsedMessage(style: .quote, displayText: display, title: title, subtitle: quoteSnip, badge: "quote.opening")
        case "6":
            let t = title.isEmpty ? "文件" : title
            return ParsedMessage(style: .file, displayText: "[文件] \(t)", title: t, subtitle: des.isEmpty ? "文件" : des, badge: "doc.fill")
        case "19":
            let t = title.isEmpty ? "合并转发的聊天记录" : title
            return ParsedMessage(style: .forward, displayText: "[合并转发] \(t)", title: t, subtitle: String(des.prefix(56)), badge: "rectangle.stack")
        case "33", "36":
            let src = source.isEmpty ? "小程序" : source
            return ParsedMessage(style: .miniProgram, displayText: "[\(src)] \(title)", title: title.isEmpty ? src : title, subtitle: src, badge: "app.connected.to.app.below.fill")
        case "2000":
            let fee = xmlField(xml, tag: "feedesc")
            let t = fee.isEmpty ? "微信转账" : "转账 \(fee)"
            return ParsedMessage(style: .transfer, displayText: "[\(t)]", title: t, subtitle: des, badge: "arrow.left.arrow.right.circle.fill")
        case "2001":
            let wish = xmlField(xml, tag: "sendertitle")
            let t = wish.isEmpty ? (title.isEmpty ? "红包" : title) : wish
            return ParsedMessage(style: .redPacket, displayText: "[红包] \(t)", title: t, subtitle: "微信红包", badge: "gift.fill")
        case "5":
            let t = title.isEmpty ? "链接卡片" : title
            return ParsedMessage(style: .link, displayText: "[链接] \(t)", title: t, subtitle: source.isEmpty ? String(des.prefix(56)) : source, badge: "link")
        case "3":
            return ParsedMessage(style: .link, displayText: "[音乐] \(title)", title: title.isEmpty ? "音乐" : title, subtitle: des, badge: "music.note")
        case "4", "51":
            let kind = appType == "51" ? "视频号" : "视频"
            let t = title.isEmpty ? String(des.prefix(40)) : title
            return ParsedMessage(style: .link, displayText: "[\(kind)] \(t)", title: t.isEmpty ? kind : t, subtitle: kind, badge: "play.circle.fill")
        case "62":
            return ParsedMessage(style: .system, displayText: "拍了拍", title: "", subtitle: "", badge: "")
        default:
            if !title.isEmpty {
                return ParsedMessage(style: .link, displayText: title, title: title, subtitle: source.isEmpty ? String(des.prefix(48)) : source, badge: "sparkles.rectangle.stack")
            }
            return ParsedMessage(style: .media, displayText: "[应用消息]", title: "应用消息", subtitle: "", badge: "app")
        }
    }

    private static func parseSystemMessage(_ raw: String, baseType: Int) -> String {
        guard raw.contains("<") else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        let tpl = xmlField(raw, tag: "template")
        if !tpl.isEmpty {
            let cleaned = tpl.replacingOccurrences(of: #"\$\{[^}]+\}"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        if baseType == 10002 || raw.contains("revokemsg") {
            let rep = xmlField(raw, tag: "replacemsg")
            return rep.isEmpty ? "撤回了一条消息" : rep
        }
        let stripped = unescapeXML(raw)
        return stripped.isEmpty ? "系统消息" : stripped
    }
}
