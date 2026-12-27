import Foundation
import Testing
@testable import OMPUsage

private func decode(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@Suite struct DecodingTests {
    @Test func malformedRecordsDoNotHideTheRest() throws {
        let snapshot = try decode("""
        {"reports":[
          {"provider":"anthropic","limits":[{"id":"a","label":"A","amount":{"usedFraction":0.5}},{"id":"b","label":"B"}]},
          {"provider":"new","limits":[{"id":"c","label":"C"}]},
          {"limits":[]}]}
        """)
        #expect(snapshot.reports.map(\.provider) == ["anthropic"])
        #expect(snapshot.reports[0].limits.map(\.id) == ["a"])
    }

    @Test func entirelyUnreadableReportIsAnErrorButEmptyIsNot() throws {
        #expect(throws: (any Error).self) { try decode(#"{"reports":[{"nope":1}]}"#) }
        #expect(try decode(#"{"reports":[]}"#).reports.isEmpty)
    }

    @Test func limitsSharingAnIntervalGetDistinctLabels() throws {
        let report = try decode("""
        {"reports":[{"provider":"anthropic","limits":[
          {"id":"5h","label":"Claude 5 Hour","amount":{},"window":{"id":"5h"}},
          {"id":"7d","label":"Claude 7 Day","amount":{},"window":{"id":"7d"}},
          {"id":"7d:f","label":"Claude 7 Day (Fable)","amount":{},"window":{"id":"7d"}}]}]}
        """).reports[0]
        #expect(report.limits.map(report.shortLabel) == ["5h", "7d", "7d Fable"])
        #expect(report.limits.map(report.label) == ["5 Hour", "7 Day", "7 Day (Fable)"])
    }
}

@Suite struct AlertTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var reset: Double { start.timeIntervalSince1970 * 1000 + 3_600_000 }

    /// Feeds readings one minute apart inside a single window.
    private func usage(_ fractions: [Double], notify: Bool = true) -> (alerts: [Int], resets: Int, state: AlertState) {
        var state = AlertState(), alerts: [Int] = [], resets = 0
        for (index, fraction) in fractions.enumerated() {
            let result = state.advance(fraction: fraction, exhausted: false, resets: reset,
                                       now: start.addingTimeInterval(Double(index) * 60), notify: notify)
            if let level = result.usage { alerts.append(level) }
            if result.reset { resets += 1 }
        }
        return (alerts, resets, state)
    }

    @Test func hoveringAroundAThresholdAlertsOnce() {
        #expect(usage([0.80, 0.79, 0.80, 0.79, 0.81, 0.90, 0.89, 0.91]).alerts == [80, 90])
    }

    @Test func smallDropFromFullIsNotAReset() {
        #expect(usage([1, 0.79, 1]).resets == 0)
        #expect(usage([1, 0.79, 1]).alerts == [100])
    }

    @Test func earlyResetWithUnchangedResetTimeIsDetected() {
        #expect(usage([1, 0.04]).resets == 1)
    }

    @Test func undeliverableAlertIsKeptForLater() {
        var state = usage([0.85], notify: false).state
        #expect(state.advance(fraction: 0.85, exhausted: false, resets: reset, now: start, notify: true).usage == 80)
    }

    @Test func newWindowAlertsAgainEvenAtTheSameLevel() {
        var state = usage([1]).state
        let later = Date(timeIntervalSince1970: reset / 1000 + 60)
        let result = state.advance(fraction: 1, exhausted: false, resets: reset + 18_000_000, now: later, notify: true)
        #expect(result.usage == 100)
        #expect(!result.reset)
    }

    @Test func resetAfterTheWindowEnds() {
        var state = usage([1]).state
        let later = Date(timeIntervalSince1970: reset / 1000 + 60)
        #expect(state.advance(fraction: 0.6, exhausted: false, resets: reset + 18_000_000, now: later, notify: true).reset)
    }
}

@Suite struct CycleTests {
    private let hour: TimeInterval = 3600

