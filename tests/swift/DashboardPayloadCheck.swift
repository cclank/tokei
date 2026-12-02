import Foundation

// Minimal wire records for running the decoding and ranking checks without SwiftUI.
struct DailyCost: Decodable { let date: String; let tokens: Int }
struct ModelCost: Decodable { let name: String; let tool: String; let tokens: Int? }
struct WrappedData: Decodable { let period: String }

@main
struct DashboardPayloadCheck {
    static func main() throws {
        let models = (0..<40).map { i in
            ["name": "m\(i)", "tool": i.isMultiple(of: 2) ? "codex" : "grok_bot", "tokens": 7] as [String: Any]
        }
        var wire: [String: Any] = [
            "daily": [["date": "2026-01-01", "tokens": 10], ["date": "2026-01-01", "tokens": 20]],
            "models": models, "wrapped": ["period": "all"]
        ]
        func decode() throws -> DashboardPayload {
            try JSONDecoder().decode(DashboardPayload.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        let first = try decode()
        precondition(first.days["2026-01-01"]?.tokens == 10 && first.days["missing"] == nil)
        precondition(first.days.rows.count == 2 && first.days.maximumActivity == 20 && first.topProviderModels.isEmpty)
        precondition(first.topLocalModels.map(\.name) == (0..<8).map { "m\(2 * $0)" })
        precondition(first.topGrokModels.map(\.name) == (0..<8).map { "m\(2 * $0 + 1)" })
        wire["provider_models"] = models
        wire["daily"] = []
        let next = try decode()
        precondition(next.days.maximumActivity == 1 && next.topProviderModels.map(\.name) == first.topLocalModels.map(\.name))
        let live = ModelCost(name: "live", tool: "grok_bot", tokens: 90)
        precondition(DashboardPayload.topEight(first.topLocalModels + [live]).map(\.name) ==
                     ["live"] + first.topLocalModels.dropLast().map(\.name))
    }
}
