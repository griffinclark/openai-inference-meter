import Foundation

@main
enum CostChecks {
    static func main() async throws {
        let now = date("2026-11-01T23:00:00Z")
        let today = timestamp("2026-11-01T00:00:00Z")
        let monday = timestamp("2026-10-26T00:00:00Z")
        let older = timestamp("2026-10-25T00:00:00Z")

        let fixture = Stub([
            (200, """
            {"data":[{"start_time":\(monday),"results":[
                {"amount":{"value":5.25,"currency":"usd"},"line_item":"gpt-6.2-astra, input_tokens"},
                {"amount":{"value":0.50,"currency":"eur"},"line_item":"text-embedding-3-small, input"}]},
                {"start_time":\(older),"results":[
                {"amount":{"value":500,"currency":"usd"},"line_item":"gpt-6.2-astra, input_tokens"}]}],
             "has_more":true,"next_page":"opaque+cursor/= &"}
            """),
            (200, """
            {"data":[{"start_time":\(today),"results":[
                {"amount":{"value":0.72,"currency":"usd"},"line_item":"gpt-6.2-astra, input_tokens"},
                {"amount":{"value":0.28,"currency":"USD"},"line_item":"gpt-6.2-astra, input_tokens"},
                {"amount":{"value":-0.10,"currency":"usd"},"line_item":"ft-gpt-4o, output"},
                {"amount":{"value":0.15,"currency":"usd"},"line_item":"evals | o3, cached input"},
                {"amount":{"value":3,"currency":"usd"},"line_item":"assistants api | file search"},
                {"amount":{"value":4,"currency":"usd"},"line_item":"gpt-4o, training tokens"},
                {"amount":{"value":2,"currency":"usd"},"line_item":null}]}],
             "has_more":false,"next_page":null}
            """)
        ])
        let client = CostsClient { try await fixture.send($0) }
        let snapshot = try await client.fetch(key: "test-key", project: "proj_synthetic", now: now)

        let requests = await fixture.requests
        assert(requests.count == 2)
        for request in requests {
            assert(request.url?.scheme == "https")
            assert(request.url?.host == "api.openai.com")
            assert(request.url?.path == "/v1/organization/costs")
            assert(request.httpMethod == "GET")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let parameters = query(request)
            assert(parameters["start_time"] == String(monday))
            assert(parameters["end_time"] == String(Int64(now.timeIntervalSince1970)))
            assert(parameters["bucket_width"] == "1d")
            assert(parameters["group_by"] == "line_item")
            assert(parameters["project_ids"] == "proj_synthetic")
            assert(request.url?.absoluteString.contains("test-key") == false)
        }
        assert(query(requests[0])["page"] == nil)
        assert(query(requests[1])["page"] == "opaque+cursor/= &")
        assert(requests[1].url?.absoluteString.contains("page=opaque%2B") == true)

        let todayTotals = totals(snapshot, period: .today, scope: .inference, now: now)
        assert(todayTotals == ["USD": Decimal(string: "1.05")!])
        assert(totals(snapshot, period: .month, scope: .inference, now: now) == todayTotals)
        assert(totals(snapshot, period: .week, scope: .inference, now: now) ==
               ["USD": Decimal(string: "6.30")!, "EUR": Decimal(string: "0.50")!])
        assert(totals(snapshot, period: .today, scope: .all, now: now) ==
               ["USD": Decimal(string: "10.05")!])
        assert(snapshot.lines(for: .today, scope: .all, now: now).contains { $0.item == "Unattributed charges" })
        assert(snapshot.lines(for: .today, scope: .inference, now: now).first?.amount == 1)
        assert(MenuBarSpend(snapshot: snapshot, scope: .inference, now: now).title.hasPrefix("OpenAI "))

        let nextDay = date("2026-11-02T00:00:00Z")
        assert(!snapshot.covers(.today, now: nextDay))
        assert(!snapshot.covers(.week, now: nextDay))
        assert(snapshot.covers(.month, now: nextDay))
        assert(MenuBarSpend(snapshot: snapshot, scope: .inference, now: nextDay).title == "OpenAI —")
        assert(totals(snapshot, period: .month, scope: .inference, now: nextDay) == todayTotals)

        let unfiltered = Stub([(200, #"{"data":[],"has_more":false}"#)])
        let unfilteredClient = CostsClient { try await unfiltered.send($0) }
        let empty = try await unfilteredClient.fetch(key: "test-key", project: nil, now: now)
        assert(empty.covers(.today, now: now))
        assert(empty.lines(for: .today, scope: .inference, now: now).isEmpty)
        let unfilteredRequest = await unfiltered.requests[0]
        assert(query(unfilteredRequest)["project_ids"] == nil)

        try await expectError(.unauthorized, responses: [(403, "private response")], now: now)
        try await expectError(.rateLimited, responses: [(429, "")], now: now)
        try await expectError(.badResponse, responses: [(200, #"{"data":[],"has_more":true}"#)], now: now)
        let repeated = (200, #"{"data":[],"has_more":true,"next_page":"same"}"#)
        try await expectError(.badResponse, responses: [repeated, repeated], now: now)
        try await checkBillingKeyReplacement()
        print("Cost checks passed")
    }

    @MainActor
    private static func checkBillingKeyReplacement() async throws {
        let service = "app.openaiinferencemeter.tests.\(UUID().uuidString)"
        let credentials = CredentialStore(service: service)
        let defaults = UserDefaults(suiteName: service)!
        defer {
            try? credentials.remove()
            defaults.removePersistentDomain(forName: service)
        }

        let original = "sk-admin-original-test"
        let rejected = "sk-proj-rejected-test"
        let replacement = "sk-admin-replacement-test"
        try credentials.save(original)
        defaults.set("proj_original", forKey: "ProjectID")
        let stub = Stub([(403, ""), (200, #"{"data":[],"has_more":false}"#)])
        let model = MeterModel(defaults: defaults, credentials: credentials,
                               client: CostsClient { try await stub.send($0) })
        let save: (String, String, CostScope) async throws -> Void = model.save

        do {
            try await save(rejected, "proj_candidate", .all)
            throw ReplacementCheckFailed("Saving must report denied billing access.")
        } catch CostsError.unauthorized {
            guard try credentials.read() == original,
                  model.project == "proj_original", model.scope == .inference,
                  defaults.string(forKey: "ProjectID") == "proj_original" else {
                throw ReplacementCheckFailed("Denied access must preserve the saved key and preferences.")
            }
        }

        try await save(replacement, "proj_candidate", .all)
        guard try credentials.read() == replacement, model.connected,
              model.project == "proj_candidate", model.scope == .all,
              model.snapshot != nil, model.error == nil,
              defaults.string(forKey: "ProjectID") == "proj_candidate" else {
            throw ReplacementCheckFailed("A verified key must replace the saved key and show the fetched billing data.")
        }

        let requests = await stub.requests
        guard requests.count == 2,
              requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer \(rejected)",
              requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(replacement)",
              query(requests[1])["project_ids"] == "proj_candidate" else {
            throw ReplacementCheckFailed("Each save must check the submitted key and project once.")
        }
        try credentials.remove()
    }

    private struct ReplacementCheckFailed: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            errorDescription = message
        }
    }

    private static func expectError(_ expected: CostsError, responses: [(Int, String)], now: Date) async throws {
        let stub = Stub(responses)
        do {
            let client = CostsClient { try await stub.send($0) }
            _ = try await client.fetch(key: "test-key", project: nil, now: now)
            preconditionFailure("Expected \(expected)")
        } catch let error as CostsError {
            assert(error.localizedDescription == expected.localizedDescription)
        }
    }

    private static func totals(_ snapshot: CostSnapshot, period: CostPeriod, scope: CostScope, now: Date) -> [String: Decimal] {
        let totals = CurrencyTotal.totals(for: snapshot.lines(for: period, scope: scope, now: now))
        return Dictionary(uniqueKeysWithValues: totals.map { ($0.currency, $0.amount) })
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
    }

    private static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private static func timestamp(_ value: String) -> Int64 {
        Int64(date(value).timeIntervalSince1970)
    }
}

private actor Stub {
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        precondition(!responses.isEmpty, "Unexpected request")
        let (status, body) = responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}
