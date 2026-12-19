import SwiftUI
import Charts

// MARK: - History data (OMP `usage --history --json`)

private struct HistoryEntry: Decodable {
    let recordedAt: Double
    let provider: String
    let accountKey: String?
    let email: String?
    let accountId: String?
    let limitId: String
    let label: String?
    let windowLabel: String?
    let usedFraction: Double?
    let status: String?
    let resetsAt: Double?

    var key: String { accountKey ?? "" }
}

/// Decodes `entries` one by one so a single malformed record never discards the history.
private struct HistoryFile: Decodable {
    let entries: [HistoryEntry]

    private enum Keys: String, CodingKey { case entries }
    private struct Skip: Decodable {}

    init(from decoder: Decoder) throws {
        var list = try decoder.container(keyedBy: Keys.self).nestedUnkeyedContainer(forKey: .entries)
        var result: [HistoryEntry] = []
        while !list.isAtEnd {
            if let entry = try? list.decode(HistoryEntry.self) { result.append(entry) }
            else { _ = try? list.decode(Skip.self) }
        }
        entries = result
    }
}

/// All history rows OMP recorded for one credential of one provider.
private struct AccountGroup {
    let key: String
    let entries: [HistoryEntry]
    let emails: Set<String>
    let ids: Set<String>
    let latest: Double

    init(key: String, entries: [HistoryEntry]) {
        self.key = key
        self.entries = entries
        emails = Set(entries.compactMap { $0.email?.lowercased() })
        ids = Set(entries.compactMap { $0.accountId?.lowercased() })
        latest = entries.map(\.recordedAt).max() ?? 0
    }

    var hasIdentity: Bool { !emails.isEmpty || !ids.isEmpty }

    func idMatches(_ report: Report) -> Bool {
        guard let id = report.metadata?.accountId?.lowercased(), !id.isEmpty else { return false }
        return ids.contains(id) || key.lowercased().contains(id)
    }

    func emailMatches(_ report: Report) -> Bool {
        guard let email = report.metadata?.email?.lowercased(), !email.isEmpty else { return false }
        return emails.contains(email) || key.lowercased().contains(email)
    }

    /// True when nothing proves this group belongs to a different account than `report`.
    func compatible(with report: Report) -> Bool {
        !hasIdentity || (report.metadata?.email == nil && report.metadata?.accountId == nil)
    }
}

/// Pairs each live report with its recorded history. Live metadata (email, account id) is matched
/// against the identity stored with each history row; credentials stored only as opaque secrets
/// (no identity on either side) are paired only when the pairing is unambiguous.
private func matchHistory(_ reports: [Report], _ entries: [HistoryEntry]) -> [[HistoryEntry]] {
    var groups: [String: [AccountGroup]] = [:]
    for (provider, list) in Dictionary(grouping: entries, by: \.provider) {
        groups[provider] = Dictionary(grouping: list, by: \.key)
            .map { AccountGroup(key: $0.key, entries: $0.value) }
            .sorted { $0.key < $1.key }
    }
    var result = Array(repeating: [HistoryEntry](), count: reports.count)
    var claimed = Set<String>()
    var unmatched: [String: [Int]] = [:]

    for (index, report) in reports.enumerated() {
        var hits = (groups[report.provider] ?? []).filter { $0.idMatches(report) || $0.emailMatches(report) }
        if hits.isEmpty { unmatched[report.provider, default: []].append(index); continue }
        if hits.count > 1 {
            let exact = hits.filter { $0.idMatches(report) }
            hits = exact.isEmpty ? hits : exact
            if hits.count > 1, let newest = hits.max(by: { $0.latest < $1.latest }) { hits = [newest] }
        }
        for group in hits {
            claimed.insert("\(report.provider)/\(group.key)")
            result[index] += group.entries
        }
    }
    for (provider, indices) in unmatched where indices.count == 1 {
        let index = indices[0]
        let free = (groups[provider] ?? []).filter {
            !claimed.contains("\(provider)/\($0.key)") && $0.compatible(with: reports[index])
        }
        if let pick = free.max(by: { $0.latest < $1.latest }) { result[index] = pick.entries }
    }
    return result
}

// MARK: - Model

