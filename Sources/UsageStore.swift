import Foundation
import Combine

enum OMP {
    enum Failure: String, Error {
        case missing = "OMP not installed"
        case launch = "Couldn't launch omp. Check that it can run."
        case failed = "Usage unavailable. Check your OMP sign-in or connection."
        case timeout = "OMP took too long to respond."
        case crashed = "OMP quit unexpectedly."
        case invalid = "Couldn't read the usage report from OMP."
    }

    private static func locate(home: URL, environment: inout [String: String]) -> URL? {
        // Finder does not inherit the terminal's PATH. Include common standalone,
        // Homebrew and package-manager locations before looking at version managers.
        let files = FileManager.default
        var paths = (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map(String.init)
        paths += [".local/bin", ".bun/bin", ".npm-global/bin", "Library/pnpm", ".volta/bin",
                  ".local/share/mise/shims", ".asdf/shims"].map { home.appending(path: $0).path }
        paths += ["/opt/homebrew/bin", "/usr/local/bin"]
        func search(_ directories: [String]) -> URL? {
            for dir in directories {
                let url = URL(fileURLWithPath: dir).appending(path: "omp")
                if files.isExecutableFile(atPath: url.path),
                   (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    return url
                }
            }
            return nil
        }
        var executable = search(paths)
        for root in [".nvm/versions/node", "Library/Application Support/fnm/node-versions",
                     ".local/share/fnm/node-versions"] where executable == nil {
            let folder = home.appending(path: root)
            guard let versions = try? files.contentsOfDirectory(atPath: folder.path) else { continue }
            let bins = versions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
                .map { folder.appending(path: $0).appending(path: root.contains("fnm") ? "installation/bin" : "bin").path }
            executable = search(bins)
        }
        guard let executable else { return nil }
        paths.insert(executable.deletingLastPathComponent().path, at: 0)
        environment["PATH"] = paths.joined(separator: ":")
        return executable
    }

    /// Runs `omp` with the given arguments and returns its stdout. Blocking: call off the main thread.
    static func run(_ arguments: [String], timeout: TimeInterval = 45) -> Result<Data, Failure> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        guard let executable = locate(home: home, environment: &environment) else { return .failure(.missing) }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let started = DispatchTime.now()
        do { try process.run() } catch { return .failure(.launch) }

        // The read below ends only when every process holding the pipe is gone, so signal the whole
        // group when omp leads one, and follow up with SIGKILL in case SIGTERM is ignored.
        let pid = process.processIdentifier
        let leads = getpgid(pid) == pid
        let stops = [(SIGTERM, timeout), (SIGKILL, timeout + 2)].map { signal, delay in
            let stop = DispatchWorkItem { if leads || process.isRunning { kill(leads ? -pid : pid, signal) } }
            DispatchQueue.global().asyncAfter(deadline: started + delay, execute: stop)
            return stop
        }
        defer { stops.forEach { $0.cancel() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard DispatchTime.now() < started + timeout else { return .failure(.timeout) }
        guard process.terminationReason == .exit else { return .failure(.crashed) }
        guard process.terminationStatus == 0 else { return .failure(.failed) }
        return .success(data)
    }

    static func fetch() -> Result<Snapshot, Failure> {
        switch run(["usage", "--json"]) {
        case .failure(let failure): return .failure(failure)
        case .success(let data):
            guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return .failure(.invalid) }
            return .success(snapshot)
        }
    }

    /// Raw JSON from `omp usage --history --days 30 --json`, or nil on any failure.
    /// Blocking: call from a background task, never the main thread.
    static func historyData() -> Data? {
        try? run(["usage", "--history", "--days", "30", "--json"], timeout: 60).get()
    }
}

extension Snapshot {
    /// The report and limit stored under a pin key, or nil if it is no longer reported.
    func find(key: String) -> (Report, Limit)? {
        for report in reports {
            for limit in report.limits where report.key(for: limit) == key { return (report, limit) }
        }
        return nil
    }

    /// Position of a report among the accounts of its provider, or nil when it is the only one.
    func ordinal(at index: Int) -> Int? {
        let siblings = reports.indices.filter { reports[$0].provider == reports[index].provider }
        return siblings.count > 1 ? siblings.firstIndex(of: index).map { $0 + 1 } : nil
    }

    /// Distinct providers in first-seen order.
    var providers: [Report] {
        var seen = Set<String>()
        return reports.filter { seen.insert($0.provider).inserted }
    }
}

extension Limit.Amount {
    /// Percentage as used or remaining. Remaining is clamped at 0.
    func percentage(remaining: Bool) -> String? {
        guard let fraction else { return nil }
        return (remaining ? max(0, 1 - fraction) : fraction).formatted(.percent.precision(.fractionLength(0...1)))
    }
}

@MainActor
final class UsageStore: ObservableObject {
    static let maxPins = 3
    private static let defaults = UserDefaults.standard

