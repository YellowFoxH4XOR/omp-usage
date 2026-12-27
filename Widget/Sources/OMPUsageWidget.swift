import SwiftUI
import WidgetKit

// MARK: - Timeline

struct UsageEntry: TimelineEntry {
    enum Content {
        case payload(WidgetPayload)
        case empty
    }
    let date: Date
    let content: Content
}

struct UsageProvider: TimelineProvider {
    static let refresh: TimeInterval = 15 * 60
    /// Data older than this is shown as stale rather than presented as current.
    static let stale: TimeInterval = refresh * 2

    func placeholder(in context: Context) -> UsageEntry {
        UsageEntry(date: .now, content: .payload(.sample))
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (UsageEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Self.load())
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<UsageEntry>) -> Void) {
        let entry = Self.load()
        // Views are rendered ahead of time, so redraw when a countdown ends or the data goes stale.
        var dates: Set<Date> = []
        if case .payload(let payload) = entry.content {
            dates = Set(payload.entries.compactMap(\.reset) + [payload.updated.addingTimeInterval(Self.stale)])
        }
        let later = dates.filter { $0 > entry.date }.sorted().map { UsageEntry(date: $0, content: entry.content) }
        completion(Timeline(entries: [entry] + later, policy: .after(entry.date.addingTimeInterval(Self.refresh))))
    }

    static func load() -> UsageEntry {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: WidgetStorage.fileURL),
              let payload = try? decoder.decode(WidgetPayload.self, from: data),
              payload.version == WidgetPayload.currentVersion,
              !payload.entries.isEmpty else {
            return UsageEntry(date: .now, content: .empty)
        }
        return UsageEntry(date: .now, content: .payload(payload))
    }
}

extension WidgetPayload {
    static let sample = WidgetPayload(
        updated: .now, remaining: false,
        entries: [
            .init(provider: "Claude", label: "5 hour", interval: "5h", used: 0.42, detail: nil,
                  reset: .now.addingTimeInterval(7_200), pinned: true),
            .init(provider: "Codex", label: "Weekly", interval: "7d", used: 0.71, detail: nil,
                  reset: .now.addingTimeInterval(180_000), pinned: false),
            .init(provider: "Copilot", label: "Monthly", interval: "1mo", used: 0.18, detail: "90 / 500 requests",
                  reset: .now.addingTimeInterval(900_000), pinned: false),
        ])
}

// MARK: - Views

private func usageColor(_ fraction: Double?) -> Color {
    switch fraction ?? 0 {
    case 0.95...: return .red
    case 0.8...: return .orange
    default: return .indigo
    }
}

private extension WidgetPayload {
    func shown(_ entry: Entry) -> Double? {
        entry.used.map { min(max(remaining ? 1 - $0 : $0, 0), 1) }
    }

    func percent(_ entry: Entry) -> String {
        shown(entry).map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–"
    }

    var caption: String { remaining ? "left" : "used" }

    func isStale(at now: Date) -> Bool { now.timeIntervalSince(updated) >= UsageProvider.stale }
}

private struct Resets: View {
    let reset: Date?
    let now: Date
    var body: some View {
        if let reset {
            if reset > now { Text("Resets in ") + Text(reset, style: .relative) } else { Text("Reset due") }
        } else {
            Text("")
        }
    }
}

private struct Bar: View {
    let value: Double?
    let color: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: proxy.size.width * (value ?? 0))
            }
        }.frame(height: 6)
    }
}

private struct Row: View {
    let payload: WidgetPayload
    let entry: WidgetPayload.Entry
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text([entry.provider, entry.label].joined(separator: " · "))
                    .font(.caption.weight(.medium)).lineLimit(1)
                if entry.pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.secondary) }
                Spacer(minLength: 4)
                Text(payload.percent(entry)).font(.caption.weight(.semibold).monospacedDigit())
            }
            Bar(value: payload.shown(entry), color: usageColor(entry.used))
            if entry.reset != nil {
                Resets(reset: entry.reset, now: now).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct Primary: View {
    let payload: WidgetPayload
    let entry: WidgetPayload.Entry
    let now: Date
    /// Replaces the countdown when the data is old, for layouts with no room for a separate line.
    var warnsWhenStale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(usageColor(entry.used))
                Text(entry.provider).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if entry.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Text(payload.percent(entry)).font(.system(size: 38, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.6).lineLimit(1)
            Text("\(entry.label) \(payload.caption)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Bar(value: payload.shown(entry), color: usageColor(entry.used))
            if warnsWhenStale, payload.isStale(at: now) {
                Freshness(payload: payload, now: now)
            } else {
                Resets(reset: entry.reset, now: now).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct Freshness: View {
    let payload: WidgetPayload
    let now: Date
    var body: some View {
        if payload.isStale(at: now) {
            Label("Updated \(payload.updated, style: .relative) ago", systemImage: "clock.badge.exclamationmark")
                .font(.caption2).foregroundStyle(.orange).lineLimit(1)
        } else {
            Text("Updated \(payload.updated, style: .time)").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
    }
}

struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageEntry

    var body: some View {
        switch entry.content {
        case .empty:
            VStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.0percent").font(.title2).foregroundStyle(.secondary)
                Text("No usage yet").font(.headline)
                Text("Open OMP Usage to publish your limits.").font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .payload(let payload):
            content(payload)
        }
    }

    @ViewBuilder private func content(_ payload: WidgetPayload) -> some View {
        let entries = payload.entries
        switch family {
        case .systemSmall:
            Primary(payload: payload, entry: entries[0], now: entry.date, warnsWhenStale: true)
        case .systemMedium:
            HStack(alignment: .top, spacing: 14) {
                Primary(payload: payload, entry: entries[0], now: entry.date).frame(maxWidth: 130)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(entries.dropFirst().prefix(3).enumerated()), id: \.offset) { _, item in
                        Row(payload: payload, entry: item, now: entry.date)
                    }
                    Spacer(minLength: 0)
                    Freshness(payload: payload, now: entry.date)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("OMP Usage").font(.headline)
                    Spacer()
                    Freshness(payload: payload, now: entry.date)
                }
                ForEach(Array(entries.prefix(6).enumerated()), id: \.offset) { _, item in
                    Row(payload: payload, entry: item, now: entry.date)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Widget

struct OMPUsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStorage.kind, provider: UsageProvider()) { entry in
            UsageWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("OMP Usage")
        .description("Your current or pinned Oh My Pi usage limits.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct OMPUsageWidgetBundle: WidgetBundle {
    var body: some Widget { OMPUsageWidget() }
}
