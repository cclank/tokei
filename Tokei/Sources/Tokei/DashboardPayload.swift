import Foundation

final class DashboardDays {
    static let empty = DashboardDays([])

    let rows: [DailyCost]
    private let indexByDate: [String: Int]
    let maximumActivity: Double

    init(_ rows: [DailyCost]) {
        self.rows = rows
        indexByDate = Dictionary(rows.indices.lazy.map { (rows[$0].date, $0) },
                                 uniquingKeysWith: { first, _ in first })
        maximumActivity = rows.lazy.map { Double($0.tokens) }.max() ?? 1
    }

    subscript(_ date: String) -> DailyCost? {
        indexByDate[date].map { rows[$0] }
    }
}

/// Prepared by the repository's decoding queue and shared across visits to the same period.
struct DashboardPayload: Decodable {
    let days: DashboardDays
    let topLocalModels: [ModelCost]
    let topGrokModels: [ModelCost]
    let topProviderModels: [ModelCost]
    let wrapped: WrappedData
    /// Calendar years with any local usage, newest first. Empty for payloads without the list.
    let wrappedYears: [Int]

    private enum CodingKeys: String, CodingKey {
        case daily, models, wrapped
        case providerModels = "provider_models"
        case wrappedYears = "wrapped_years"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        days = DashboardDays(try values.decode([DailyCost].self, forKey: .daily))
        let models = try values.decode([ModelCost].self, forKey: .models)
        topLocalModels = Self.topEight(models.filter { $0.tool != "grok_bot" })
        topGrokModels = Self.topEight(models.filter { $0.tool == "grok_bot" })
        let providers = try values.decodeIfPresent([ModelCost].self, forKey: .providerModels) ?? []
        topProviderModels = Self.topEight(providers.filter { $0.tool != "grok_bot" })
        wrapped = try values.decode(WrappedData.self, forKey: .wrapped)
        wrappedYears = try values.decodeIfPresent([Int].self, forKey: .wrappedYears) ?? []
    }

    static func topEight(_ models: [ModelCost]) -> [ModelCost] {
        Array(models.sorted { ($0.tokens ?? 0) > ($1.tokens ?? 0) }.prefix(8))
    }
}
