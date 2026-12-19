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

/// Posts opt-in notifications when a limit crosses 80/90/100% and when an exhausted limit resets.
/// Each threshold is delivered once per usage window; progress persists across launches.
@MainActor
final class UsageAlerts {
    private struct State: Codable {
        var level = 0       // highest threshold reached in the current window
        var alerted = 0     // highest threshold already notified
        var resets: Double? // window reset time (ms since epoch) when last seen
    }

    private static let thresholds = [80, 90, 100]
    private let presenter = Presenter()
    private var states: [String: State]

    init() {
        let saved = UserDefaults.standard.data(forKey: AlertKey.state)
        states = saved.flatMap { try? JSONDecoder().decode([String: State].self, from: $0) } ?? [:]
        if notificationsSupported { UNUserNotificationCenter.current().delegate = presenter }
    }

    static func authorize() async -> Bool {
        guard notificationsSupported else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func update(_ snapshot: Snapshot) {
        let defaults = UserDefaults.standard
        let usageOn = defaults.bool(forKey: AlertKey.usage)
        let resetOn = defaults.bool(forKey: AlertKey.reset)
        guard notificationsSupported else { return }
        var changed = false

        for report in snapshot.reports {
            for limit in report.limits {
                guard let fraction = limit.amount.fraction else { continue }
                let key = report.key(for: limit)
                let level = Self.thresholds.last { fraction * 100 >= Double($0) - 1e-9 } ?? 0
                let resets = limit.window?.resetsAt
                var state = states[key] ?? State()

                // A window rolled over when usage fell back to zero level, or the reset time moved
                // forward and usage dropped. Ignore small drops inside a rolling window.
                let advanced = state.resets.flatMap { old in resets.map { $0 > old + 60_000 } } ?? false
                if state.level > 0, level < state.level, level == 0 || advanced {
                    if state.level == 100, resetOn { notifyReset(report, limit) }
                    state = State()
                }
                state.resets = resets
                state.level = max(state.level, level)
                if usageOn, level > state.alerted {
                    notifyUsage(report, limit, key: key, level: level)
                    state.alerted = level
                }
                if states[key].map({ $0.level != state.level || $0.alerted != state.alerted || $0.resets != state.resets }) ?? true {
                    changed = true
                }
                states[key] = state
            }
        }
        if changed, let data = try? JSONEncoder().encode(states) {
            defaults.set(data, forKey: AlertKey.state)
        }
    }

    private func title(_ report: Report, _ limit: Limit) -> String {
        [report.names.full, limit.interval, limit.label].filter { !$0.isEmpty }.joined(separator: " ")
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
        let center = UNUserNotificationCenter.current()
        Task {
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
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
