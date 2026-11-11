import Foundation

/// Something that turns cleaned statement text into structured JSON. The real one is Claude;
/// tests use a made-up stand-in.
public protocol ReadingModel: Sendable {
    func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue
}

public enum ClaudeError: Error, LocalizedError, Equatable {
    case noKey
    case badKey
    case refused
    case tooLong
    case http(Int, String)
    case badOutput
    public var errorDescription: String? {
        switch self {
        case .noKey: return "The Claude key is not in the keychain."
        case .badKey: return "Claude did not accept the key in the keychain."
        case .refused: return "Claude declined to read this file."
        case .tooLong: return "This file is too long to read in one go."
        case .http(let code, let msg): return "Claude could not be reached (\(code)). \(msg)"
        case .badOutput: return "Claude's answer could not be understood."
        }
    }
}

/// Calls the Claude Messages API over HTTPS. The key is read from the keychain for each call and
/// is never stored, logged or shown.
public struct ClaudeClient: ReadingModel {
    public static let model = "claude-fable-5-2"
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

    public func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        guard let key = secrets.read(service: SecretService.claudeKey, account: nil)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { throw ClaudeError.noKey }
        let body: JSONValue = [
            "model": .string(Self.model),
            "max_tokens": 64000,
            "stream": true,
            "fallbacks": "default",
            "system": .string(system),
            "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": .string(user)]],
        ]
        var attempt = 0
        while true {
            attempt += 1
            do {
                let text = try await stream(body: body, key: key)
                guard let value = JSONValue.parse(text) else { throw ClaudeError.badOutput }
                return value
            } catch ClaudeError.http(let code, let msg) where (code == 429 || code >= 500) && attempt < 4 {
                _ = msg
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 4_000_000_000))
            }
        }
    }

    private func stream(body: JSONValue, key: String) async throws -> String {
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        req.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        req.httpBody = Data(body.encodedString().utf8)

        let (bytes, response) = try await session.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var errorText = ""
            for try await line in bytes.lines { errorText += line; if errorText.count > 2000 { break } }
            if status == 401 { throw ClaudeError.badKey }
            let message = JSONValue.parse(errorText)?["error"]?["message"]?.string ?? ""
            throw ClaudeError.http(status, message)
        }

        var collector = StreamCollector()
        for try await line in bytes.lines { try collector.take(line) }
        return try collector.finish()
    }
}

/// Gathers the answer text from the Messages API's server-sent events.
struct StreamCollector {
    var text = ""
    var stopReason: String?

    mutating func take(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = JSONValue.parse(payload), let type = event["type"]?.string else { return }
        switch type {
        // After a mid-answer decline the fallback model continues from the partial text on the same
        // stream, so the text keeps accumulating across the "fallback" block.
        case "content_block_delta":
            if event["delta"]?["type"]?.string == "text_delta", let t = event["delta"]?["text"]?.string { text += t }
        case "message_delta":
            if let r = event["delta"]?["stop_reason"]?.string { stopReason = r }
        case "error":
            let msg = event["error"]?["message"]?.string ?? "stream error"
            let kind = event["error"]?["type"]?.string ?? ""
            throw ClaudeError.http(kind == "overloaded_error" ? 529 : 500, msg)
        default:
            break
        }
    }

    func finish() throws -> String {
        switch stopReason {
        case "refusal": throw ClaudeError.refused
        case "max_tokens": throw ClaudeError.tooLong
        default: return text
        }
    }
}