private struct Sample: Identifiable {
    let id: Int
    let date: Date
    let value: Double
    let reset: Date?
    let cycle: Int
    /// Set on the first sample of a cycle that follows a reset: when the reset took effect.
    let boundary: Date?
}

private struct Segment: Identifiable {
    let id: Int
    let samples: [Sample]
}

private struct Forecast {
    enum Pace {
        case unknown(String)
        case idle
        case rate(Double)      // fraction of the limit per second
    }
    var pace: Pace
    var eta: TimeInterval?
    var atReset: Double?
    var runsOut = false
    var average: Double?       // fraction per day over the selected range

    var rate: Double? { if case .rate(let value) = pace { value } else { nil } }
}

private struct Allowance {
    let perDay: Bool
    let fraction: Double
    let units: Double?
}

private struct Track: Identifiable {
    let id: String
    let reportIndex: Int
    let providerName: String
    let providerFull: String
    let label: String
    let ordinal: Int?
    let email: String?
    let tint: Color
    let window: TimeInterval?
    let samples: [Sample]
    let current: Double
    let exhausted: Bool
    let reset: Date?
    let amount: Limit.Amount

    var name: String {
        var base = label
        let mentionsProvider = label.localizedCaseInsensitiveContains(providerFull)
            || (providerName.count > 2 && label.localizedCaseInsensitiveContains(providerName))
        if !mentionsProvider { base = "\(providerName) · \(label)" }
        return ordinal.map { "\(base) (\($0))" } ?? base
    }

    var windowName: String? {
        guard let window else { return nil }
        if window >= 86400 * 28 { return "monthly" }
        if window >= 86400 * 6 { return "weekly" }
        if window >= 86400 { return "daily" }
        return "\(Int((window / 3600).rounded()))h"
    }

    func segments(since start: Date) -> [Segment] {
        var order: [Int] = []
        var buckets: [Int: [Sample]] = [:]
        for sample in samples where sample.date >= start {
            if buckets[sample.cycle] == nil { order.append(sample.cycle) }
            buckets[sample.cycle, default: []].append(sample)
        }
        return order.map { Segment(id: $0, samples: buckets[$0] ?? []) }
    }

    func nearest(to date: Date, within limit: TimeInterval = .infinity) -> Sample? {
        guard let best = samples.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(best.date.timeIntervalSince(date)) <= limit else { return nil }
        return best
    }

    func forecast(days: Int, now: Date) -> Forecast {
        guard !exhausted, current < 1 else {
            return Forecast(pace: .unknown("Limit reached"), eta: 0, atReset: 1, runsOut: true)
        }
        let cycleID = samples.last?.cycle ?? 0
        let cycle = samples.filter { $0.cycle == cycleID }
        var forecast = Forecast(pace: .unknown("Not enough history in this cycle yet"))
        forecast.average = averagePerDay(days: days, now: now)
        guard cycle.count >= 2 else { return forecast }

        let lookback = max(2 * 3600, min((window ?? 7 * 86400) / 2, 48 * 3600))
        var recent = cycle.filter { $0.date >= now.addingTimeInterval(-lookback) }
        if recent.count < 3 { recent = cycle }
        guard let first = recent.first, let last = recent.last,
              last.date.timeIntervalSince(first.date) >= 1200 else {
            forecast.pace = .unknown("Need at least 20 minutes of history in this cycle")
            return forecast
        }
        // Least-squares slope of usage over time.
        let xs = recent.map { $0.date.timeIntervalSince(first.date) }
        let ys = recent.map(\.value)
        let n = Double(recent.count)
        let meanX = xs.reduce(0, +) / n, meanY = ys.reduce(0, +) / n
        var covariance = 0.0, variance = 0.0
        for (x, y) in zip(xs, ys) { covariance += (x - meanX) * (y - meanY); variance += (x - meanX) * (x - meanX) }
        let slope = variance > 0 ? covariance / variance : 0
        guard slope > 1e-9 else { forecast.pace = .idle; return forecast }

        forecast.pace = .rate(slope)
        let eta = (1 - current) / slope
        forecast.eta = eta
        if let reset {
            let remaining = reset.timeIntervalSince(now)
            if remaining > 0 {
                forecast.atReset = current + slope * remaining
                forecast.runsOut = eta < remaining
            }
        }
        return forecast
    }