    let shortcut = GlobalShortcut()
    let insightsModel = InsightsModel()
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var checked: Date?
    @Published private(set) var error: String?
    @Published private(set) var refreshing = false
    /// Insights replaces the report list in the popover. Not persisted.
    @Published var insights = false
    @Published private(set) var pins: [String]
    @Published var remaining: Bool {
        didSet {
            Self.defaults.set(remaining, forKey: "remaining")
            publishWidget()
        }
    }
    /// Use the camera housing instead of the menu bar on displays that have one.
    @Published var notch: Bool {
        didSet { Self.defaults.set(notch, forKey: "notch") }
    }
    @Published var filter: String {
        didSet { Self.defaults.set(filter, forKey: "providerFilter") }
    }

    private var attempted: Date?
    private struct Metric: Equatable {
        let fraction, used, remaining: Double?
        let status: String?
    }
    private var fingerprint: [String: Metric]?
    private var unchanged = 0

    var missing: Bool { error == OMP.Failure.missing.rawValue }

    init() {
        let defaults = Self.defaults
        var saved = defaults.stringArray(forKey: "pins")
        if saved == nil {
            // Migrate the single pin from earlier versions.
            let old = defaults.string(forKey: "pin") ?? ""
            saved = old.isEmpty ? [] : [old]
            defaults.set(saved, forKey: "pins")
        }
        pins = saved ?? []
        defaults.removeObject(forKey: "pin")
        remaining = defaults.bool(forKey: "remaining")
        notch = defaults.object(forKey: "notch") as? Bool ?? true
        filter = defaults.string(forKey: "providerFilter") ?? ""
    }

    // MARK: Pins

    var canAddPin: Bool { pins.count < Self.maxPins }

    func isPinned(_ key: String) -> Bool { pins.contains(key) }

    func togglePin(_ key: String) {
        if let index = pins.firstIndex(of: key) {
            pins.remove(at: index)
        } else if canAddPin {
            pins.append(key)
        } else {
            return
        }
        Self.defaults.set(pins, forKey: "pins")
        publishWidget()
    }

    func clearPins() {
        pins = []
        Self.defaults.set(pins, forKey: "pins")
        publishWidget()
    }

    /// Pinned limits that are still reported, in pin order.
    var pinned: [(Report, Limit)] { pins.compactMap { snapshot?.find(key: $0) } }

    /// What the menu bar shows: the pinned limits, or the most used one when no pin is available.
    var selections: [(Report, Limit)] {
        let pinned = pinned
        if !pinned.isEmpty { return pinned }
        return snapshot?.selection(pin: "").map { [$0] } ?? []
    }

    struct StatusPart {
        let label, percent, detail: String
        let limit: Limit
    }

    /// Compact text for each selection, shared by the menu bar and the notch.
    var statusParts: [StatusPart] {
        selections.map { report, limit in
            let percent = limit.amount.percentage(remaining: remaining) ?? limit.status ?? "—"
            return StatusPart(
                label: [report.names.short, report.shortLabel(for: limit)].filter { !$0.isEmpty }.joined(separator: " "),
                percent: percent,
                detail: "\(report.names.full) · \(report.label(for: limit)): \(percent) \(remaining ? "left" : "used")",
                limit: limit)
        }
    }

    // MARK: Provider filter

    var activeFilter: String {
        snapshot?.providers.contains { $0.provider == filter } == true ? filter : ""
    }

    var visibleReports: [(offset: Int, element: Report)] {
        let filter = activeFilter
        return (snapshot?.reports ?? []).enumerated().filter { filter.isEmpty || $0.element.provider == filter }
    }

    // MARK: Refresh

    /// Seconds to wait before the next automatic refresh: fast while usage is moving, backing off when idle.
    var interval: TimeInterval {
        if error != nil { return 120 }
        return min(60 * pow(2, Double(min(unchanged, 8))), 600)
    }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        guard !refreshing else { return }
        if let attempted, -attempted.timeIntervalSinceNow < age { return }
        attempted = Date()
        refreshing = true
        Task {
            let result = await Task.detached(priority: .utility) { OMP.fetch() }.value
            switch result {
            case .success(let usage):
                let current = Self.fingerprint(of: usage)
                unchanged = current == fingerprint ? unchanged + 1 : (fingerprint == nil ? 1 : 0)
                fingerprint = current
                snapshot = usage
                checked = Date()
                error = nil
                publishWidget()
            case .failure(let failure):
                if failure == .missing {
                    snapshot = nil
                    checked = nil
                    fingerprint = nil
                }
                error = failure.rawValue
            }
            refreshing = false
        }
    }

    private static func fingerprint(of snapshot: Snapshot) -> [String: Metric] {
        var values: [String: Metric] = [:]
        for report in snapshot.reports {
            for limit in report.limits {
                let amount = limit.amount
                values[report.key(for: limit)] = Metric(fraction: amount.fraction, used: amount.used,
                                                         remaining: amount.remaining, status: limit.status)
            }
        }
        return values
    }

    private func publishWidget() {
        guard let snapshot else { return }
        WidgetBridge.publish(snapshot: snapshot, keys: pins, remaining: remaining)
    }
}
