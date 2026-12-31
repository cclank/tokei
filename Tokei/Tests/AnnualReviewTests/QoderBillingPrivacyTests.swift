import XCTest
@testable import Tokei

final class QoderBillingPrivacyTests: XCTestCase {
    func testOnlyLiveCollectorCanSupplyBilling() throws {
        for local in [true, false] {
            for valid in [true, false] {
                var device = QoderIdeStat(ranges: .empty, model: nil)
                device.ranges.today.in = 123
                var qoder = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(device))
                    as? [String: Any])
                if valid {
                    qoder["billing"] = ["ranges": ["today": ["credits": 4.25, "partial": false]], "stale": false]
                } else {
                    qoder["billing"] = ["ranges": "broken"]
                }
                let input = try JSONSerialization.data(withJSONObject: ["qoder": qoder])
                var live: QoderIdeBilling?
                let raw = try XCTUnwrap(DataLoader.usageObject(from: input, local: local, liveBill: { live = $0 }))
                XCTAssertEqual(live?.ranges["today"]?.credits, local && valid ? 4.25 : nil)
                let saved = try JSONSerialization.data(withJSONObject: raw)
                XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("billing"))
                let cached = try XCTUnwrap(DataLoader.usageObject(from: input, local: local))
                let preview = try XCTUnwrap(cached["qoder"] as? [String: Any])
                XCTAssertNil(preview["billing"])
                let bytes = try JSONSerialization.data(withJSONObject: preview)
                let restored = try JSONDecoder().decode(QoderIdeStat.self, from: bytes)
                XCTAssertEqual(restored.ranges.today.in, 123)
                XCTAssertNil(restored.billing)
            }
        }
    }
}
