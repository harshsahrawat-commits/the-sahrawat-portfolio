import Foundation

/// Something that turns statement text into structured JSON. The real one is Claude;
/// tests use a made-up stand-in.
public protocol ReadingModel: Sendable {
    func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue
    /// Reads with a chosen model (see ModelMix) and reports the tokens used. Stand-ins answer the same either way.
    func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult
}

public extension ReadingModel {
    func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
        ReadResult(value: try await extract(system: system, user: user, schema: schema))
    }
}

/// A read that failed after tokens were spent (an answer that couldn't be understood, a refusal, or one cut off at the
/// length limit), with what was spent, so the cost still counts.
public struct PaidFailure: Error, LocalizedError {
    public let error: ClaudeError
    public let attempts: [ReadResult.Attempt]
    public var errorDescription: String? { error.errorDescription }
}

public extension Error {
    /// The Claude error behind this error, whether it came plain or with its cost.
    var claudeError: ClaudeError? { (self as? ClaudeError) ?? (self as? PaidFailure)?.error }
}

public enum ClaudeError: Error, LocalizedError, Equatable {
    case noKey
    case badKey
    case refused
    case tooLong
    case http(Int, String)
    /// Busy or rate-limited (429, 529 and similar), with how long the server asked us to wait, if it said.
    case busy(Int, String, Double?)
    case badOutput
    public var errorDescription: String? {
        switch self {
        case .noKey: return "The Claude key is not in the keychain. Settings shows how to add it, under Claude."
        case .badKey: return "Claude did not accept the key in the keychain."
        case .refused: return "Claude declined to read this file."
        case .tooLong: return "This file is too long to read in one go."
        case .http(let code, let msg): return "Claude could not be reached (\(code)). \(msg)"
        case .busy(let code, let msg, _): return "Claude is busy right now (\(code)). \(msg)"
        case .badOutput: return "Claude's answer could not be understood."
        }
    }
}

/// Calls the Claude Messages API over HTTPS. The key is read from the keychain for each call and
/// is never stored, logged or shown.
public struct ClaudeClient: ReadingModel {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    let secrets: SecretStore
    let session: URLSession

    public init(secrets: SecretStore) {
        self.secrets = secrets
        // The key goes only to api.anthropic.com: redirects are refused, never followed with the key.
        session = Self.makeSession()
    }

    public var hasKey: Bool { secrets.read(service: SecretService.claudeKey, account: nil)?.isEmpty == false }

    /// The first-read model for statements, for callers that don't choose.
    public func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        try await read(system: system, user: user, schema: schema, with: ModelMix.statementFirst).value
    }

    public func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
        let key = try Self.key(secrets)
        let body = Self.body(system: system, user: user, schema: schema, choice: choice, streaming: true)
        var attempt = 0
        while true {
            attempt += 1
            do {
                let answer = try await stream(body: .object(body), key: key, fallbackBeta: choice.serverFallback)
                let served = answer.served
                let attempts = answer.attempts(chosen: choice.id)
                switch answer.stopReason {
                case "refusal": throw PaidFailure(error: .refused, attempts: attempts)
                case "max_tokens": throw PaidFailure(error: .tooLong, attempts: attempts)
                default: break
                }
                guard let value = JSONValue.parse(answer.text) else { throw PaidFailure(error: .badOutput, attempts: attempts) }
                let other = served.flatMap { ModelMix.sameModel($0, choice.id) ? nil : $0 }
                let total = attempts.map(\.usage).reduce(TokenUsage(), +)
                return ReadResult(value: value, usage: total, answeredBy: other, attempts: attempts)
            } catch ClaudeError.busy(_, _, let wait) where attempt < 4 {
                // Wait as long as the server asked (Retry-After), or back off: 8, 16, 32 seconds.
                let seconds = max(0, min(wait ?? pow(2.0, Double(attempt)) * 4, 120))
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch let error as URLError where Self.retryable.contains(error.code) && attempt < 4 {
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 2_000_000_000))
            }
        }
    }

    /// The Claude key from the keychain, read for each call and never kept.
    static func key(_ secrets: SecretStore) throws -> String {
        guard let key = secrets.read(service: SecretService.claudeKey, account: nil)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { throw ClaudeError.noKey }
        return key
    }

    /// The request, the same for a read now and for the weekly run, except that the weekly run (Claude's batch service)
    /// can't stream or use the server-side fallback.
    static func body(system: String, user: String, schema: JSONValue, choice: ModelChoice, streaming: Bool) -> [String: JSONValue] {
        var body: [String: JSONValue] = [
            "model": .string(choice.id),
            "max_tokens": 64000,
            "system": .string(system),
            "output_config": ["effort": .string(choice.effort), "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": .string(user)]],
        ]
        if streaming {
            body["stream"] = true
            // A declined read is retried on the model Anthropic recommends. Haiku 5.5 has no such fallback.
            if choice.serverFallback { body["fallbacks"] = "default" }
        }
        return body
    }

    /// Network hiccups worth trying again.
    static let retryable: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
                                                .cannotFindHost, .dnsLookupFailed]

    private func stream(body: JSONValue, key: String, fallbackBeta: Bool) async throws -> StreamCollector.Answer {
        let bytes = try await Self.open(body, key: key, betas: fallbackBeta ? [Self.fallbackBeta] : [], session: session)
        var collector = StreamCollector()
        for try await line in bytes.lines { try collector.take(line) }
        return collector.answer
    }

    /// Sends one streaming request to the Messages API and returns its events once the answer has begun. A refused key,
    /// a busy server and any other failure become a ClaudeError. Statement reading and the assistant both come here, so
    /// there is one way to reach Claude.
    static func open(_ body: JSONValue, key: String, betas: [String], session: URLSession) async throws -> URLSession.AsyncBytes {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        if !betas.isEmpty { req.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = Data(body.encodedString().utf8)

        let (bytes, response) = try await session.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var errorText = ""
            for try await line in bytes.lines { errorText += line; if errorText.count > 2000 { break } }
            if status == 401 { throw ClaudeError.badKey }
            let message = JSONValue.parse(errorText)?["error"]?["message"]?.string ?? ""
            if status == 429 || status >= 500 {
                let wait = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init)
                throw ClaudeError.busy(status, message, wait)
            }
            throw ClaudeError.http(status, message)
        }
        return bytes
    }

    /// The session every call to Claude uses: nothing cached, long time limits for long answers, and redirects refused,
    /// so the key goes only to api.anthropic.com.
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 1800
        config.urlCache = nil
        return URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }
}

