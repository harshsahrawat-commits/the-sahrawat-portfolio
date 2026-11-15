import Foundation

/// One message of a chat, as sent to Claude and saved: who wrote it and its content blocks.
public struct ChatMessage: Sendable, Equatable, Codable {
    /// user, assistant, or system (a short note from the app, such as today's date).
    public var role: String
    public var content: [JSONValue]
    /// The model that wrote an assistant message.
    public var model: String?

    public init(role: String, content: [JSONValue], model: String? = nil) {
        self.role = role
        self.content = content
        self.model = model
    }

    public static func user(_ text: String) -> ChatMessage { ChatMessage(role: "user", content: [["type": "text", "text": .string(text)]]) }
    public static func system(_ text: String) -> ChatMessage { ChatMessage(role: "system", content: [["type": "text", "text": .string(text)]]) }

    /// The words in its text blocks.
    public var text: String {
        content.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }.joined()
    }

    /// The tool requests in an assistant message.
    public var toolUses: [JSONValue] { content.filter { $0["type"]?.string == "tool_use" } }
}

/// Everything Claude is sent for one step of a conversation.
public struct AssistantRequest: Sendable {
    public var model: ModelChoice
    /// The fixed start: the instructions, then the notes the assistant remembers. It stays the same from one request to
    /// the next, so it is cached.
    public var system: [String]
    public var tools: [JSONValue]
    /// The chat so far, exactly as saved, then this turn's new messages.
    public var messages: [ChatMessage]
    public var maxTokens: Int
}

/// What came back for one request.
public struct AssistantReply: Sendable {
    /// The content blocks in the form they are saved and sent back.
    public var content: [JSONValue]
    /// end_turn, tool_use, max_tokens, refusal, and so on.
    public var stopReason: String?
    /// The model that answered (a fallback model, if one took over).
    public var model: String?
    /// The tokens each model used, so each is priced at its own rates.
    public var attempts: [ReadResult.Attempt]
    /// Tool requests whose input didn't arrive as a complete JSON object. They are answered with an error, never run.
    public var brokenInputs: Set<String>

    public init(content: [JSONValue], stopReason: String?, model: String?, attempts: [ReadResult.Attempt], brokenInputs: Set<String> = []) {
        self.content = content
        self.stopReason = stopReason
        self.model = model
        self.attempts = attempts
        self.brokenInputs = brokenInputs
    }
}

/// Something that answers the assistant's requests. The real one is Claude; tests use a stand-in that never leaves the Mac.
public protocol AssistantModel: Sendable {
    /// Answers one request. `onText` gets the answer's words as they arrive, to show them as they are written.
    func reply(_ request: AssistantRequest, onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply
}

/// The assistant's requests to the Claude Messages API, streamed. The key is read from the keychain for each request and
/// is never stored, logged or shown.
public struct ClaudeAssistantClient: AssistantModel {
    /// Lets a request ask Claude to drop earlier reasoning it can't check, instead of refusing the request (see `body`).
    static let bindingBeta = "thinking-binding-controls-2026-08-01"

    let secrets: SecretStore
    let session: URLSession

    public init(secrets: SecretStore) {
        self.secrets = secrets
        session = ClaudeClient.makeSession()
    }

    public func reply(_ request: AssistantRequest, onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply {
        let key = try ClaudeClient.key(secrets)
        let body = Self.body(request)
        let betas = (request.model.serverFallback ? [ClaudeClient.fallbackBeta] : []) + [Self.bindingBeta]
        var attempt = 0
        while true {
            attempt += 1
            var shown = false
            do {
                let bytes = try await ClaudeClient.open(body, key: key, betas: betas, session: session)
                var collector = BlockCollector()
                for try await line in bytes.lines {
                    if let words = try collector.take(line) {
                        shown = true
                        onText(words)
                    }
                }
                return collector.reply(chosen: request.model.id)
            } catch ClaudeError.busy(_, _, let wait) where attempt < 4 && !shown {
                // Tried again only before any words were shown, so an answer never appears twice.
                let seconds = max(0, min(wait ?? pow(2.0, Double(attempt)) * 4, 120))
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch let error as URLError where ClaudeClient.retryable.contains(error.code) && attempt < 4 && !shown {
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 2_000_000_000))
            }
        }
    }

    /// The request body.
    ///
    /// - Caching: a breakpoint on the last block of the fixed start (tools and instructions come first in what is cached,
    ///   then the notes), and one on the last message the app wrote, so each new round re-reads the chat from the cache.
    /// - Thinking is adaptive (always on for Opus 5.5) at the model's effort. Claude checks that earlier reasoning comes
    ///   back in the chat that produced it. The app never edits a saved message, but the fixed start does change when the
    ///   notes or the instructions change, so the request asks Claude to drop reasoning it can't check rather than refuse
    ///   the whole chat.
    /// - Tool inputs stream as they are written; the app checks each one in full before running it.
    static func body(_ r: AssistantRequest) -> JSONValue {
        var system: [JSONValue] = r.system.filter { !$0.isEmpty }.map { ["type": "text", "text": .string($0)] }
        if let last = system.indices.last { system[last] = cached(system[last]) }
        var messages = r.messages.map(wire)
        if let last = r.messages.lastIndex(where: { $0.role == "user" }), case .array(var blocks)? = messages[last]["content"], !blocks.isEmpty {
            blocks[blocks.count - 1] = cached(blocks[blocks.count - 1])
            messages[last] = ["role": "user", "content": .array(blocks)]
        }
        var body: [String: JSONValue] = [
            "model": .string(r.model.id),
            "max_tokens": .number(Double(r.maxTokens)),
            "stream": true,
            "system": .array(system),
            "thinking": ["type": "adaptive", "block_binding": ["prefix_mismatch_behavior": "drop_block"]],
            "output_config": ["effort": .string(r.model.effort)],
            "messages": .array(messages),
        ]
        if !r.tools.isEmpty {
            body["tools"] = .array(r.tools.map { tool in
                guard case .object(var t) = tool else { return tool }
                t["eager_input_streaming"] = true
                return .object(t)
            })
        }
        // A declined answer is retried on the model Anthropic recommends.
        if r.model.serverFallback { body["fallbacks"] = "default" }
        return .object(body)
    }

