import SwiftUI
import ServiceManagement

struct UsageView: View {
    @ObservedObject var store: UsageStore
    @AppStorage("showAccounts") private var showAccounts = false
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    private let accent = Color.indigo

    var body: some View {
        VStack(spacing: 0) {
            header
            if let reports = store.snapshot?.reports, !reports.isEmpty {
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).padding(.bottom, 8)
                }
                TimelineView(.periodic(from: .now, by: 30)) { clock in
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(reports.indices, id: \.self) { index in
                                let report = reports[index]
                                account(report, index: index, now: clock.date)
                            }
                        }.padding(.horizontal, 12).padding(.bottom, 6)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            } else {
                VStack(spacing: 10) {
                    if store.refreshing && store.error == nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: store.missing ? "terminal" : "chart.bar.xaxis")
                            .font(.system(size: 28)).foregroundStyle(.secondary)
                    }
                    Text(store.error ?? (store.refreshing ? "Checking usage…" : "No usage reported"))
                        .font(.headline).multilineTextAlignment(.center)
                }.padding(.horizontal).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            footer
        }
        .buttonStyle(.plain)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Launch at Login", isPresented: Binding(get: { loginError != nil }, set: { if !$0 { loginError = nil } })) {
            Button("OK") { loginError = nil }
        } message: { Text(loginError ?? "") }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("OMP Usage").font(.system(size: 16, weight: .semibold))
                if let checked = store.checked {
                    Text("Checked \(checked, style: .time) · Every 2 min").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { store.refresh() } label: {
                Group {
                    if store.refreshing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.frame(width: 28, height: 28).background(.quaternary, in: Circle())
            }.disabled(store.refreshing).help("Refresh usage").keyboardShortcut("r")
            Menu {
                Toggle("Show Account Names", isOn: $showAccounts)
                Toggle("Launch at Login", isOn: Binding(get: { loginStatus == .enabled }, set: setLogin))
                if loginStatus == .requiresApproval {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Divider()
                Button("About OMP Usage") { NSApp.orderFrontStandardAboutPanel(nil) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).background(.quaternary, in: Circle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Settings")
        }.padding(.leading, 10).padding(.trailing, 16).frame(height: 64)
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { loginError = error.localizedDescription }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if store.snapshot?.reports.isEmpty == false {
                if store.pin.isEmpty {
                    Image(systemName: "arrow.up.right.circle")
                    Text("Menu bar: highest % used")
                } else {
                    let pinned = store.selection.map { $0.key(for: $1) == store.pin } ?? false
                    Image(systemName: "pin.fill").foregroundStyle(accent)
                    Text(pinned ? "Pinned to menu bar" : "Pin unavailable · showing highest")
                    Button("Unpin") { store.pin = "" }.foregroundStyle(accent)
                }
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 40)
    }

    private func account(_ report: Report, index: Int, now: Date) -> some View {
        let style = providerStyle(report.provider)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: style.icon).foregroundStyle(style.tint)
                    .frame(width: 22, height: 22).background(style.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                Text(report.names.full).font(.headline).fixedSize()
                if let plan = report.plan, !plan.isEmpty, plan != report.names.full {
                    Text(plan).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 0)
                if showAccounts, let identity = report.account {
                    Text(identity).font(.caption).foregroundStyle(.secondary).truncationMode(.middle).help(identity)
                } else if let reports = store.snapshot?.reports, reports.indices.contains(where: { $0 != index && reports[$0].provider == report.provider }) {
                    Text("Account \(index + 1)").font(.caption).foregroundStyle(.secondary)
                }
            }.lineLimit(1).padding(.bottom, 6)
            if report.limits.isEmpty { Text("No limits reported").foregroundStyle(.secondary) }
            ForEach(report.limits) { limit in
                let key = report.key(for: limit)
                limitRow(limit, key: key, tint: style.tint, now: now)
            }
            if let resets = report.resetCredits, let count = resets.availableCount, count > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise.circle")
                    Text("\(count) saved \(count == 1 ? "reset" : "resets")")
                    if let ready = resets.redeemableCount { Text("· \(ready) usable now") }
                }.foregroundStyle(.secondary).font(.caption).padding(.top, 7)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.07)))
        .help(report.fetchedAt.map { "Reported \(Date(timeIntervalSince1970: $0 / 1000).formatted())" } ?? report.names.full)
    }

    private func limitRow(_ limit: Limit, key: String, tint: Color, now: Date) -> some View {
        let pinned = store.pin == key
        let fraction = limit.amount.fraction
        let danger = (fraction ?? 0) >= 0.95 || limit.status == "exhausted"
        let warning = (fraction ?? 0) >= 0.8 || limit.status == "warning"
        let color = danger ? Color.red : (warning ? Color.orange : tint)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(limit.label).lineLimit(1).help(limit.label)
                    Spacer(minLength: 0)
                    if let reset = limit.reset {
                        Text(countdown(reset, now)).font(.caption).foregroundStyle(.secondary)
                            .help(reset.formatted(date: .abbreviated, time: .shortened))
                    }
                    Text(limit.amount.percentage ?? limit.status ?? "—")
                        .fontWeight(.semibold).monospacedDigit().foregroundStyle(danger ? .red : Color.primary)
                        .frame(minWidth: 46, alignment: .trailing)
                }
                if let fraction {
                    GeometryReader { bounds in
                        Capsule().fill(.primary.opacity(0.08)).overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: bounds.size.width * min(1, max(0, fraction)))
                        }
                    }.frame(height: 4)
                }
                if let quantity = limit.amount.quantity {
                    Text(quantity).font(.caption).foregroundStyle(.secondary)
                }
            }
            if fraction != nil {
                Button { store.pin = pinned ? "" : key } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 12))
                        .foregroundStyle(pinned ? accent : Color.secondary)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }.help(pinned ? "Unpin" : "Show \(limit.label) in the menu bar")
            }
        }.padding(.vertical, 4)
    }

    private func providerStyle(_ id: String) -> (icon: String, tint: Color) {
        switch id {
        case "anthropic": ("sun.max.fill", Color(red: 0.82, green: 0.4, blue: 0.24))
        case "github-copilot": ("eyeglasses", .purple)
        case "opencode-go": ("terminal.fill", .blue)
        case "openai-codex": ("chevron.left.forwardslash.chevron.right", .teal)
        default: ("cpu", accent)
        }
    }

    private func countdown(_ reset: Date, _ now: Date) -> String {
        let minutes = Int(ceil(reset.timeIntervalSince(now) / 60))
        if minutes <= 0 { return "Reset due" }
        if minutes < 60 { return "Resets in \(minutes)m" }
        if minutes < 1440 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
        return "Resets in \(minutes / 1440)d \(minutes / 60 % 24)h"
    }
}