    /// Mean consumption per day over the visible range, summed across reset cycles.
    private func averagePerDay(days: Int, now: Date) -> Double? {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        let visible = samples.filter { $0.date >= start }
        guard let first = visible.first, let last = visible.last else { return nil }
        let span = last.date.timeIntervalSince(first.date)
        guard span >= 6 * 3600 else { return nil }
        var consumed = 0.0
        for (cycle, group) in Dictionary(grouping: visible, by: \.cycle) {
            guard let low = group.first, let high = group.last else { continue }
            consumed += high.value - low.value
            if cycle != first.cycle { consumed += low.value }   // usage before the first sample after a reset
        }
        return max(0, consumed) / (span / 86400)
    }

    func allowance(now: Date) -> Allowance? {
        guard !exhausted, current < 1, let reset else { return nil }
        let remaining = reset.timeIntervalSince(now)
        guard remaining > 60 else { return nil }
        let perDay = remaining >= 86400
        let divisor = remaining / (perDay ? 86400 : 3600)
        var units: Double?
        if amount.unit != "percent" {
            let left = amount.remaining ?? amount.limit.flatMap { limit in amount.used.map { limit - $0 } }
            units = left.map { max(0, $0) / divisor }
        }
        return Allowance(perDay: perDay, fraction: (1 - current) / divisor, units: units)
    }

    /// Fraction of the window that has elapsed, when both reset time and window length are known.
    func elapsedFraction(now: Date) -> Double? {
        guard let window, let reset else { return nil }
        let remaining = reset.timeIntervalSince(now)
        guard remaining > 0, remaining <= window * 1.05 else { return nil }
        return min(1, max(0, 1 - remaining / window))
    }
}

private func windowSeconds(_ limit: Limit) -> TimeInterval? {
    for token in [limit.window?.id, limit.id, limit.label].compactMap({ $0?.lowercased() }) {
        if token.contains("month") { return 30 * 86400 }
        if token.contains("week") { return 7 * 86400 }
        if token.contains("daily") { return 86400 }
        if let match = token.firstMatch(of: /(\d+)\s*(hours?|hrs?|h|days?|d)\b/), let value = Double(match.1) {
            return value * (match.2.hasPrefix("h") ? 3600 : 86400)
        }
    }
    return nil
}

private func providerTint(_ provider: String) -> Color {
    switch provider {
    case "anthropic": Color(red: 0.82, green: 0.4, blue: 0.24)
    case "github-copilot": .purple
    case "opencode-go": .blue
    case "openai-codex": .teal
    default: .indigo
    }
}

private func buildTracks(_ snapshot: Snapshot, entries: [HistoryEntry]) -> [Track] {
    let reports = snapshot.reports
    let matched = matchHistory(reports, entries)
    var tracks: [Track] = []
    for (index, report) in reports.enumerated() {
        let siblings = reports.indices.filter { reports[$0].provider == report.provider }
        let ordinal = siblings.count > 1 ? (siblings.firstIndex(of: index) ?? 0) + 1 : nil
        let accountEntries = matched[index]
        for limit in report.limits {
            guard let live = limit.amount.fraction else { continue }
            let duration = windowSeconds(limit)
            var rows = accountEntries.filter { $0.limitId == limit.id }
            if rows.isEmpty {
                // Different id scheme between live and history: fall back to label, then to unique window length.
                rows = accountEntries.filter { ($0.label ?? "").caseInsensitiveCompare(limit.label) == .orderedSame }
            }
            rows.sort { $0.recordedAt < $1.recordedAt }

            var points: [(date: Date, value: Double, reset: Date?)] = []
            for row in rows {
                guard let value = row.usedFraction, value.isFinite else { continue }
                let date = Date(timeIntervalSince1970: row.recordedAt / 1000)
                let reset = row.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) }
                let point = (date: date, value: min(1, max(0, value)), reset: reset)
                if let last = points.last, last.date == date { points[points.count - 1] = point } else { points.append(point) }
            }
            let current = min(1, max(0, live))
            let now = report.fetchedAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
            let livePoint = (date: now, value: current, reset: limit.reset)
            if let last = points.last, now.timeIntervalSince(last.date) < 60 {
                points[points.count - 1] = livePoint
            } else if points.last.map({ now > $0.date }) ?? true {
                points.append(livePoint)
            }

            // Split into cycles wherever usage resets.
            var samples: [Sample] = []
            var cycle = 0
            for (i, point) in points.enumerated() {
                var boundary: Date?
                if i > 0 {
                    let previous = points[i - 1]
                    var reset = point.value < previous.value - 0.02
                    if let due = previous.reset, point.date >= due { reset = true }
                    else if let before = previous.reset, let after = point.reset,
                            after.timeIntervalSince(before) > max(600, (duration ?? 0) * 0.05) { reset = true }
                    if reset {
                        cycle += 1
                        if let due = previous.reset, due >= previous.date, due <= point.date { boundary = due }
                        else { boundary = point.date }
                    }
                }
                samples.append(Sample(id: i, date: point.date, value: point.value, reset: point.reset, cycle: cycle, boundary: boundary))
            }
            tracks.append(Track(
                id: report.key(for: limit), reportIndex: index, providerName: report.names.short,
                providerFull: report.names.full, label: limit.label, ordinal: ordinal,
                email: report.metadata?.email, tint: providerTint(report.provider).opacity(ordinal.map { 1 - 0.3 * Double(min($0, 3) - 1) } ?? 1),
                window: duration, samples: samples, current: current,
                exhausted: limit.status == "exhausted" || current >= 1, reset: limit.reset, amount: limit.amount))
        }
    }
    return tracks
}

