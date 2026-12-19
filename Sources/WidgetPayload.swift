import Foundation

/// Privacy-minimal data the app hands to the desktop widget. This file is compiled
/// into both the app and the widget extension (Foundation only), so the schema lives
/// in one place. It never contains account names, emails, credential ids or keys.
struct WidgetPayload: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let provider: String      // short provider name, e.g. "Claude"
        let label: String         // limit label, e.g. "5 hour"
        let interval: String      // "5h", "7d", "" ...
        let used: Double?         // used fraction, 0...1 (nil when unknown)
        let detail: String?       // quantity text such as "12 / 50 requests"
        let reset: Date?
        let pinned: Bool
    }

    static let currentVersion = 1
    var version = WidgetPayload.currentVersion
    var updated: Date
    var remaining: Bool           // show remaining instead of used
    var entries: [Entry]
}

/// The widget extension is sandboxed, so it cannot see the app's preferences or the
/// user's files. It is granted read-only access to exactly this directory through a
/// home-relative-path temporary exception (see Widget/Widget.entitlements); the
/// unsandboxed app writes here. Keep both in sync.
enum WidgetStorage {
    static let directory = "Library/Application Support/OMPUsage"
    static let file = "widget.json"
    static let kind = "local.omp.usagebar.widget.usage"

    /// The real home directory. `NSHomeDirectory()` points at the container inside a sandbox.
    static var home: URL {
        if let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var directoryURL: URL { home.appending(path: directory, directoryHint: .isDirectory) }
    static var fileURL: URL { directoryURL.appending(path: file, directoryHint: .notDirectory) }
}
