import Foundation
import WidgetKit

/// Publishes the current or pinned limits to the desktop widget extension.
@MainActor
enum WidgetBridge {
    private static let maxEntries = 6
    private static var lastContent: WidgetPayload?
    private static var lastReload = Date.distantPast

    /// - Parameters:
    ///   - keys: `Report.key(for:)` values of pinned limits. When none match, the limit with
    ///     the highest usage (the menu bar's choice) leads instead.
    ///   - remaining: show what is left rather than what is used.
    static func publish(snapshot: Snapshot, keys: [String], remaining: Bool) {
        var seen = Set<String>()
        var picked: [(report: Report, limit: Limit, pinned: Bool)] = []
        for key in keys where seen.insert(key).inserted {
            for report in snapshot.reports {
                if let limit = report.limits.first(where: { report.key(for: $0) == key }) {
                    picked.append((report, limit, true))
                }
            }
        }
        if picked.isEmpty, let (report, limit) = snapshot.selection(pin: "") {
            seen.insert(report.key(for: limit))
            picked.append((report, limit, false))
        }
        let others = snapshot.reports.flatMap { report in
            report.limits.compactMap { limit -> (report: Report, limit: Limit, pinned: Bool)? in
                limit.amount.fraction == nil || seen.contains(report.key(for: limit)) ? nil : (report, limit, false)
            }
        }.sorted { ($0.limit.amount.fraction ?? 0) > ($1.limit.amount.fraction ?? 0) }

        let entries = (picked + others).prefix(maxEntries).map { item in
            WidgetPayload.Entry(
                provider: item.report.names.short, label: item.limit.label, interval: item.limit.interval,
                used: item.limit.amount.fraction, detail: item.limit.amount.quantity,
                reset: item.limit.reset, pinned: item.pinned)
        }
        write(WidgetPayload(updated: Date(), remaining: remaining, entries: Array(entries)))
    }

    private static func write(_ payload: WidgetPayload) {
        let files = FileManager.default
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        do {
            try files.createDirectory(at: WidgetStorage.directoryURL, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try encoder.encode(payload).write(to: WidgetStorage.fileURL, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: WidgetStorage.fileURL.path)
        } catch {
            return
        }
        // Reload on visible changes; otherwise only refresh the widget's "updated" time occasionally.
        var content = payload
        content.updated = .distantPast
        let changed = content != lastContent
        if changed || -lastReload.timeIntervalSinceNow > 600 {
            lastContent = content
            lastReload = Date()
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetStorage.kind)
        }
    }
}
