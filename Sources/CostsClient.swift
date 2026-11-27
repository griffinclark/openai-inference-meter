import Foundation

enum CostsError: LocalizedError {
    case credentials
    case project
    case disconnected
    case unauthorized
    case rateLimited
    case request(Int)
    case badResponse
    case network

    var errorDescription: String? {
        switch self {
        case .credentials: return "Enter a valid OpenAI Admin API key."
        case .project: return "Enter a project ID beginning with proj_, or leave it blank."
        case .disconnected: return "Connect an OpenAI Admin API key in Settings."
        case .unauthorized: return "Use an active organization Admin API key with access to OpenAI costs. Project API keys cannot read billing data."
        case .rateLimited: return "OpenAI is rate limiting billing requests. Try again later."
        case .request(let status): return "OpenAI returned HTTP \(status). Check the project ID or try again later."
        case .badResponse: return "OpenAI returned an unexpected billing response."
        case .network: return "Could not reach OpenAI. Check your connection and try again."
        }
    }
}

struct CostsClient {
    private struct Page: Decodable {
        let data: [CostBucket]
        let hasMore: Bool
        let nextPage: String?
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = CostsClient.sendDirect) {
        self.send = send
    }

    static func sendDirect(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    func fetch(key: String, project: String?, now: Date = .now) async throws -> CostSnapshot {
        let start = min(CostPeriod.week.start(at: now), CostPeriod.month.start(at: now))
        var query = [
            URLQueryItem(name: "start_time", value: String(Int64(start.timeIntervalSince1970))),
            URLQueryItem(name: "end_time", value: String(Int64(now.timeIntervalSince1970))),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "group_by", value: "line_item")
        ]
        if let project {
            query.append(URLQueryItem(name: "project_ids", value: project))
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var buckets: [CostBucket] = []
        var seenCursors: Set<String> = []
        var cursor: String?

        repeat {
            try Task.checkCancellation()
            var url = URLComponents()
            url.scheme = "https"
            url.host = "api.openai.com"
            url.path = "/v1/organization/costs"
            url.queryItems = query + (cursor.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let endpoint = url.url else { throw CostsError.badResponse }

            var request = URLRequest(url: endpoint)
            request.httpMethod = "GET"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await send(request)
            } catch {
                try Task.checkCancellation()
                throw CostsError.network
            }
            guard let response = response as? HTTPURLResponse else { throw CostsError.badResponse }
            switch response.statusCode {
            case 200: break
            case 401, 403: throw CostsError.unauthorized
            case 429: throw CostsError.rateLimited
            default: throw CostsError.request(response.statusCode)
            }

            guard let page = try? decoder.decode(Page.self, from: data) else { throw CostsError.badResponse }
            guard page.data.allSatisfy({ bucket in
                bucket.results.allSatisfy { entry in
                    let code = entry.amount.currency.utf8
                    return code.count == 3 && code.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
                }
            }) else { throw CostsError.badResponse }
            buckets.append(contentsOf: page.data)

            cursor = nil
            if page.hasMore {
                guard let next = page.nextPage, !next.isEmpty, seenCursors.count < 39,
                      seenCursors.insert(next).inserted else { throw CostsError.badResponse }
                cursor = next
            }
        } while cursor != nil

        return CostSnapshot(queriedAt: now, fetchedAt: .now, buckets: buckets)
    }
}
