import Foundation

enum CostPeriod: String, CaseIterable, Identifiable {
    case today = "Today"
    case week = "This week"
    case month = "Billing period"

    var id: Self { self }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func start(at date: Date) -> Date {
        let calendar = Self.calendar
        switch self {
        case .today: return calendar.startOfDay(for: date)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: date)!.start
        case .month: return calendar.dateInterval(of: .month, for: date)!.start
        }
    }

    func dateLabel(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = Self.calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(self == .month ? "MMMMy" : "MMMd")
        let end = formatter.string(from: date)
        let start = formatter.string(from: start(at: date))
        return self == .week && start != end ? "\(start) – \(end) · UTC" : "\(end) · UTC"
    }
}

enum CostScope: String, CaseIterable, Identifiable {
    case inference = "Inference"
    case all = "All API charges"

    var id: Self { self }

    func includes(_ lineItem: String?) -> Bool {
        if self == .all { return true }
        guard let lineItem else { return false }
        let parts = lineItem.lowercased().split(separator: ",")
        guard parts.count >= 2 else { return false }
        let model = parts[0].split(separator: "|").last?.trimmingCharacters(in: .whitespaces) ?? ""
        let families = [
            "gpt-", "chatgpt-", "codex-", "ft:", "ft-", "text-embedding-", "dall-e-", "sora-",
            "whisper-", "tts-", "omni-moderation-", "text-moderation-", "computer-use-", "davinci-",
            "babbage-"
        ]
        let reasoningModel = ["o1", "o3", "o4"].contains { model == $0 || model.hasPrefix($0 + "-") }
        guard reasoningModel || families.contains(where: { model.hasPrefix($0) }) else { return false }

        let units = Set(parts.dropFirst().joined(separator: " ").split { !$0.isLetter }.map(String.init))
        let excluded = ["training", "hosting", "storage", "subscription", "reservation"]
        let usage = [
            "input", "output", "tokens", "generation", "generations", "requests", "images",
            "pixels", "characters", "seconds", "minutes", "cached", "cache"
        ]
        return units.isDisjoint(with: excluded) && !units.isDisjoint(with: usage)
    }
}

struct CostLine: Identifiable, Equatable {
    struct ID: Hashable {
        let item: String?
        let currency: String
    }

    let id: ID
    let amount: Decimal

    var item: String { id.item ?? "Unattributed charges" }
    var currency: String { id.currency }
    var formatted: String { amount.formatted(.currency(code: currency)) }
}

struct CurrencyTotal: Identifiable, Equatable {
    let currency: String
    let amount: Decimal

    var id: String { currency }
    var formatted: String { amount.formatted(.currency(code: currency)) }

    static func totals(for lines: [CostLine]) -> [CurrencyTotal] {
        Dictionary(grouping: lines, by: \.currency).map { currency, lines in
            CurrencyTotal(currency: currency, amount: lines.reduce(0) { $0 + $1.amount })
        }
        .sorted { $0.currency < $1.currency }
    }
}

struct CostBucket: Decodable {
    struct Entry: Decodable {
        struct Amount: Decodable {
            let value: Decimal
            let currency: String
        }

        let amount: Amount
        let lineItem: String?
    }

    let startTime: Int64
    let results: [Entry]
}

struct CostSnapshot {
    let queriedAt: Date
    let fetchedAt: Date
    let buckets: [CostBucket]

    func covers(_ period: CostPeriod, now: Date) -> Bool {
        queriedAt >= period.start(at: now)
    }

    func lines(for period: CostPeriod, scope: CostScope, now: Date) -> [CostLine] {
        guard covers(period, now: now) else { return [] }
        let start = Int64(period.start(at: now).timeIntervalSince1970)
        let end = Int64(now.timeIntervalSince1970)
        var amounts: [CostLine.ID: Decimal] = [:]

        for bucket in buckets where (start...end).contains(bucket.startTime) {
            for entry in bucket.results {
                let item = entry.lineItem?.trimmingCharacters(in: .whitespacesAndNewlines)
                let lineItem = item?.isEmpty == false ? item : nil
                guard scope.includes(lineItem) else { continue }
                let id = CostLine.ID(item: lineItem, currency: entry.amount.currency.uppercased())
                amounts[id, default: 0] += entry.amount.value
            }
        }

        return amounts.map { CostLine(id: $0.key, amount: $0.value) }.sorted {
            if $0.currency != $1.currency { return $0.currency < $1.currency }
            if abs($0.amount) != abs($1.amount) { return abs($0.amount) > abs($1.amount) }
            return $0.item < $1.item
        }
    }
}

struct MenuBarSpend {
    let title: String
    let description: String

    init(snapshot: CostSnapshot?, scope: CostScope, now: Date) {
        let lines = snapshot?.lines(for: .today, scope: scope, now: now) ?? []
        let totals = CurrencyTotal.totals(for: lines)
        let amounts = totals.map(\.formatted).joined(separator: " · ")

        switch totals.count {
        case 0:
            title = "OpenAI —"
            description = "Today's reported OpenAI costs are unavailable."
        case 1, 2:
            title = "OpenAI \(amounts)"
            description = "OpenAI costs reported today, \(amounts)"
        default:
            title = "OpenAI \(totals.count) currencies"
            description = "OpenAI costs reported today, \(amounts)"
        }
    }
}
