import Foundation

@main struct CoreTests {
    static func main() {
        // 1. Group prefix stripping
        let g = MessageParser.parse(raw: "wxid_abc:\n晚上吃火锅吗", baseType: 1, isGroup: true)
        precondition(g.style == .text && g.displayText == "晚上吃火锅吗", "group prefix failed: \(g)")

        // 2. Quote / reply XML (type 49, app type 57)
        let quoteXML = """
        <msg><appmsg><title>好的没问题</title><type>57</type><refermsg><content>明早十点开会吗</content></refermsg></appmsg></msg>
        """
        let q = MessageParser.parse(raw: quoteXML, baseType: 49, isGroup: false)
        precondition(q.style == .quote && q.title == "好的没问题" && q.subtitle.contains("明早十点开会"), "quote parse failed: \(q)")

        // 3. File card (app type 6)
        let fileXML = "<msg><appmsg><title>Q4规划.pdf</title><type>6</type><des>2.4 MB</des></appmsg></msg>"
        let f = MessageParser.parse(raw: fileXML, baseType: 49, isGroup: false)
        precondition(f.style == .file && f.title == "Q4规划.pdf", "file parse failed: \(f)")

        // 4. Merged forward (app type 19)
        let fwdXML = "<msg><appmsg><title>群聊的聊天记录</title><type>19</type><des>张三: 收到</des></appmsg></msg>"
        let fwd = MessageParser.parse(raw: fwdXML, baseType: 49, isGroup: false)
        precondition(fwd.style == .forward && fwd.displayText.contains("合并转发"), "forward parse failed: \(fwd)")

        // 5. Transfer & red packet
        let trXML = "<msg><appmsg><type>2000</type><wcpayinfo><feedesc>￥88.00</feedesc></wcpayinfo></appmsg></msg>"
        let tr = MessageParser.parse(raw: trXML, baseType: 49, isGroup: false)
        precondition(tr.style == .transfer && tr.title.contains("88.00"), "transfer parse failed: \(tr)")

        let rpXML = "<msg><appmsg><type>2001</type><wcpayinfo><sendertitle>恭喜发财</sendertitle></wcpayinfo></appmsg></msg>"
        let rp = MessageParser.parse(raw: rpXML, baseType: 49, isGroup: false)
        precondition(rp.style == .redPacket && rp.title == "恭喜发财", "redPacket parse failed: \(rp)")

        // 6. System XML cleanup
        let sysXML = "<sysmsg><sysmsgtemplate><content_template><template>${from} 拍了拍我</template></content_template></sysmsgtemplate></sysmsg>"
        let sys = MessageParser.parse(raw: sysXML, baseType: 10000, isGroup: false)
        precondition(sys.style == .system && sys.displayText.contains("拍了拍"), "system parse failed: \(sys)")

        // 7. Personality archetype
        var night = Array(repeating: 1, count: 24)
        night[0] = 30; night[1] = 25; night[23] = 20
        let arch = InsightsEngine.archetype(hourly: night, sent: 50, received: 50, longestStreak: 10)
        precondition(arch.title == "深夜思想家", "expected night owl, got \(arch.title)")

        let streakArch = InsightsEngine.archetype(hourly: Array(repeating: 5, count: 24), sent: 50, received: 50, longestStreak: 42)
        precondition(streakArch.title == "连续签到传奇", "expected streak legend, got \(streakArch.title)")

        // 8. Word count analogy
        precondition(InsightsEngine.messageAnalogy(totalMessages: 5000).contains("小王子"), "analogy failed")

        // 9. Heatmap grid shape (12 weeks x 7 days)
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = Date(timeIntervalSince1970: 1736000000)
        let grid = InsightsEngine.buildHeatmap(daily: [:], weeks: 12, now: now, timeZone: tz)
        precondition(grid.count == 12 && grid.allSatisfy { $0.count == 7 }, "heatmap shape failed")

        // 10. Date divider labels
        let todayLabel = InsightsEngine.dateDividerLabel(iso: "2025-01-04T22:00:00+08:00", now: now, timeZone: tz)
        precondition(todayLabel == "今天" || todayLabel.contains("1 月"), "date label unexpected: \(todayLabel)")
        let oldLabel = InsightsEngine.dateDividerLabel(iso: "2022-06-15T12:00:00+08:00", now: now, timeZone: tz)
        precondition(oldLabel == "2022 年 6 月 15 日", "old date label failed: \(oldLabel)")

        print("MessageParser and InsightsEngine OK")
    }
}
