import SwiftUI
import Charts
import AppKit

struct InsightsPane: View {
    @EnvironmentObject var desk: Desk
    let onJump: (String, String) -> Void

    @State private var sources = [SourceRecord]()
    @State private var selectedSourceId = ""
    @State private var stats: QuickStats?
    @State private var scope = "year"
    @State private var periodValue = String(Calendar.current.component(.year, from: Date()))
    @State private var busy = false
    @State private var status = ""

    private var selectedSource: SourceRecord? {
        sources.first(where: { $0.sourceId == selectedSourceId })
    }

    private func friendly(_ src: SourceRecord) -> String {
        let clientName = desk.clients.first(where: { $0.bundle == src.bundleId })?.name
        return src.friendlyName(customLabels: desk.accountLabels, clientName: clientName)
    }

    func loadSources() {
        Task {
            if let (list, _) = try? await Task.detached(priority: .userInitiated, operation: { try SourceInspector.scan() }).value {
                let ready = list.filter { $0.cache?.ready == true }
                sources = ready
                if selectedSourceId.isEmpty || !ready.contains(where: { $0.sourceId == selectedSourceId }) {
                    selectedSourceId = ready.first?.sourceId ?? ""
                }
                loadStats()
            }
        }
    }

    func loadStats() {
        guard let src = selectedSource, let cacheDir = src.cache?.cacheDir else { stats = nil; return }
        busy = true
        let url = URL(fileURLWithPath: cacheDir)
        let aid = src.accountId
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                LocalStore(cacheDir: url, accountId: aid).quickStats()
            }.value
            stats = result
            busy = false
        }
    }

    func generateHTMLReport() {
        guard let src = selectedSource else { return }
        let panel = NSSavePanel()
        let stamp = scope == "all" ? "All" : periodValue
        panel.nameFieldStringValue = "WeChat-\(friendly(src))-\(stamp).html"
        panel.prompt = "生成报告"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        busy = true
        let sid = src.sourceId, sc = scope, val = periodValue, owner = friendly(src)
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                Result { try SourceInspector.generateReport(sourceId: sid, scope: sc, value: val, ownerLabel: owner, outputHTML: dest) }
            }.value
            busy = false
            switch res {
            case .success(let (url, total)):
                status = "已生成（\(total.formatted()) 条）"
                NSWorkspace.shared.open(url)
            case .failure(let err):
                status = err.localizedDescription
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    if !sources.isEmpty {
                        Picker("", selection: $selectedSourceId) {
                            ForEach(sources) { src in
                                Text(friendly(src)).tag(src.sourceId)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }
                    Spacer()
                    Picker("", selection: $scope) {
                        Text("年度").tag("year")
                        Text("季度").tag("quarter")
                        Text("多年").tag("multi_year")
                        Text("全部").tag("all")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    if scope != "all" {
                        TextField(scope == "quarter" ? "2026-Q4" : (scope == "multi_year" ? "2024-2026" : "2026"), text: $periodValue)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 98)
                    }
                    Button { generateHTMLReport() } label: {
                        Label("生成报告", systemImage: "sparkles")
                    }
                    .primaryGlassButton()
                    .disabled(busy || selectedSource == nil)
                }

                if !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }

                if let s = stats {
                    let arch = InsightsEngine.archetype(hourly: s.hourlyCounts, sent: s.sentCount, received: s.receivedCount, longestStreak: s.longestStreak)
                    let analogy = InsightsEngine.messageAnalogy(totalMessages: s.totalMessages)

                    // Playful, warm chat archetype hero card
                    HStack(spacing: 16) {
                        Text(arch.emoji)
                            .font(.system(size: 40))
                            .frame(width: 62, height: 62)
                            .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(arch.title).font(.title3.bold())
                                Text(analogy)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.teal)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Color.teal.opacity(0.12), in: Capsule())
                            }
                            Text(arch.tagline).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(20)
                    .liquidCard()

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                        metricCard("消息总数", "\(s.totalMessages.formatted())", icon: "bubble.left.and.bubble.right.fill", tint: .teal)
                        metricCard("活跃天数", "\(s.activeDays)", icon: "calendar", tint: .indigo)
                        metricCard("最长连续", "\(s.longestStreak) 天", icon: "flame.fill", tint: .orange)
                        let peak = s.hourlyCounts.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
                        metricCard("黄金时段", String(format: "%02d:00", peak), icon: "moon.stars.fill", tint: .blue)
                    }

                    // GitHub-style contribution heatmap
                    let heatmap = InsightsEngine.buildHeatmap(daily: s.dailyMap, weeks: 22)
                    if !heatmap.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("活跃热力图").font(.headline)
                                Spacer()
                                HStack(spacing: 4) {
                                    Text("少").font(.caption2).foregroundStyle(.secondary)
                                    ForEach(0..<5, id: \.self) { lvl in
                                        RoundedRectangle(cornerRadius: 3).fill(heatColor(lvl)).frame(width: 10, height: 10)
                                    }
                                    Text("多").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 4) {
                                ForEach(Array(heatmap.enumerated()), id: \.offset) { _, col in
                                    VStack(spacing: 4) {
                                        ForEach(col) { cell in
                                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                                .fill(heatColor(cell.level))
                                                .frame(maxWidth: .infinity)
                                                .aspectRatio(1, contentMode: .fit)
                                                .help("\(cell.date.formatted(date: .numeric, time: .omitted)) · \(cell.count) 条")
                                        }
                                    }
                                }
                            }
                        }
                        .padding(20)
                        .liquidCard()
                    }

                    // 24h rhythm chart
                    VStack(alignment: .leading, spacing: 10) {
                        Text("24 小时节奏").font(.headline)
                        Chart(Array(s.hourlyCounts.enumerated()), id: \.offset) { hour, count in
                            BarMark(x: .value("Hour", hour), y: .value("Count", count))
                                .foregroundStyle(LinearGradient(colors: [.teal, .cyan], startPoint: .bottom, endPoint: .top))
                                .cornerRadius(4)
                        }
                        .chartXAxis {
                            AxisMarks(values: [0, 6, 12, 18, 23]) { val in
                                if let h = val.as(Int.self) { AxisValueLabel("\(h)h") }
                            }
                        }
                        .frame(height: 140)
                    }
                    .padding(20)
                    .liquidCard()

                    // Message type composition bar
                    if !s.typeSlices.isEmpty {
                        let sum = max(1, s.typeSlices.reduce(0) { $0 + $1.count })
                        let colors: [Color] = [.teal, .blue, .indigo, .cyan, .orange, .gray]
                        VStack(alignment: .leading, spacing: 10) {
                            Text("消息构成").font(.headline)
                            GeometryReader { geo in
                                HStack(spacing: 2) {
                                    ForEach(Array(s.typeSlices.enumerated()), id: \.element.id) { idx, slice in
                                        let w = max(4, geo.size.width * CGFloat(slice.count) / CGFloat(sum))
                                        RoundedRectangle(cornerRadius: 4).fill(colors[idx % colors.count]).frame(width: w)
                                    }
                                }
                            }
                            .frame(height: 12)
                            .clipShape(Capsule())
                            HStack(spacing: 14) {
                                ForEach(Array(s.typeSlices.enumerated()), id: \.element.id) { idx, slice in
                                    let pct = Double(slice.count) / Double(sum) * 100
                                    HStack(spacing: 5) {
                                        Circle().fill(colors[idx % colors.count]).frame(width: 7, height: 7)
                                        Text("\(slice.label) \(String(format: "%.0f%%", pct))").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(20)
                        .liquidCard()
                    }

                    // On This Day
                    if !s.onThisDay.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("那年今日", systemImage: "clock.arrow.circlepath").font(.headline)
                            ForEach(s.onThisDay.prefix(4)) { mem in
                                Button {
                                    if let src = selectedSource { onJump(src.sourceId, mem.username) }
                                } label: {
                                    HStack(spacing: 12) {
                                        MonogramAvatar(name: mem.conversation, size: 32, masked: desk.privacyMode)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text(mem.conversation).font(.subheadline.bold()).privacyMask(desk.privacyMode)
                                                Text("\(mem.yearsAgo) 年前").font(.caption2).foregroundStyle(.teal)
                                            }
                                            Text(mem.text).font(.caption).foregroundStyle(.secondary).lineLimit(1).privacyMask(desk.privacyMode)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                    }
                                    .padding(10)
                                }
                                .buttonStyle(.plain)
                                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                        .padding(20)
                        .liquidCard()
                    }
                } else if busy {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "chart.bar.doc.horizontal").font(.system(size: 36)).foregroundStyle(.teal)
                        Text("先在「聊天」解锁一个账号").font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                    .liquidCard()
                }
            }
            .padding(24)
        }
        .onAppear { loadSources() }
        .onChange(of: selectedSourceId) { _ in loadStats() }
        .onChange(of: scope) { newScope in
            let cal = Calendar.current
            let y = cal.component(.year, from: Date())
            if newScope == "year" { periodValue = "\(y)" }
            else if newScope == "quarter" {
                let q = ((cal.component(.month, from: Date()) - 1) / 3) + 1
                periodValue = "\(y)-Q\(q)"
            } else if newScope == "multi_year" { periodValue = "\(y - 2)-\(y)" }
        }
    }

    private func heatColor(_ level: Int) -> Color {
        switch level {
        case 1: return Color.teal.opacity(0.28)
        case 2: return Color.teal.opacity(0.50)
        case 3: return Color.teal.opacity(0.74)
        case 4: return Color.teal
        default: return Color.primary.opacity(0.06)
        }
    }

    private func metricCard(_ label: String, _ value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint).font(.callout)
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .liquidCard(cornerRadius: 18)
    }
}
