import Foundation

/// Something that turns cleaned statement text into structured JSON. The real one is Claude;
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
        case .noKey: return "The Claude key is not in the keychain."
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
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 1800
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    public var hasKey: Bool { secrets.read(service: SecretService.claudeKey, account: nil)?.isEmpty == false }

    /// The first-read model for statements, for callers that don't choose.
    public func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        try await read(system: system, user: user, schema: schema, with: ModelMix.statementFirst).value
    }

    public func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
        guard let key = secrets.read(service: SecretService.claudeKey, account: nil)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { throw ClaudeError.noKey }
        var body: [String: JSONValue] = [
            "model": .string(choice.id),
            "max_tokens": 64000,
            "stream": true,
            "system": .string(system),
            "output_config": ["effort": .string(choice.effort), "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": .string(user)]],
        ]
        // A declined read is retried on the model Anthropic recommends. Haiku 5.5 has no such fallback.
        if choice.serverFallback { body["fallbacks"] = "default" }
        var attempt = 0
        while true {
            attempt += 1
            do {
                let answer = try await stream(body: .object(body), key: key, fallbackBeta: choice.serverFallback)
                guard let value = JSONValue.parse(answer.text) else { throw ClaudeError.badOutput }
                let other = answer.model.flatMap { $0.hasPrefix(choice.id) ? nil : $0 }
                return ReadResult(value: value, usage: answer.usage, answeredBy: other)
            } catch ClaudeError.busy(_, _, let wait) where attempt < 4 {
                // Wait as long as the server asked (Retry-After), or back off: 8, 16, 32 seconds.
                let seconds = min(wait ?? pow(2.0, Double(attempt)) * 4, 120)
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch let error as URLError where Self.retryable.contains(error.code) && attempt < 4 {
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 2_000_000_000))
            }
        }
    }

    /// Network hiccups worth trying again.
    static let retryable: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
                                                .cannotFindHost, .dnsLookupFailed]

    private func stream(body: JSONValue, key: String, fallbackBeta: Bool) async throws -> StreamCollector.Answer {
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if fallbackBeta { req.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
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

        var collector = StreamCollector()
        for try await line in bytes.lines { try collector.take(line) }
        return try collector.finish()
    }
}

/// Gathers the answer text, the tokens used and the answering model from the Messages API's server-sent events.
struct StreamCollector {
    struct Answer { var text: String; var usage: TokenUsage; var model: String? }
    var text = ""
    var stopReason: String?
    var usage = TokenUsage()
    var model: String?

    mutating func take(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = JSONValue.parse(payload), let type = event["type"]?.string else { return }
        switch type {
        // After a mid-answer decline the fallback model continues from the partial text on the same
        // stream, so the text keeps accumulating across the "fallback" block.
        case "content_block_delta":
            if event["delta"]?["type"]?.string == "text_delta", let t = event["delta"]?["text"]?.string { text += t }
        case "message_start":
            model = event["message"]?["model"]?.string
            if let u = event["message"]?["usage"] { take(usage: u) }
        case "message_delta":
            if let r = event["delta"]?["stop_reason"]?.string { stopReason = r }
            if let u = event["usage"] { take(usage: u) }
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

    func finish() throws -> Answer {
        switch stopReason {
        case "refusal": throw ClaudeError.refused
        case "max_tokens": throw ClaudeError.tooLong
        default: return Answer(text: text, usage: usage, model: model)
        }
    }
}