// MARK: - Formatting

private func duration(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 1440 { return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m" }
    let days = minutes / 1440, hours = minutes / 60 % 24
    if days >= 100 { return "\(days)d" }
    return hours == 0 ? "\(days)d" : "\(days)d \(hours)h"
}

private func percent(_ fraction: Double, _ digits: ClosedRange<Int> = 0...0) -> String {
    fraction.formatted(.percent.precision(.fractionLength(digits)))
}

private func amountText(_ value: Double) -> String {
    value.formatted(.number.precision(.significantDigits(1...3)))
}

// MARK: - View

struct InsightsView: View {
    let snapshot: Snapshot

    @AppStorage("insightsDays") private var storedDays = 7
    @AppStorage("insightsTrack") private var storedTrack = ""
    @AppStorage("showAccounts") private var showAccounts = false
    @State private var entries: [HistoryEntry]?
    @State private var loadedAt: Date?
    @State private var loading = false
    @State private var failed = false
    @State private var tracks: [Track] = []
    @State private var selection: Date?
    @State private var compareSelection: Date?

    init(snapshot: Snapshot) { self.snapshot = snapshot }

    private var days: Int { storedDays == 30 ? 30 : 7 }

    private var stamp: String {
        snapshot.reports.map { report in
            report.limits.map { "\(report.key(for: $0))|\($0.amount.fraction ?? -1)|\($0.window?.resetsAt ?? 0)|\($0.status ?? "")" }
                .joined(separator: ";") + "@\(report.fetchedAt ?? 0)"
        }.joined(separator: "\n")
    }

    var body: some View {
        let now = Date()
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    Color.clear.frame(height: 0).id("top")
                    controls
                    if let track = selectedTrack {
                        detail(track, now: now)
                        comparison(now: now, proxy: proxy)
                        Text("Projections assume your recent pace continues. History comes from OMP's hourly usage snapshots.")
                            .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).padding(.horizontal, 8)
                    } else {
                        emptyState
                    }
                }.padding(.horizontal, 12).padding(.vertical, 4)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .task(id: stamp) { await refresh(force: false) }
        .onChange(of: storedDays) { selection = nil; compareSelection = nil }
        .onChange(of: storedTrack) { selection = nil }
    }

    private var selectedTrack: Track? {
        tracks.first { $0.id == storedTrack } ?? tracks.max { $0.current < $1.current }
    }

    // MARK: Loading

    private func refresh(force: Bool) async {
        let stale = loadedAt.map { Date().timeIntervalSince($0) > 300 } ?? true
        if (force || stale || failed) && !loading {
            loading = true
            let result = await Task.detached(priority: .utility) { () -> [HistoryEntry]? in
                guard let data = OMP.historyData() else { return nil }
                return (try? JSONDecoder().decode(HistoryFile.self, from: data))?.entries
            }.value
            loading = false
            if let result { entries = result; failed = false; loadedAt = Date() } else { failed = true }
        }
        guard !Task.isCancelled else { return }
        tracks = buildTracks(snapshot, entries: entries ?? [])
    }

    // MARK: Sections

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("Limit", selection: Binding(get: { selectedTrack?.id ?? "" }, set: { storedTrack = $0 })) {
                ForEach(tracks) { track in
                    Text(showAccounts ? track.email.map { "\(track.name) · \($0)" } ?? track.name : track.name).tag(track.id)
                }
            }.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity).disabled(tracks.isEmpty)
            Picker("Range", selection: Binding(get: { days }, set: { storedDays = $0 })) {
                Text("7d").tag(7)
                Text("30d").tag(30)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 96)
            Button { Task { await refresh(force: true) } } label: {
                Group {
                    if loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }.frame(width: 24, height: 24).background(.quaternary, in: Circle())
            }.disabled(loading).help("Reload history")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("No limits to analyze").font(.headline)
            Text("Usage insights appear once OMP reports a limit with a usage percentage.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.top, 70).padding(.horizontal, 20)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 13).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.07)))
    }

    // MARK: Detail

    private func detail(_ track: Track, now: Date) -> some View {
        let forecast = track.forecast(days: days, now: now)
        return VStack(spacing: 12) {
            card {
                VStack(alignment: .leading, spacing: 8) {
                    readout(track, now: now)
                    historyChart(track, forecast: forecast, now: now)
                    coverage(track, now: now)
                }
            }
            verdictBanner(track, forecast: forecast, now: now)
            tiles(track, forecast: forecast, now: now)
        }
    }

    private func readout(_ track: Track, now: Date) -> some View {
        let sample = selection.flatMap { track.nearest(to: $0) }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let sample {
                    Text(sample.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                        .font(.caption).foregroundStyle(.secondary)
                } else if let reset = track.reset {
                    Text(reset > now ? "Resets in \(duration(reset.timeIntervalSince(now)))" : "Reset due")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Now").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if let sample {
                if let delta = delta(of: sample, in: track) {
                    Text(delta).font(.caption).foregroundStyle(.secondary)
                }
                Text(percent(sample.value, 0...1)).font(.title3.weight(.semibold)).monospacedDigit()
            } else {
                Text(percent(track.current, 0...1)).font(.title3.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(track.exhausted ? Color.red : Color.primary)
            }
        }
    }

    private func delta(of sample: Sample, in track: Track) -> String? {
        guard sample.id > 0, let previous = track.samples.first(where: { $0.id == sample.id - 1 }) else { return nil }
        if sample.cycle != previous.cycle { return "after reset" }
        let change = sample.value - previous.value
        guard abs(change) >= 0.0005 else { return "±0" }
        return (change > 0 ? "+" : "") + (change * 100).formatted(.number.precision(.fractionLength(0...1))) + " pts"
    }

    @ViewBuilder
    private func historyChart(_ track: Track, forecast: Forecast, now: Date) -> some View {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        let segments = track.segments(since: start)
        let visibleCount = segments.reduce(0) { $0 + $1.samples.count }
        if visibleCount >= 2 {
            let projection = projection(track, forecast: forecast, now: now)
            let end = projection?.end ?? now
            let picked = selection.flatMap { track.nearest(to: $0) }
            Chart {
                RuleMark(y: .value("Limit", 1)).foregroundStyle(.red.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                ForEach(segments) { segment in
                    if let boundary = segment.samples.first?.boundary {
                        RuleMark(x: .value("Reset", boundary)).foregroundStyle(.secondary.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                    ForEach(segment.samples) { sample in
                        AreaMark(x: .value("Time", sample.date), yStart: .value("Base", 0),
                                 yEnd: .value("Used", sample.value), series: .value("Cycle", segment.id))
                            .foregroundStyle(LinearGradient(colors: [track.tint.opacity(0.3), track.tint.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", sample.date), y: .value("Used", sample.value),
                                 series: .value("Cycle", segment.id))
                            .foregroundStyle(track.tint).lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                            .interpolationMethod(.monotone)
                        if visibleCount <= 48 {
                            PointMark(x: .value("Time", sample.date), y: .value("Used", sample.value))
                                .symbolSize(14).foregroundStyle(track.tint)
                        }
                    }
                }
                if let projection, let origin = track.samples.last {
                    LineMark(x: .value("Time", origin.date), y: .value("Used", origin.value), series: .value("Cycle", -1))
                        .foregroundStyle(projection.color)
                    LineMark(x: .value("Time", projection.end), y: .value("Used", projection.value), series: .value("Cycle", -1))
                        .foregroundStyle(projection.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                if let reset = track.reset, reset > now, reset <= end {
                    RuleMark(x: .value("Reset", reset)).foregroundStyle(.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if let picked {
                    RuleMark(x: .value("Selected", picked.date)).foregroundStyle(.secondary.opacity(0.5))
                    PointMark(x: .value("Time", picked.date), y: .value("Used", picked.value))
                        .symbolSize(60).foregroundStyle(track.tint)
                }
            }
            .chartXSelection(value: $selection)
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...1.05)
            .chartYAxis {
                AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let fraction = value.as(Double.self) { Text(percent(fraction)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: days == 7 ? 1 : 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: days == 7 ? .dateTime.weekday(.narrow) : .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 170)
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            if loading && entries == nil {
                ProgressView().controlSize(.small)
                Text("Loading history…").font(.callout).foregroundStyle(.secondary)
            } else if failed && entries == nil {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("History unavailable").font(.callout.weight(.medium))
                Text("Couldn't read history from OMP. Live figures below still work.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Retry") { Task { await refresh(force: true) } }.buttonStyle(.bordered).controlSize(.small)
            } else {
                Image(systemName: "hourglass").foregroundStyle(.secondary)
                Text("Collecting history").font(.callout.weight(.medium))
                Text("OMP records usage hourly. Trends appear after a couple of snapshots.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.frame(maxWidth: .infinity).frame(height: 170).padding(.horizontal, 12)
    }

    @ViewBuilder
    private func coverage(_ track: Track, now: Date) -> some View {
        if let first = track.samples.first, track.samples.count >= 2 {
            let span = now.timeIntervalSince(first.date)
            if span < Double(days) * 86400 * 0.9 {
                Text("Showing \(duration(span)) of recorded history")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private struct Projection {
        let end: Date
        let value: Double
        let color: Color
    }

    private func projection(_ track: Track, forecast: Forecast, now: Date) -> Projection? {
        guard let rate = forecast.rate, let origin = track.samples.last else { return nil }
        let horizon = now.addingTimeInterval(Double(days) * 86400 * 0.25)
        var end = horizon
        if forecast.runsOut, let eta = forecast.eta { end = min(end, now.addingTimeInterval(eta)) }
        else if let reset = track.reset, reset > now { end = min(end, reset) }
        guard end > now.addingTimeInterval(60) else { return nil }
        let value = min(1, origin.value + rate * end.timeIntervalSince(origin.date))
        return Projection(end: end, value: value, color: forecast.runsOut ? .red : .secondary)
    }

    // MARK: Burn rate, exhaustion, allowance

    private func verdict(_ track: Track, forecast: Forecast, now: Date) -> (symbol: String, text: String, color: Color) {
        if track.exhausted {
            let tail = track.reset.map { $0 > now ? " Resets in \(duration($0.timeIntervalSince(now)))." : " Reset is due." } ?? ""
            return ("exclamationmark.octagon.fill", "Limit reached.\(tail)", .red)
        }
        switch forecast.pace {
        case .unknown(let reason):
            return ("hourglass", "\(reason). Projections need more snapshots.", .secondary)
        case .idle:
            return ("moon.zzz.fill", "No recent usage — nothing to project.", .secondary)
        case .rate:
            guard let eta = forecast.eta else { return ("questionmark.circle", "No projection available.", .secondary) }
            if forecast.runsOut, let reset = track.reset {
                let early = reset.timeIntervalSince(now) - eta
                return ("flame.fill", "At this pace you run out in \(duration(eta)) — \(duration(early)) before reset.", .red)
            }
            if let projected = forecast.atReset {
                let color: Color = projected >= 0.85 ? .orange : .green
                return (projected >= 0.85 ? "gauge.with.dots.needle.67percent" : "checkmark.circle.fill",
                        "Should last until reset, ending near \(percent(min(1, projected))) used.", color)
            }
            return ("gauge.with.dots.needle.67percent", "At this pace the limit runs out in \(duration(eta)).", eta < 86400 ? .orange : .secondary)
        }
    }

    private func verdictBanner(_ track: Track, forecast: Forecast, now: Date) -> some View {
        let result = verdict(track, forecast: forecast, now: now)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: result.symbol).foregroundStyle(result.color).frame(width: 18)
            Text(result.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(result.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
    }

    private func rateText(_ rate: Double, perDay: Bool) -> String {
        let scaled = rate * (perDay ? 86400 : 3600) * 100
        return scaled.formatted(.number.precision(.fractionLength(0...1))) + (perDay ? "%/day" : "%/h")
    }

    private func tiles(_ track: Track, forecast: Forecast, now: Date) -> some View {
        let perDay = (track.window ?? 86400) >= 86400
        let allowance = track.allowance(now: now)

        let burnValue: String, burnCaption: String
        switch forecast.pace {
        case .rate(let rate): burnValue = rateText(rate, perDay: perDay); burnCaption = "Recent pace"
        case .idle: burnValue = "Idle"; burnCaption = "No recent usage"
        case .unknown: burnValue = "—"; burnCaption = track.exhausted ? "Limit reached" : "Not enough data"
        }
        let average = forecast.average.map { "Avg \(percent($0, 0...1))/day over \(days)d" }

        let etaValue: String, etaCaption: String
        if track.exhausted { etaValue = "Now"; etaCaption = "Limit reached" }
        else if let eta = forecast.eta {
            etaValue = eta > 86400 * 365 ? ">1y" : "~" + duration(eta)
            if let reset = track.reset, reset > now {
                etaCaption = forecast.runsOut ? "Before reset in \(duration(reset.timeIntervalSince(now)))" : "After reset in \(duration(reset.timeIntervalSince(now)))"
            } else { etaCaption = "At recent pace" }
        } else if case .idle = forecast.pace { etaValue = "—"; etaCaption = "Not at current pace" }
        else { etaValue = "—"; etaCaption = "Not enough data" }

        let allowanceValue: String, allowanceCaption: String
        if let allowance {
            let unit = allowance.perDay ? "day" : "hour"
            allowanceValue = (allowance.fraction * 100).formatted(.number.precision(.fractionLength(0...1))) + "%/" + (allowance.perDay ? "day" : "h")
            var parts: [String] = []
            if let units = allowance.units {
                parts.append("≈ \(amountText(units))\(track.amount.unit.map { " \($0)" } ?? "")/\(unit)")
            }
            if let elapsed = track.elapsedFraction(now: now) {
                parts.append("Even pace: \(percent(elapsed)) by now")
            }
            allowanceCaption = parts.isEmpty ? "To last until reset" : parts.joined(separator: " · ")
        } else {
            allowanceValue = "—"
            allowanceCaption = track.exhausted ? "Wait for reset" : "Reset time unknown"
        }

        var resetValue = "—", resetCaption = "No projection"
        if let projected = forecast.atReset {
            resetValue = forecast.runsOut ? "100%" : percent(min(1, projected))
            resetCaption = forecast.runsOut ? "Runs out first" : "Used when it resets"
        } else if track.exhausted { resetValue = "100%"; resetCaption = "Limit reached" }
        else if case .idle = forecast.pace { resetValue = percent(track.current); resetCaption = "Unchanged at reset" }

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            tile("Burn rate", burnValue, [burnCaption, average].compactMap { $0 }.joined(separator: " · "), "flame")
            tile("Time to exhaustion", etaValue, etaCaption, "timer",
                 color: forecast.runsOut || track.exhausted ? .red : Color.primary)
            tile("Allowance", allowanceValue, allowanceCaption, "calendar.badge.clock")
            tile("At reset", resetValue, resetCaption, "arrow.counterclockwise.circle",
                 color: forecast.runsOut ? .red : Color.primary)
        }
    }

    private func tile(_ title: String, _ value: String, _ caption: String, _ symbol: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.07)))
    }

    // MARK: Comparison

    private func comparison(now: Date, proxy: ScrollViewProxy) -> some View {
        // One headline limit per account: the one closest to running out.
        var headlines: [Track] = []
        for index in Set(tracks.map(\.reportIndex)).sorted() {
            if let best = tracks.filter({ $0.reportIndex == index }).max(by: { $0.current < $1.current }) { headlines.append(best) }
        }
        let rows = tracks.map { ($0, $0.forecast(days: days, now: now)) }.sorted { lhs, rhs in
            let l = lhs.1.runsOut ? 2 : 0, r = rhs.1.runsOut ? 2 : 0
            if l != r { return l > r }
            return (lhs.1.atReset ?? lhs.0.current) > (rhs.1.atReset ?? rhs.0.current)
        }
        return card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Provider comparison").font(.subheadline.weight(.semibold))
                if headlines.contains(where: { $0.samples.count >= 2 }) {
                    compareChart(headlines, now: now)
                }
                VStack(spacing: 0) {
                    ForEach(rows, id: \.0.id) { track, forecast in
                        compareRow(track, forecast, now: now)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                storedTrack = track.id
                                withAnimation { proxy.scrollTo("top", anchor: .top) }
                            }
                    }
                }
            }
        }
    }

    private func compareChart(_ headlines: [Track], now: Date) -> some View {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        let names = headlines.map(\.name)
        return VStack(alignment: .leading, spacing: 6) {
            compareReadout(headlines)
            Chart {
                ForEach(headlines) { track in
                    ForEach(track.segments(since: start)) { segment in
                        ForEach(segment.samples) { sample in
                            LineMark(x: .value("Time", sample.date), y: .value("Used", sample.value),
                                     series: .value("Series", "\(track.id)#\(segment.id)"))
                                .foregroundStyle(by: .value("Limit", track.name))
                                .lineStyle(StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                                .interpolationMethod(.monotone)
                        }
                    }
                }
                if let compareSelection {
                    RuleMark(x: .value("Selected", compareSelection)).foregroundStyle(.secondary.opacity(0.5))
                }
            }
            .chartForegroundStyleScale(domain: names, range: headlines.map(\.tint))
            .chartLegend(.hidden)
            .chartXSelection(value: $compareSelection)
            .chartXScale(domain: start...now)
            .chartYScale(domain: 0...1.05)
            .chartYAxis {
                AxisMarks(values: [0, 0.5, 1]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let fraction = value.as(Double.self) { Text(percent(fraction)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: days == 7 ? 1 : 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: days == 7 ? .dateTime.weekday(.narrow) : .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 120)
        }
    }

    private func compareReadout(_ headlines: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let compareSelection {
                Text(compareSelection.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 2) {
                ForEach(headlines) { track in
                    let value = compareSelection.map { selected in
                        track.nearest(to: selected, within: 6 * 3600).map { percent($0.value, 0...1) } ?? "—"
                    } ?? percent(track.current, 0...1)
                    HStack(spacing: 4) {
                        Circle().fill(track.tint).frame(width: 7, height: 7)
                        Text(track.name).lineLimit(1)
                        Text(value).fontWeight(.semibold).monospacedDigit()
                    }.font(.caption)
                }
            }
        }
    }

    private func compareRow(_ track: Track, _ forecast: Forecast, now: Date) -> some View {
        let selected = track.id == selectedTrack?.id
        let tail: String
        let tailColor: Color
        if track.exhausted { tail = "Limit reached"; tailColor = .red }
        else if forecast.runsOut, let eta = forecast.eta { tail = "Runs out in ~\(duration(eta))"; tailColor = .red }
        else if let projected = forecast.atReset { tail = "Ends near \(percent(min(1, projected)))"; tailColor = projected >= 0.85 ? .orange : .secondary }
        else if case .idle = forecast.pace { tail = "Idle"; tailColor = .secondary }
        else { tail = "Not enough data"; tailColor = .secondary }
        let average = forecast.average.map { "avg \(percent($0, 0...1))/day" } ?? "avg —"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(track.tint).frame(width: 7, height: 7)
                Text(track.name).font(.callout).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                if let window = track.windowName { Text(window).font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 4)
                Text(percent(track.current)).font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(track.exhausted ? Color.red : Color.primary)
            }
            GeometryReader { bounds in
                Capsule().fill(.primary.opacity(0.08)).overlay(alignment: .leading) {
                    Capsule().fill(track.exhausted ? Color.red : track.tint).frame(width: bounds.size.width * track.current)
                }
            }.frame(height: 4)
            HStack {
                Text(average).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(tail).foregroundStyle(tailColor)
            }.font(.caption).lineLimit(1)
        }.padding(.vertical, 6)
    }
}
