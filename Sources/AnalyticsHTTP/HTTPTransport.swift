import AnalyticsCore
import Foundation

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Sends JSON over HTTPS. A successful response must explicitly acknowledge event IDs.
public struct HTTPTransport: Transport {
    public enum ConfigurationError: Error { case invalidEndpoint }
    private struct Receipt: Decodable { let accepted: [UUID] }
    private let endpoint: URL
    private let token: @Sendable () async throws -> String?
    private let session: URLSession

    /// Use a trusted, fixed endpoint. The optional provider is evaluated once per batch.
    public init(endpoint: URL, token: @escaping @Sendable () async throws -> String? = { nil }) throws {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host?.isEmpty == false,
              endpoint.user == nil, endpoint.password == nil, endpoint.query == nil,
              endpoint.fragment == nil else { throw ConfigurationError.invalidEndpoint }
        self.endpoint = endpoint
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
    }

    func request(for batch: [Envelope]) async throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let value = try await token() {
            guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw DeliveryFailure.rejected
            }
            request.setValue("Bearer " + value, forHTTPHeaderField: "Authorization")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        request.httpBody = try encoder.encode(batch)
        return request
    }

    public func send(_ batch: [Envelope]) async throws -> Set<UUID> {
        let request = try await request(for: batch)
        try Task.checkCancellation()
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw DeliveryFailure.rejected }
            try Self.validate(http)
            var data = Data()
            for try await byte in bytes {
                guard data.count < 65536 else { throw DeliveryFailure.rejected }
                data.append(byte)
            }
            return try Self.decode(data)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw DeliveryFailure.transient()
            default: throw DeliveryFailure.rejected
            }
        }
    }

    static func validate(_ response: HTTPURLResponse, now: Date = Date()) throws {
        switch response.statusCode {
        case 200...299: return
        case 408, 429, 500...599:
            let delay = response.value(forHTTPHeaderField: "Retry-After").flatMap { raw -> Double? in
                if let seconds = UInt(raw) { return Double(seconds) }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                return formatter.date(from: raw).map { max(0, $0.timeIntervalSince(now)) }
            }
            throw DeliveryFailure.transient(retryAfter: delay)
        default: throw DeliveryFailure.rejected
        }
    }

    static func decode(_ data: Data) throws -> Set<UUID> {
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else {
            throw DeliveryFailure.rejected
        }
        return Set(receipt.accepted)
    }
}
