import Foundation
import Combine

private enum OMP {
    enum Failure: String, Error {
        case missing = "OMP not installed"
        case launch = "Couldn't launch omp. Check that it can run."
        case failed = "Usage unavailable. Check your OMP sign-in or connection."
        case timeout = "OMP took too long to respond."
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

    static func fetch() -> Result<Snapshot, Failure> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        guard let executable = locate(home: home, environment: &environment) else { return .failure(.missing) }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.environment = environment
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return .failure(.launch) }

        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: deadline)
        defer { deadline.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit else { return .failure(.timeout) }
        guard process.terminationStatus == 0 else { return .failure(.failed) }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return .failure(.invalid) }
        return .success(snapshot)
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var checked: Date?
    @Published private(set) var error: String?
    var missing: Bool { error == OMP.Failure.missing.rawValue }
    @Published private(set) var refreshing = false
    @Published var pin = UserDefaults.standard.string(forKey: "pin") ?? "" {
        didSet { UserDefaults.standard.set(pin, forKey: "pin") }
    }

    var selection: (Report, Limit)? { snapshot?.selection(pin: pin) }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        guard !refreshing else { return }
        if error == nil, let checked, -checked.timeIntervalSinceNow < age { return }
        refreshing = true
        Task {
            let result = await Task.detached(priority: .utility) { OMP.fetch() }.value
            switch result {
            case .success(let usage):
                snapshot = usage
                checked = Date()
                error = nil
            case .failure(let failure):
                if failure == .missing {
                    snapshot = nil
                    checked = nil
                }
                error = failure.rawValue
            }
            refreshing = false
        }
    }
}
