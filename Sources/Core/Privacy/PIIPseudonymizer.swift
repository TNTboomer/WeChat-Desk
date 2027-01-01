import Foundation
import NaturalLanguage

public struct PIIRedactionResult: Equatable, Sendable {
    public let text: String
    public let count: Int
    public let categories: [String: Int]
    public let rescanClean: Bool
}

/// Deterministic three-layer PII pseudonymizer:
/// 1. Checksum-validated regexes (CN 18-digit ID Mod 11-2, Luhn bank card, CN phone, email, token URLs)
/// 2. Local Apple `NaturalLanguage.NLTagger` NER (person names, places, organizations)
/// 3. Session-consistent placeholder mapping (`[手机_1]`, `[身份证_1]`, `[联系人_A]`) + second-pass rescan.
public final class PIIPseudonymizer: @unchecked Sendable {
    private let lock = NSLock()
    private var mapping: [String: String] = [:]
    private var counters: [String: Int] = [:]
    private let sessionConsistent: Bool
    private var customTerms: [String]

    public init(sessionConsistent: Bool = true, customTerms: [String] = []) {
        self.sessionConsistent = sessionConsistent
        self.customTerms = customTerms
    }

    public func resetSession() {
        lock.lock()
        mapping.removeAll()
        counters.removeAll()
        lock.unlock()
    }

    public func addCustomTerms(_ terms: [String]) {
        lock.lock()
        customTerms.append(contentsOf: terms.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        lock.unlock()
    }

    /// ISO 7064 Mod 11-2 checksum validation for 18-digit Chinese Resident ID numbers.
    public static func isValidChineseID(_ candidate: String) -> Bool {
        let upper = candidate.uppercased()
        guard upper.count == 18 else { return false }
        let chars = Array(upper)
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checkMap: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        var sum = 0
        for i in 0..<17 {
            guard let digit = chars[i].wholeNumberValue else { return false }
            sum += digit * weights[i]
        }
        return chars[17] == checkMap[sum % 11]
    }

    /// Luhn algorithm validation for bank / payment card numbers (13–19 digits).
    public static func isValidLuhn(_ raw: String) -> Bool {
        let digits = raw.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        var shouldDouble = false
        for d in digits.reversed() {
            var val = d
            if shouldDouble {
                val *= 2
                if val > 9 { val -= 9 }
            }
            sum += val
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    private func placeholder(category: String, raw: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if sessionConsistent, let existing = mapping[raw] {
            return existing
        }
        let next = (counters[category] ?? 0) + 1
        counters[category] = next
        let tag: String
        if category == "联系人" && next <= 26 {
            let letter = Character(UnicodeScalar(64 + next)!)
            tag = "[\(category)_\(letter)]"
        } else {
            tag = "[\(category)_\(next)]"
        }
        if sessionConsistent { mapping[raw] = tag }
        return tag
    }

    public func redact(_ input: String, useNER: Bool = true) -> PIIRedactionResult {
        var text = input
        var cats: [String: Int] = [:]
        var total = 0

        func replaceMatches(pattern: String, category: String, validator: ((String) -> Bool)? = nil) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            let ns = text as NSString
            let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed()
            for m in matches {
                let raw = ns.substring(with: m.range)
                if let validator, !validator(raw) { continue }
                let token = placeholder(category: category, raw: raw)
                text = (text as NSString).replacingCharacters(in: m.range, with: token)
                cats[category, default: 0] += 1
                total += 1
            }
        }

        // 1. High-risk structured tokens & checksum-verified numbers
        replaceMatches(pattern: #"(?i)([?&](?:token|auth|key|session|sig|password|secret)=)[^&\s]+"#, category: "凭据")
        replaceMatches(pattern: #"\b[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b"#, category: "身份证", validator: Self.isValidChineseID)
        replaceMatches(pattern: #"\b(?:\d[ -]?){13,19}\b"#, category: "银行卡", validator: Self.isValidLuhn)
        replaceMatches(pattern: #"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)"#, category: "手机")
        replaceMatches(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, category: "邮箱")
        replaceMatches(pattern: #"(?:SF|JD|YT|ZT|ST)\d{10,16}"#, category: "单号")

        // User-defined custom blocklist terms
        lock.lock()
        let terms = customTerms
        lock.unlock()
        for term in terms where !term.isEmpty {
            while let range = text.range(of: term) {
                let token = placeholder(category: "屏蔽词", raw: term)
                text.replaceSubrange(range, with: token)
                cats["屏蔽词", default: 0] += 1
                total += 1
            }
        }

        // 2. Local Apple NLTagger NER for person/place/org names
        if useNER && text.count >= 4 {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
            var replacements: [(Range<String.Index>, String, String)] = []
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
                guard let tag else { return true }
                let value = String(text[range])
                if value.hasPrefix("[") || value.count < 2 { return true }
                switch tag {
                case .personalName: replacements.append((range, value, "联系人"))
                case .placeName: replacements.append((range, value, "地点"))
                case .organizationName: replacements.append((range, value, "机构"))
                default: break
                }
                return true
            }
            for (range, value, cat) in replacements.reversed() {
                let token = placeholder(category: cat, raw: value)
                text.replaceSubrange(range, with: token)
                cats[cat, default: 0] += 1
                total += 1
            }
        }

        // 3. Mandatory second-pass rescan verifying zero high-risk leaks remain
        let clean = Self.rescanIsClean(text)
        return PIIRedactionResult(text: text, count: total, categories: cats, rescanClean: clean)
    }

    public static func rescanIsClean(_ text: String) -> Bool {
        let checks: [(String, ((String) -> Bool)?)] = [
            (#"\b[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b"#, isValidChineseID),
            (#"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)"#, nil),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, nil),
            (#"(?i)[?&](?:token|auth|key|session|password|secret)=[^&\s]+"#, nil),
        ]
        for (pattern, validator) in checks {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: m.range)
                if raw.contains("[") { continue }
                if let validator {
                    if validator(raw) { return false }
                } else {
                    return false
                }
            }
        }
        return true
    }
}
