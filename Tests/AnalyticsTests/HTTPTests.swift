import Foundation
import AnalyticsCore
@testable import AnalyticsHTTP
import Testing

private let endpoint = URL(string: "https://example.invalid/events")!

@Test(arguments: ["http://example.invalid", "https://user@example.invalid", "https://example.invalid/?id=1"])
func rejectsUnsafeEndpoints(_ address: String) {
    #expect(throws: HTTPTransport.ConfigurationError.self) {
        try HTTPTransport(endpoint: URL(string: address)!)
    }
}

@Test func wireFormat() async throws {
    let transport = try HTTPTransport(endpoint: endpoint) { "synthetic" }
    let item = Envelope(id: UUID(), event: .opened, capturedAt: Date(timeIntervalSince1970: 0))
    let request = try await transport.request(for: [item])
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
    let json = try #require(request.httpBody)
    let rows = try #require(JSONSerialization.jsonObject(with: json) as? [[String: Any]])
    #expect(rows.first?["id"] as? String == item.id.uuidString)
    #expect(rows.first?["capturedAt"] as? String == "1970-01-01T00:00:00Z")
}

@Test func requiresExplicitReceipt() throws {
    let id = UUID()
    let data = try JSONEncoder().encode(["accepted": [id, id]])
    #expect(try HTTPTransport.decode(data) == [id])
    #expect(throws: DeliveryFailure.self) { try HTTPTransport.decode(Data("{}".utf8)) }
}

@Test(arguments: [301, 401, 403, 422])
func permanentFailure(_ code: Int) throws {
    let response = HTTPURLResponse(url: endpoint, statusCode: code, httpVersion: nil, headerFields: nil)!
    do { try HTTPTransport.validate(response); Issue.record("Expected rejection") }
    catch DeliveryFailure.rejected {}
}

@Test(arguments: ["60", "Thu, 01 Jan 1970 00:01:00 GMT"])
func serverBackoff(_ header: String) throws {
    let response = HTTPURLResponse(url: endpoint, statusCode: 429, httpVersion: nil,
                                   headerFields: ["Retry-After": header])!
    do {
        try HTTPTransport.validate(response, now: Date(timeIntervalSince1970: 0))
        Issue.record("Expected retry")
    } catch DeliveryFailure.transient(let delay) {
        #expect(delay == 60)
    }
}
