import Foundation

/// Canonical normalized message produced by the single-source streaming `WeChatXMLParser`.
/// Replaces brittle regex tag extraction across UI cards, FTS5 indexing, exports, and MCP.
public struct CanonicalMessage: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text
        case quote
        case link
        case file
        case forward
        case miniProgram = "mini_program"
        case transfer
        case redPacket = "red_packet"
        case location
        case contactCard = "contact_card"
        case image
        case voice
        case video
        case sticker
        case call
        case system
        case revoked
        case unknown
    }

    public let kind: Kind
    public let displayText: String
    public let title: String
    public let subtitle: String
    public let url: String
    public let referContent: String
    public let referSender: String
    public let badge: String
    public let isCleanForIndex: Bool

    public init(
        kind: Kind,
        displayText: String,
        title: String = "",
        subtitle: String = "",
        url: String = "",
        referContent: String = "",
        referSender: String = "",
        badge: String = "",
        isCleanForIndex: Bool = false
    ) {
        self.kind = kind
        self.displayText = displayText
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.referContent = referContent
        self.referSender = referSender
        self.badge = badge
        self.isCleanForIndex = isCleanForIndex
    }
}

/// Fault-tolerant streaming XML parser using Foundation's `XMLParser` with pre-sanitization
/// for WeChat's occasional unescaped `&` and invalid XML control bytes.
public enum WeChatXMLParser {
    private static let groupPrefixRegex = try! NSRegularExpression(pattern: #"^[a-zA-Z0-9_@.-]{1,90}:\r?\n"#)

    public static func stripGroupPrefix(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = groupPrefixRegex.firstMatch(in: text, range: range),
              let r = Range(m.range, in: text) else { return text }
        return String(text[r.upperBound...])
    }

    /// Cleans control characters and bare `&` characters so `XMLParser` stays tolerant.
    public static func sanitizeXML(_ raw: String) -> String {
        // Remove XML 1.0 illegal control characters (keep \t \n \r)
        var cleaned = String()
        cleaned.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D || v >= 0x20 {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        // Escape bare `&` not part of a valid XML entity reference.
        if let re = try? NSRegularExpression(pattern: #"&(?!([a-zA-Z]+|#\d+|#x[0-9A-Fa-f]+);)"#) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = re.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "&amp;")
        }
        return cleaned
    }

    private final class TreeCollector: NSObject, XMLParserDelegate {
        var stack: [String] = []
        var fields: [String: String] = [:]       // path "msg/appmsg/title" -> concatenated text
        var attrs: [String: [String: String]] = [:] // tag -> attrs
        private var currentBuffer = ""

        private var currentPath: String { stack.joined(separator: "/").lowercased() }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            flushBuffer()
            let low = elementName.lowercased()
            stack.append(low)
            if !attributeDict.isEmpty {
                var lowered = [String: String]()
                for (k, v) in attributeDict { lowered[k.lowercased()] = v }
                attrs[low] = lowered
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentBuffer.append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let s = String(data: CDATABlock, encoding: .utf8) {
                currentBuffer.append(s)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            flushBuffer()
            if !stack.isEmpty { stack.removeLast() }
        }

        private func flushBuffer() {
            let trimmed = currentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !stack.isEmpty {
                let path = currentPath
                if let prev = fields[path], !prev.isEmpty {
                    fields[path] = prev + " " + trimmed
                } else {
                    fields[path] = trimmed
                }
            }
            currentBuffer = ""
        }

        func firstValue(endingWith suffixes: [String]) -> String {
            for suf in suffixes {
                let low = suf.lowercased()
                if let exact = fields[low], !exact.isEmpty { return exact }
                if let hit = fields.first(where: { ($0.key.hasSuffix("/" + low) || $0.key == low) && !$0.value.isEmpty }) {
                    return hit.value
                }
            }
            return ""
        }
    }

    private static func parseTree(_ xml: String) -> TreeCollector {
        let collector = TreeCollector()
        let sanitized = sanitizeXML(xml)
        // Wrap bare fragments lacking a single root if needed
        let candidate: String
        let trimmed = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<msg") || trimmed.hasPrefix("<sysmsg") {
            candidate = trimmed
        } else {
            candidate = "<root>\(trimmed)</root>"
        }
        if let data = candidate.data(using: .utf8) {
            let parser = XMLParser(data: data)
            parser.delegate = collector
            parser.shouldProcessNamespaces = false
            parser.shouldResolveExternalEntities = false
            _ = parser.parse()
        }
        return collector
    }

    public static func parse(raw: String, baseType: Int, isGroup: Bool) -> CanonicalMessage {
        var text = raw
        if isGroup && (baseType == 1 || baseType == 49) {
            text = stripGroupPrefix(text)
        }

        switch baseType {
        case 1:
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return CanonicalMessage(kind: .text, displayText: text, isCleanForIndex: !clean.isEmpty)
        case 3:
            return CanonicalMessage(kind: .image, displayText: "[图片]", title: "图片", badge: "photo")
        case 34:
            return CanonicalMessage(kind: .voice, displayText: "[语音]", title: "语音消息", badge: "waveform")
        case 43:
            return CanonicalMessage(kind: .video, displayText: "[视频]", title: "视频", badge: "play.rectangle")
        case 47:
            return CanonicalMessage(kind: .sticker, displayText: "[表情]", title: "表情", badge: "face.smiling")
        case 50:
            return CanonicalMessage(kind: .call, displayText: "[通话]", title: "语音 / 视频通话", badge: "phone")
        case 48:
            let tree = parseTree(text)
            let loc = tree.attrs["location"] ?? [:]
            let poi = (loc["poiname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (loc["label"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = !poi.isEmpty ? poi : (!label.isEmpty ? label : "位置")
            let sub = (!poi.isEmpty && label != poi) ? label : ""
            return CanonicalMessage(kind: .location, displayText: "[位置] \(title)", title: title, subtitle: sub, badge: "mappin.and.ellipse", isCleanForIndex: !title.isEmpty)
        case 42:
            let tree = parseTree(text)
            let nick = (tree.attrs["msg"]?["nickname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = nick.isEmpty ? "联系人名片" : nick
            return CanonicalMessage(kind: .contactCard, displayText: "[名片] \(title)", title: title, subtitle: "名片", badge: "person.text.rectangle")
        case 10002:
            return parseSystem(text, isRevoke: true)
        case 10000:
            return parseSystem(text, isRevoke: false)
        case 49:
            return parseAppMessage(text)
        default:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.contains("<") {
                return CanonicalMessage(kind: .unknown, displayText: trimmed, title: "消息", badge: "bubble")
            }
            return CanonicalMessage(kind: .unknown, displayText: "[消息]", title: "消息", badge: "bubble")
        }
    }

    private static func parseAppMessage(_ xml: String) -> CanonicalMessage {
        guard xml.contains("<") else {
            let t = xml.trimmingCharacters(in: .whitespacesAndNewlines)
            return CanonicalMessage(kind: .text, displayText: t.isEmpty ? "[应用消息]" : t, isCleanForIndex: !t.isEmpty)
        }
        let tree = parseTree(xml)
        let appType = tree.firstValue(endingWith: ["appmsg/type", "type"])
        let title = tree.firstValue(endingWith: ["appmsg/title", "title"])
        let des = tree.firstValue(endingWith: ["appmsg/des", "des"])
        let url = tree.firstValue(endingWith: ["appmsg/url", "url"])
        let source = tree.firstValue(endingWith: ["appmsg/sourcedisplayname", "sourcedisplayname"])

        switch appType {
        case "57":
            var referBody = tree.firstValue(endingWith: ["refermsg/content"])
            let referSender = tree.firstValue(endingWith: ["refermsg/displayname"])
            if referBody.contains("<msg") || referBody.contains("<?xml") {
                let inner = parseTree(referBody)
                referBody = inner.firstValue(endingWith: ["appmsg/title", "title"])
            }
            let snip = String(referBody.replacingOccurrences(of: "\n", with: " ").prefix(64))
            let display = snip.isEmpty ? (title.isEmpty ? "[引用消息]" : title) : "\(title)（回复：\(snip)）"
            return CanonicalMessage(
                kind: .quote,
                displayText: display,
                title: title,
                subtitle: snip,
                referContent: referBody,
                referSender: referSender,
                badge: "quote.opening",
                isCleanForIndex: !title.isEmpty
            )
        case "6":
            let t = title.isEmpty ? "文件" : title
            return CanonicalMessage(kind: .file, displayText: "[文件] \(t)", title: t, subtitle: des.isEmpty ? "文件" : des, badge: "doc.fill", isCleanForIndex: !title.isEmpty)
        case "19":
            let t = title.isEmpty ? "合并转发的聊天记录" : title
            return CanonicalMessage(kind: .forward, displayText: "[合并转发] \(t)", title: t, subtitle: String(des.prefix(64)), badge: "rectangle.stack", isCleanForIndex: !title.isEmpty)
        case "33", "36":
            let src = source.isEmpty ? "小程序" : source
            return CanonicalMessage(kind: .miniProgram, displayText: "[\(src)] \(title)", title: title.isEmpty ? src : title, subtitle: src, url: url, badge: "app.connected.to.app.below.fill", isCleanForIndex: !title.isEmpty)
        case "2000":
            let fee = tree.firstValue(endingWith: ["wcpayinfo/feedesc", "feedesc"])
            let t = fee.isEmpty ? "微信转账" : "转账 \(fee)"
            return CanonicalMessage(kind: .transfer, displayText: "[\(t)]", title: t, subtitle: des, badge: "arrow.left.arrow.right.circle.fill")
        case "2001":
            let wish = tree.firstValue(endingWith: ["wcpayinfo/sendertitle", "sendertitle"])
            let t = wish.isEmpty ? (title.isEmpty ? "红包" : title) : wish
            return CanonicalMessage(kind: .redPacket, displayText: "[红包] \(t)", title: t, subtitle: "微信红包", badge: "gift.fill")
        case "5":
            let t = title.isEmpty ? (des.isEmpty ? "链接卡片" : String(des.prefix(48))) : title
            return CanonicalMessage(kind: .link, displayText: "[链接] \(t)", title: t, subtitle: source.isEmpty ? String(des.prefix(56)) : source, url: url, badge: "link", isCleanForIndex: !title.isEmpty)
        case "3":
            return CanonicalMessage(kind: .link, displayText: "[音乐] \(title)", title: title.isEmpty ? "音乐" : title, subtitle: des, url: url, badge: "music.note", isCleanForIndex: !title.isEmpty)
        case "4", "51":
            let kindLabel = appType == "51" ? "视频号" : "视频"
            let t = title.isEmpty ? String(des.prefix(48)) : title
            return CanonicalMessage(kind: .link, displayText: "[\(kindLabel)] \(t)", title: t.isEmpty ? kindLabel : t, subtitle: kindLabel, url: url, badge: "play.circle.fill", isCleanForIndex: !t.isEmpty)
        case "62":
            return CanonicalMessage(kind: .system, displayText: "拍了拍", badge: "hand.tap")
        default:
            if !title.isEmpty {
                return CanonicalMessage(kind: .link, displayText: title, title: title, subtitle: source.isEmpty ? String(des.prefix(48)) : source, url: url, badge: "sparkles.rectangle.stack", isCleanForIndex: true)
            }
            return CanonicalMessage(kind: .unknown, displayText: "[应用消息]", title: "应用消息", badge: "app")
        }
    }

    private static func parseSystem(_ raw: String, isRevoke: Bool) -> CanonicalMessage {
        guard raw.contains("<") else {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return CanonicalMessage(kind: isRevoke ? .revoked : .system, displayText: t.isEmpty ? (isRevoke ? "撤回了一条消息" : "系统消息") : t)
        }
        let tree = parseTree(raw)
        if isRevoke || raw.lowercased().contains("revokemsg") {
            let rep = tree.firstValue(endingWith: ["revokemsg/replacemsg", "replacemsg"])
            return CanonicalMessage(kind: .revoked, displayText: rep.isEmpty ? "撤回了一条消息" : rep)
        }
        let tpl = tree.firstValue(endingWith: ["content_template/template", "template"])
        if !tpl.isEmpty {
            let cleaned = tpl.replacingOccurrences(of: #"\$\{[^}]+\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "  ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return CanonicalMessage(kind: .system, displayText: cleaned)
            }
        }
        // Fallback: join all parsed text values cleanly without XML tags
        let joined = tree.fields.values.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return CanonicalMessage(kind: .system, displayText: joined.isEmpty ? "系统消息" : joined)
    }
}