    /// A message as the API takes it. A system note goes as plain text.
    static func wire(_ m: ChatMessage) -> JSONValue {
        m.role == "system" ? ["role": "system", "content": .string(m.text)] : ["role": .string(m.role), "content": .array(m.content)]
    }

    static func cached(_ block: JSONValue) -> JSONValue {
        guard case .object(var b) = block else { return block }
        b["cache_control"] = ["type": "ephemeral"]
        return .object(b)
    }
}

/// Rebuilds the answer's content blocks from the Messages API's server-sent events: text, reasoning with its signature,
/// tool requests, and the marker a fallback model leaves. Usage, the answering model, the stop reason and stream errors
/// are gathered by `StreamCollector`, as for statement reading.
struct BlockCollector {
    struct Partial {
        var block: [String: JSONValue]
        var text = ""
        var thinking = ""
        var signature = ""
        var json = ""
        var citations: [JSONValue] = []
    }

    var base = StreamCollector()
    var partials: [Int: Partial] = [:]
    var order: [Int] = []

    /// Takes one line of the stream. Returns new answer words to show, if the line carried some.
    mutating func take(_ line: String) throws -> String? {
        try base.take(line)
        guard line.hasPrefix("data:"), let event = JSONValue.parse(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)),
              let index = event["index"]?.double.map(Int.init) else { return nil }
        switch event["type"]?.string {
        case "content_block_start":
            guard case .object(let block)? = event["content_block"] else { return nil }
            if partials[index] == nil { order.append(index) }
            partials[index] = Partial(block: block, text: block["text"]?.string ?? "", thinking: block["thinking"]?.string ?? "",
                                      signature: block["signature"]?.string ?? "")
        case "content_block_delta":
            guard var p = partials[index], let delta = event["delta"] else { return nil }
            var words: String?
            switch delta["type"]?.string {
            case "text_delta": if let t = delta["text"]?.string { p.text += t; words = t }
            case "thinking_delta": p.thinking += delta["thinking"]?.string ?? ""
            case "signature_delta": p.signature += delta["signature"]?.string ?? ""
            case "input_json_delta": p.json += delta["partial_json"]?.string ?? ""
            case "citations_delta": if let c = delta["citation"] { p.citations.append(c) }
            default: break
            }
            partials[index] = p
            return words
        default:
            break
        }
        return nil
    }

    /// The finished blocks, in the form they are saved and sent back, and the tool requests whose input is broken.
    func blocks() -> (content: [JSONValue], broken: Set<String>) {
        var out: [JSONValue] = []
        var broken = Set<String>()
        for index in order {
            guard let p = partials[index] else { continue }
            var b = p.block
            switch b["type"]?.string {
            case "text":
                if !p.citations.isEmpty { b["citations"] = .array((b["citations"]?.array ?? []) + p.citations) }
                // An empty text block can't be sent back, so it isn't kept.
                if p.text.isEmpty && p.citations.isEmpty { continue }
                b["text"] = .string(p.text)
            case "thinking":
                b["thinking"] = .string(p.thinking)
                b["signature"] = .string(p.signature)
            case "tool_use":
                if !p.json.isEmpty {
                    if case .object? = JSONValue.parse(p.json) { b["input"] = JSONValue.parse(p.json) } else {
                        b["input"] = [:]
                        if let id = b["id"]?.string { broken.insert(id) }
                    }
                } else if b["input"]?.object == nil {
                    b["input"] = [:]
                }
            default:
                break   // redacted reasoning and the fallback marker go back as they came
            }
            out.append(.object(b))
        }
        return (Self.echoForm(out), broken)
    }

    /// After a fallback model takes over partway through an answer, only the text and the fallback marker are kept from
    /// before the switch: the reasoning and tool requests of the model that stopped are left out, as Anthropic asks, and
    /// the marker stays exactly where it appeared.
    static func echoForm(_ blocks: [JSONValue]) -> [JSONValue] {
        guard let last = blocks.lastIndex(where: { $0["type"]?.string == "fallback" }) else { return blocks }
        let before = blocks[..<last].filter { ["text", "fallback"].contains($0["type"]?.string ?? "") }
        return Array(before) + blocks[last...]
    }

    func reply(chosen: String) -> AssistantReply {
        let answer = base.answer
        let (content, broken) = blocks()
        return AssistantReply(content: content, stopReason: answer.stopReason, model: answer.served,
                              attempts: answer.attempts(chosen: chosen), brokenInputs: broken)
    }
}
