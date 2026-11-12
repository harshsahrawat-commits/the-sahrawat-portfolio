import Foundation

/// One request in a weekly run: which file and part (in `customId`), and what to send.
public struct BatchRequest: Sendable {
    public let customId: String
    public let system: String
    public let user: String
    public let schema: JSONValue
    public let choice: ModelChoice
    public init(customId: String, system: String, user: String, schema: JSONValue, choice: ModelChoice) {
        self.customId = customId; self.system = system; self.user = user; self.schema = schema; self.choice = choice
    }
}

/// One answer from a finished weekly run.
public struct BatchResult: Sendable {
    public enum Outcome: Sendable {
        /// A usable answer.
        case answered(ReadResult)
        /// Paid for but not usable: declined, cut off at the length limit, or not understood.
        case unusable(ClaudeError, [ReadResult.Attempt])
        /// Claude reported an error for this request instead of reading it (not charged). It may happen again.
        case errored(String)
        /// Never reached (the run was canceled, or its 24 hours ran out): not charged; it can simply go again.
        case notRun(String)
    }
    public let customId: String
    public let outcome: Outcome
    public init(customId: String, outcome: Outcome) { self.customId = customId; self.outcome = outcome }
}

/// What the weekly reading needs from Claude's Message Batches API: half the normal price, answers within 24 hours
/// (usually within an hour). Checked against Anthropic's documentation on 2026-11-13: structured answers work in
/// batches; streaming and server-side fallbacks don't, so batch requests go without them.
public protocol BatchReading: Sendable {
    /// Sends the requests as one run and returns its id.
    func send(_ requests: [BatchRequest]) async throws -> String
    /// Nil while the run is still going; every answer once it has ended.
    func answers(_ batchId: String) async throws -> [BatchResult]?
    /// Deletes a finished run and its answers at Anthropic, once they're saved here (otherwise kept there 29 days).
    func delete(_ batchId: String) async throws
}

/// The Message Batches API over HTTPS, with the key read from the keychain for each call (never stored or shown).
public struct ClaudeBatchClient: BatchReading {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages/batches")!

    let secrets: SecretStore
    let session: URLSession

    public init(secrets: SecretStore) {
        self.secrets = secrets
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300
        config.urlCache = nil
        // The key goes only to api.anthropic.com: redirects are refused, never followed with the key.
        session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }


    public func send(_ requests: [BatchRequest]) async throws -> String {
        let body: JSONValue = ["requests": .array(requests.map { r in
            ["custom_id": .string(r.customId),
             "params": .object(ClaudeClient.body(system: r.system, user: r.user, schema: r.schema, choice: r.choice, streaming: false))]
        })]
        let data = try await call(Self.endpoint, method: "POST", body: Data(body.encodedString().utf8))
        guard let id = JSONValue.parse(String(decoding: data, as: UTF8.self))?["id"]?.string, Self.isBatchId(id) else { throw ClaudeError.badOutput }
        return id
    }

    public func answers(_ batchId: String) async throws -> [BatchResult]? {
        guard Self.isBatchId(batchId) else { throw ClaudeError.badOutput }
        let info = try await call(Self.endpoint.appendingPathComponent(batchId), method: "GET", body: nil)
        let batch = JSONValue.parse(String(decoding: info, as: UTF8.self))
        guard batch?["processing_status"]?.string == "ended" else { return nil }
        // The results file is fetched with the key, so only from Anthropic's own address.
        guard let link = batch?["results_url"]?.string, let url = URL(string: link), Self.isAnthropic(url) else { throw ClaudeError.badOutput }
        let lines = String(decoding: try await call(url, method: "GET", body: nil), as: UTF8.self)
        return lines.split(whereSeparator: \.isNewline).compactMap { Self.parse(String($0)) }
    }

    public func delete(_ batchId: String) async throws {
        guard Self.isBatchId(batchId) else { throw ClaudeError.badOutput }
        _ = try await call(Self.endpoint.appendingPathComponent(batchId), method: "DELETE", body: nil)
    }

    /// https://api.anthropic.com/v1/messages/batches/… only: no other port, no user name or password in the address.
    static func isAnthropic(_ url: URL) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return c.scheme == "https" && c.host == "api.anthropic.com" && (c.port == nil || c.port == 443)
            && c.user == nil && c.password == nil && c.path.hasPrefix("/v1/messages/batches/")
    }

    /// Anthropic's batch ids look like "msgbatch_013Zva2CMHLNnXjNJJKqJ2EF"; anything else never goes into an address.
    static func isBatchId(_ id: String) -> Bool {
        id.hasPrefix("msgbatch_") && id.count > 9 && id.count <= 100 && id.dropFirst(9).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// One line of a run's results file (JSON Lines).
    static func parse(_ line: String) -> BatchResult? {
        guard let row = JSONValue.parse(line), let id = row["custom_id"]?.string, let result = row["result"] else { return nil }
        switch result["type"]?.string {
        case "succeeded":
            let message = result["message"] ?? .null
            let text = (message["content"]?.array ?? []).filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined()
            var usage = StreamCollector()
            if let u = message["usage"] { usage.take(usage: u) }
            let model = message["model"]?.string
            let attempts = [ReadResult.Attempt(model: model, usage: usage.usage)]
            switch message["stop_reason"]?.string {
            case "refusal": return BatchResult(customId: id, outcome: .unusable(.refused, attempts))
            case "max_tokens": return BatchResult(customId: id, outcome: .unusable(.tooLong, attempts))
            default: break
            }
            guard let value = JSONValue.parse(text) else { return BatchResult(customId: id, outcome: .unusable(.badOutput, attempts)) }
            return BatchResult(customId: id, outcome: .answered(ReadResult(value: value, usage: usage.usage, answeredBy: model, attempts: attempts)))
        case "errored":
            let message = result["error"]?["error"]?["message"]?.string ?? result["error"]?["message"]?.string ?? "an error"
            return BatchResult(customId: id, outcome: .errored(message))
        case let other:
            return BatchResult(customId: id, outcome: .notRun(other ?? "unknown"))   // canceled or expired
        }
    }

    private func call(_ url: URL, method: String, body: Data?) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(try ClaudeClient.key(secrets), forHTTPHeaderField: "x-api-key")
        req.setValue(ClaudeClient.apiVersion, forHTTPHeaderField: "anthropic-version")
        req.httpBody = body
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if status == 401 { throw ClaudeError.badKey }
            let message = JSONValue.parse(String(decoding: data.prefix(2000), as: UTF8.self))?["error"]?["message"]?.string ?? ""
            if status == 429 || status >= 500 {
                let wait = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init)
                throw ClaudeError.busy(status, message, wait)
            }
            throw ClaudeError.http(status, message)
        }
        return data
    }
}

/// Refuses every redirect, so a request carrying the key is never sent on to another address.
final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
