import AppKit
import SwiftUI
import UserNotifications

private enum AlertKey {
    static let usage = "alerts.usage"
    static let reset = "alerts.reset"
    static let state = "alerts.state"
}

/// Notifications need a real app bundle; `swift run` binaries have none and would trap.
private var notificationsSupported: Bool { Bundle.main.bundleURL.pathExtension == "app" }

private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
    // The popover keeps the app active, so banners must be requested explicitly.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }
}

/// Alert progress for one limit within its current usage window.
struct AlertState: Codable, Equatable {
    static let thresholds = [80, 90, 100]

    var level = 0       // highest threshold reached in the current window
    var alerted = 0     // highest threshold already notified
    var resets: Double? // window reset time (ms since epoch) when last seen

    /// Records a new reading. Returns the threshold to notify, if any, and whether an exhausted limit reset.
    /// `notify` is false while usage alerts are off or not permitted, so nothing is marked as delivered.
    mutating func advance(fraction: Double, exhausted: Bool, resets next: Double?, now: Date, notify: Bool)
        -> (usage: Int?, reset: Bool) {
        let level = exhausted ? 100 : Self.thresholds.last { fraction * 100 >= Double($0) - 1e-9 } ?? 0
        let due = resets.map { now.timeIntervalSince1970 * 1000 >= $0 } ?? false
        // A rolling window's reset time creeps forward between refreshes; a new window jumps.
        let moved = resets.flatMap { old in next.map { $0 > old + 900_000 } } ?? false
        // Small drops around a threshold are not a new window. A large one is, even when the
        // provider keeps the same reset time (an early or manual reset).
        let renewed = (due && moved) || (level < self.level && (due || moved || fraction < 0.5))
        let reset = renewed && self.level == 100 && level < 100
        if renewed { self = AlertState() }
        if let next { resets = next }
        self.level = max(self.level, level)
        guard notify, level > alerted else { return (nil, reset) }
        alerted = level
        return (level, reset)
    }
}

/// Posts opt-in notifications when a limit crosses 80/90/100% and when an exhausted limit resets.
/// Each threshold is delivered once per usage window; progress persists across launches.
@MainActor
final class UsageAlerts {
    private let presenter = Presenter()
    private var states: [String: AlertState]

    init() {
        let saved = UserDefaults.standard.data(forKey: AlertKey.state)
        states = saved.flatMap { try? JSONDecoder().decode([String: AlertState].self, from: $0) } ?? [:]
        if notificationsSupported { UNUserNotificationCenter.current().delegate = presenter }
    }

    static func authorize() async -> Bool {
        guard notificationsSupported else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func update(_ snapshot: Snapshot) async {
        guard notificationsSupported else { return }
        let allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
        let defaults = UserDefaults.standard
        let usageOn = allowed && defaults.bool(forKey: AlertKey.usage)
        let resetOn = allowed && defaults.bool(forKey: AlertKey.reset)
        let previous = states

        for report in snapshot.reports {
            for limit in report.limits {
                guard let fraction = limit.amount.fraction else { continue }
                let key = report.key(for: limit)
                let due = states[key, default: AlertState()].advance(
                    fraction: fraction, exhausted: limit.status == "exhausted", resets: limit.window?.resetsAt,
                    now: Date(), notify: usageOn)
                if due.reset, resetOn { notifyReset(report, limit) }
                if let level = due.usage { notifyUsage(report, limit, key: key, level: level) }
            }
        }
        if states != previous, let data = try? JSONEncoder().encode(states) {
            defaults.set(data, forKey: AlertKey.state)
        }
    }

    private func title(_ report: Report, _ limit: Limit) -> String {
        "\(report.names.full) \(report.label(for: limit))"
    }

    private func notifyUsage(_ report: Report, _ limit: Limit, key: String, level: Int) {
        let content = UNMutableNotificationContent()
        content.title = level == 100 ? "\(title(report, limit)) limit reached" : "\(title(report, limit)) at \(level)%"
        var body = (limit.amount.percentage ?? "\(level)%") + " used"
        if let reset = limit.reset, reset > .now {
            body += " · resets " + reset.formatted(.relative(presentation: .named))
        }
        content.body = body
        content.sound = level == 100 ? .default : nil
        post(content, id: "usage.\(key).\(level)")
    }

    private func notifyReset(_ report: Report, _ limit: Limit) {
        let content = UNMutableNotificationContent()
        content.title = "\(title(report, limit)) reset"
        content.body = "Usage is available again."
        post(content, id: "reset.\(report.key(for: limit)).\(Int(Date().timeIntervalSince1970))")
    }

    private func post(_ content: UNMutableNotificationContent, id: String) {
        Task {
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}

/// Menu items controlling which alerts are delivered.
struct AlertSettings: View {
    @AppStorage(AlertKey.usage) private var usage = false
    @AppStorage(AlertKey.reset) private var reset = false
    @State private var blocked = false

    var body: some View {
        Group {
            Toggle("Usage Alerts (80 · 90 · 100%)", isOn: binding($usage))
            Toggle("Reset Alerts", isOn: binding($reset))
            if !notificationsSupported {
                Text("Notifications require the installed app")
            } else if blocked {
                Button("Notifications Blocked — Open Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }.task { await refreshBlocked() }
    }

    private func binding(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { enabled in
            value.wrappedValue = enabled
            guard enabled else { return }
            Task {
                _ = await UsageAlerts.authorize()
                await refreshBlocked()
            }
        })
    }

    private func refreshBlocked() async {
        guard notificationsSupported else { return }
        blocked = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}