/// Gathers the answer text, the tokens used and the answering model from the Messages API's server-sent events.
struct StreamCollector {
    struct Iteration { var model: String?; var usage: TokenUsage }
    struct Answer {
        var text: String; var usage: TokenUsage; var model: String?
        var stopReason: String? = nil; var fallbackTo: String? = nil; var iterations: [Iteration] = []

        /// Who answered: a mid-stream fallback block names the model that took over; otherwise message_start.
        var served: String? { fallbackTo ?? model }

        /// Each model's turn at the request with the tokens it used, so each is priced at its own rates.
        func attempts(chosen: String) -> [ReadResult.Attempt] {
            iterations.isEmpty
                ? [.init(model: served ?? chosen, usage: usage)]
                : iterations.enumerated().map { i, it in .init(model: it.model ?? (i == 0 ? chosen : served ?? chosen), usage: it.usage) }
        }
    }
    var text = ""
    var stopReason: String?
    var usage = TokenUsage()
    var model: String?
    var fallbackTo: String?
    var iterations: [Iteration] = []

    var answer: Answer { Answer(text: text, usage: usage, model: model, stopReason: stopReason, fallbackTo: fallbackTo, iterations: iterations) }

    mutating func take(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = JSONValue.parse(payload), let type = event["type"]?.string else { return }
        switch type {
        // After a mid-answer decline the fallback model continues from the partial text on the same
        // stream, so the text keeps accumulating across the "fallback" block.
        case "content_block_delta":
            if event["delta"]?["type"]?.string == "text_delta", let t = event["delta"]?["text"]?.string { text += t }
        case "content_block_start":
            // A server-side fallback marks the switch with a "fallback" block naming the model that took over.
            if event["content_block"]?["type"]?.string == "fallback", let to = event["content_block"]?["to"]?["model"]?.string { fallbackTo = to }
        case "message_start":
            model = event["message"]?["model"]?.string
            if let u = event["message"]?["usage"] { take(usage: u) }
        case "message_delta":
            if let r = event["delta"]?["stop_reason"]?.string { stopReason = r }
            if let u = event["usage"] {
                take(usage: u)
                // Each attempt (the declined one and the fallback) is billed at its own model's rates.
                if let its = u["iterations"]?.array, !its.isEmpty {
                    iterations = its.map { it in
                        var x = StreamCollector(); x.take(usage: it)
                        return Iteration(model: it["model"]?.string, usage: x.usage)
                    }
                }
            }
        case "error":
            let msg = event["error"]?["message"]?.string ?? "stream error"
            let kind = event["error"]?["type"]?.string ?? ""
            throw ClaudeError.busy(kind == "overloaded_error" ? 529 : 500, msg, nil)
        default:
            break
        }
    }

    /// Counts in "usage" are running totals for the message, so the latest value wins.
    mutating func take(usage u: JSONValue) {
        if let v = u["input_tokens"]?.double { usage.input = Int(v) }
        if let v = u["output_tokens"]?.double { usage.output = Int(v) }
        if let v = u["cache_read_input_tokens"]?.double { usage.cacheRead = Int(v) }
        if let v = u["cache_creation_input_tokens"]?.double { usage.cacheWrite = Int(v) }
    }

}
