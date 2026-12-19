import Foundation

struct Snapshot: Decodable {
    let reports: [Report]

    func selection(pin: String) -> (Report, Limit)? {
        var highest: (Report, Limit)?
        for report in reports {
            for limit in report.limits {
                if report.key(for: limit) == pin { return (report, limit) }
                if let usage = limit.amount.fraction, usage > (highest?.1.amount.fraction ?? -1) {
                    highest = (report, limit)
                }
            }
        }
        return highest
    }
}

struct Report: Decodable {
    struct Metadata: Decodable {
        let credentialId: Int?
        let email, accountId, plan, subscriptionPlan, planType: String?
    }
    struct Resets: Decodable {
        let availableCount, redeemableCount: Int?
    }
    let provider: String
    let fetchedAt: Double?
    let limits: [Limit]
    let metadata: Metadata?
    let resetCredits: Resets?

    var names: (full: String, short: String) {
        switch provider {
        case "anthropic": return ("Claude", "Claude")
        case "github-copilot": return ("GitHub Copilot", "Copilot")
        case "opencode-go": return ("OpenCode Go", "Go")
        case "openai-codex": return ("Codex", "Codex")
        default: return (provider, provider)
        }
    }

    var account: String? { metadata?.email ?? metadata?.accountId }
    var plan: String? { metadata?.subscriptionPlan ?? metadata?.plan ?? metadata?.planType }

    func key(for limit: Limit) -> String {
        let identity = metadata?.credentialId.map(String.init) ?? account ?? ""
        return "\(provider)/\(identity)/\(limit.id)"
    }
}

struct Limit: Decodable, Identifiable {
    struct Window: Decodable {
        let id: String?
        let resetsAt: Double?
    }
    struct Amount: Decodable {
        let used, limit, remaining, usedFraction, remainingFraction: Double?
        let unit: String?

        var fraction: Double? {
            if let usedFraction { return usedFraction }
            if let remainingFraction { return 1 - remainingFraction }
            if let limit, limit > 0 {
                if let used { return used / limit }
                if let remaining { return 1 - remaining / limit }
            }
            if unit == "percent", let used { return used / 100 }
            return nil
        }

        var percentage: String? {
            fraction.map { $0.formatted(.percent.precision(.fractionLength(0...1))) }
        }

        var quantity: String? {
            guard unit != "percent" else { return nil }
            let suffix = unit.map { " \($0)" } ?? ""
            if let used {
                let total = limit.map { " / \($0.formatted())" } ?? ""
                return "\(used.formatted())\(total)\(suffix)"
            }
            return remaining.map { "\($0.formatted())\(suffix) left" }
        }
    }
    let id, label: String
    let status: String?
    let amount: Amount
    let window: Window?

    var reset: Date? { window?.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    var interval: String {
        switch window?.id {
        case "monthly": return "1mo"
        case "weekly": return "7d"
        case "daily": return "1d"
        case let id? where id.count <= 4: return id
        default: return ""
        }
    }
}