    private func split(_ rows: [(hours: Double, value: Double, reset: Double)]) -> [Sample] {
        var cycle = 0
        return splitCycles(rows.map { (Date(timeIntervalSince1970: $0.hours * hour), $0.value,
                                       Date(timeIntervalSince1970: $0.reset * hour)) }, window: 5 * hour, cycle: &cycle)
    }

    @Test func idleWindowWithSlidingResetStaysOneCycle() {
        let samples = split((0..<24).map { (Double($0), 0, Double($0) + 5) })
        #expect(Set(samples.map(\.cycle)).count == 1)
        #expect(samples.allSatisfy { $0.boundary == nil })
    }

    @Test func realResetStartsACycleAtItsDueTime() {
        let samples = split([(0, 0.4, 2.5), (1, 0.6, 2.5), (2, 0.8, 2.5), (3, 0.1, 7.5)])
        #expect(samples.map(\.cycle) == [1, 1, 1, 2])
        #expect(samples[3].boundary == Date(timeIntervalSince1970: 2.5 * hour))
    }

    @Test func usageAfterIdleStartsACycleWithoutAResetMarker() {
        let samples = split([(0, 0, 5), (1, 0, 6), (2, 0.1, 7)])
        #expect(samples.map(\.cycle) == [1, 1, 2])
        #expect(samples[2].boundary == nil)
    }
}

@Suite struct NotchTests {
    /// Feeds one pointer reading per tick and returns what each tick decided.
    private func hover(shown: Bool, _ inside: [Bool]) -> [Hover.Change?] {
        var hover = Hover()
        return inside.map { hover.tick(shown: shown, inside: $0) }
    }

    @Test func passingThroughTheNotchOpensNothing() {
        let changes = hover(shown: false, Array(repeating: true, count: Hover.dwell - 1) + [false])
        #expect(!changes.contains(.open))
        #expect(changes.last == .stop)
    }

    @Test func restingOnTheNotchOpensThePeek() {
        #expect(hover(shown: false, Array(repeating: true, count: Hover.dwell)).last == .open)
    }

    @Test func brieflyLeavingThePeekKeepsItOpen() {
        let away = Array(repeating: false, count: Hover.grace - 1)
        #expect(hover(shown: true, away + [true] + away).allSatisfy { $0 == nil })
        #expect(hover(shown: true, away + [false]).last == .close)
    }

    @Test func mostUsedRanksByUsageAndSkipsLimitsWithoutAFigure() throws {
        let snapshot = try decode("""
        {"reports":[
          {"provider":"anthropic","limits":[{"id":"a","label":"A","amount":{"usedFraction":0.2}},{"id":"b","label":"B","amount":{}}]},
          {"provider":"openai-codex","limits":[{"id":"c","label":"C","amount":{"usedFraction":0.9}},
            {"id":"d","label":"D","amount":{"usedFraction":0.5}},{"id":"e","label":"E","amount":{"usedFraction":0.1}}]}]}
        """)
        #expect(snapshot.mostUsed(3).map(\.limit.id) == ["c", "d", "a"])
        #expect(snapshot.mostUsed(3).map(\.index) == [1, 1, 0])
    }
}

@Suite(.serialized) struct ProcessTests {
    /// Runs a stand-in `omp` found first on PATH.
    private func run(_ script: String, timeout: TimeInterval) throws -> (result: Result<Data, OMP.Failure>, seconds: Double) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "omp")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", "\(folder.path):\(path)", 1)
        defer { setenv("PATH", path, 1) }
        let started = Date()
        return (OMP.run([], timeout: timeout), Date().timeIntervalSince(started))
    }

    @Test func ignoredTerminationIsKilled() throws {
        let outcome = try run("trap '' TERM\nsleep 20\necho late", timeout: 1)
        #expect(outcome.result == .failure(.timeout))
        #expect(outcome.seconds < 8)
    }

    @Test func crashIsNotReportedAsATimeout() throws {
        #expect(try run("kill -SEGV $$", timeout: 10).result == .failure(.crashed))
    }

    @Test func outputAndExitStatusAreReported() throws {
        #expect(try run("printf ok", timeout: 10).result == .success(Data("ok".utf8)))
        #expect(try run("exit 3", timeout: 10).result == .failure(.failed))
    }
}
