import Foundation

/// Pure-Swift analytics helpers that turn raw activity metrics into warm, witty,
/// slightly geeky personality badges, analogies, and GitHub-style contribution heatmaps.
struct ChatArchetype: Equatable, Sendable {
    let emoji: String
    let title: String
    let tagline: String
}

struct HeatmapCell: Identifiable, Equatable, Sendable {
    let date: Date
    let count: Int
    let level: Int // 0..4
    var id: Date { date }
}

enum InsightsEngine {
    static func archetype(hourly: [Int], sent: Int, received: Int, longestStreak: Int) -> ChatArchetype {
        guard hourly.count == 24 else {
            return ChatArchetype(emoji: "✨", title: "初来乍到", tagline: "对话刚刚开始，故事还在加载中")
        }
        let total = max(1, hourly.reduce(0, +))
        let lateNight = (hourly[23] + hourly[0] + hourly[1] + hourly[2] + hourly[3])
        let earlyMorning = (hourly[6] + hourly[7] + hourly[8] + hourly[9])
        let lateRatio = Double(lateNight) / Double(total)
        let morningRatio = Double(earlyMorning) / Double(total)
        let sendRatio = Double(sent) / Double(max(1, sent + received))

        if lateRatio >= 0.22 {
            return ChatArchetype(emoji: "🌙", title: "深夜思想家", tagline: "月亮不睡你不睡，灵感总在凌晨两点上线")
        }
        if morningRatio >= 0.24 {
            return ChatArchetype(emoji: "☀️", title: "早安打卡官", tagline: "咖啡还没冷，第一轮消息已经发出去了")
        }
        if longestStreak >= 30 {
            return ChatArchetype(emoji: "🔥", title: "连续签到传奇", tagline: "连续 \(longestStreak) 天不断线，毅力堪比 Git 提交")
        }
        if sendRatio >= 0.62 {
            return ChatArchetype(emoji: "📡", title: "信号发射塔", tagline: "主动出击派，总在认真分享每一个念头")
        }
        if sendRatio <= 0.36 {
            return ChatArchetype(emoji: "🎧", title: "灵魂倾听者", tagline: "话不在多，稳稳接住每一段情绪")
        }
        return ChatArchetype(emoji: "⚖️", title: "双向奔赴派", tagline: "来回均衡，是最舒服的聊天节奏")
    }

    static func messageAnalogy(totalMessages: Int) -> String {
        // Rough conservative estimate (~18 chars per WeChat message).
        let estChars = totalMessages * 18
        if estChars >= 1_000_000 {
            let harry = Double(estChars) / 150_000.0
            return String(format: "约 %.1f 本中长篇小说", harry)
        }
        if estChars >= 50_000 {
            let prince = Double(estChars) / 25_000.0
            return String(format: "约 %.1f 本《小王子》", prince)
        }
        if estChars >= 5_000 {
            let essays = max(1, estChars / 1_500)
            return "约 \(essays) 篇深度长文"
        }
        return "刚刚写下第一章序言"
    }

    static func buildHeatmap(daily: [Date: Int], weeks: Int = 18, now: Date = Date(), timeZone: TimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current) -> [[HeatmapCell]] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: todayStart) // 1=Sun..7=Sat
        let daysFromMonday = (weekday + 5) % 7
        guard let endOfWeek = cal.date(byAdding: .day, value: 6 - daysFromMonday, to: todayStart),
              let start = cal.date(byAdding: .day, value: -(weeks * 7 - 1), to: endOfWeek) else {
            return []
        }

        let positives = daily.values.filter { $0 > 0 }.sorted()
        let p25 = positives.isEmpty ? 1 : positives[positives.count / 4]
        let p50 = positives.isEmpty ? 2 : positives[positives.count / 2]
        let p75 = positives.isEmpty ? 5 : positives[(positives.count * 3) / 4]

        func level(for count: Int) -> Int {
            if count <= 0 { return 0 }
            if count <= p25 { return 1 }
            if count <= p50 { return 2 }
            if count <= p75 { return 3 }
            return 4
        }

        var grid = [[HeatmapCell]]()
        for w in 0..<weeks {
            var col = [HeatmapCell]()
            for d in 0..<7 {
                guard let day = cal.date(byAdding: .day, value: w * 7 + d, to: start) else { continue }
                let count = daily[day] ?? 0
                col.append(HeatmapCell(date: day, count: count, level: level(for: count)))
            }
            grid.append(col)
        }
        return grid
    }

    static func dateDividerLabel(iso: String, now: Date = Date(), timeZone: TimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current) -> String {
        let dayPart = String(iso.prefix(10))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let df = DateFormatter()
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd"
        let todayStr = df.string(from: now)
        if dayPart == todayStr { return "今天" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), dayPart == df.string(from: y) {
            return "昨天"
        }
        let thisYear = String(todayStr.prefix(4))
        if dayPart.hasPrefix(thisYear), dayPart.count == 10 {
            let m = Int(dayPart.dropFirst(5).prefix(2)) ?? 0
            let d = Int(dayPart.suffix(2)) ?? 0
            return "\(m) 月 \(d) 日"
        }
        if dayPart.count == 10 {
            let y = dayPart.prefix(4)
            let m = Int(dayPart.dropFirst(5).prefix(2)) ?? 0
            let d = Int(dayPart.suffix(2)) ?? 0
            return "\(y) 年 \(m) 月 \(d) 日"
        }
        return dayPart
    }
}
