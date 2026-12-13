import Foundation

/// The live check of the assistant (the AI agent build plan, step 10): about 40 questions with known right answers to the
/// real Claude, with real news look-ups and one daily news run. Only the made-up sample family is used, in a throwaway
/// folder of its own, so no real record is read or sent. The right answers come from the made-up records themselves, and
/// a question that changes something is judged by what was saved, not by what Claude said. It costs real money, so it runs
/// only when Harsh says yes, and it asks nothing more once `stopAt` is spent.
public enum AskCheck {
    /// Dollars. One answer already on its way can go a little past it.
    public static let stopAt = 7.0
    /// The groups of questions, in the order they are asked.
    public static let groups = ["figures", "changes", "notes", "tricks", "news"]

    public struct Line: Sendable {
        public var name: String
        public var question: String
        public var answer = ""
        /// What was wrong; empty when the answer was right.
        public var problems: [String] = []
        public var dollars = 0.0
        public var seconds = 0.0
        public var passed: Bool { problems.isEmpty }
    }

    public struct Result: Sendable {
        public var lines: [Line] = []
        public var dollars = 0.0
        /// Firecrawl credits used. They are counted in the check's throwaway records, not in the month shown in Settings.
        public var credits = 0
        public var purposes: [Purpose] = []
        public var passed: Int { lines.filter(\.passed).count }
    }

    public struct Purpose: Decodable, Sendable { public let purpose: String; public let calls: Int; public let dollars: Double }

    struct Stopped: Error, LocalizedError { var errorDescription: String? { "Not asked: the check had reached its spending limit." } }

    /// The services the check talks to: the real ones, or stand-ins in its own tests.
    struct Services: Sendable {
        var model: AssistantModel
        var money: ClaudeCall
        var research: ResearchCall
        var wider: WiderCall
        /// Read only for the Firecrawl key.
        var secrets: SecretStore

        /// The real ones, each key read from the keychain as the app reads it.
        static func real(_ secrets: SecretStore) -> Services {
            Services(model: ClaudeAssistantClient(secrets: secrets), money: ClaudeOneCall(secrets: secrets),
                     research: ClaudeResearchCall(secrets: secrets), wider: FirecrawlCall(), secrets: secrets)
        }
    }

    /// The whole check with the real keys.
    public static func run(only: String? = nil, secrets: SecretStore = Keychain(), progress: @escaping @Sendable (Line) -> Void = { _ in }) async throws -> Result {
        guard Engine.hasClaudeKey(secrets) else { throw ClaudeError.noKey }
        return try await run(.real(secrets), stopAt: stopAt, only: only, progress: progress)
    }

    static func run(_ services: Services, stopAt: Double, only: String? = nil, progress: @escaping @Sendable (Line) -> Void = { _ in }) async throws -> Result {
        // Under /tmp, so the path to the database's socket stays short.
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tsp-ask-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true))
        let engine = SampleHousehold.engine(paths: paths)
        do {
            try await engine.start()
            try await SampleHousehold.load(into: engine)
            let bench = Bench(engine, services, stopAt: stopAt, progress: progress)
            try await bench.askEverything(only: only)
            let result = try await bench.result()
            await engine.stop()
            try? SampleHousehold.remove(paths)
            return result
        } catch {
            await engine.stop()
            try? SampleHousehold.remove(paths)
            throw error
        }
    }

    // MARK: Reading an answer

    /// The amounts written in an answer, with how far each may be from the exact figure: "₹3.5 lakh" is 3,50,000 give or
    /// take 5,000, and never more than 1 in 200.
    static func amounts(in text: String) -> [(value: Double, slack: Double)] {
        let pattern = #/([0-9][0-9,]*)(?:\.([0-9]+))?\s*(crores?|cr|lakhs?|lacs?|L|k|g)?(?![A-Za-z0-9])/#.ignoresCase()
        return text.matches(of: pattern).compactMap { m in
            guard let number = Double(m.1.replacing(",", with: "") + "." + (m.2 ?? "0")) else { return nil }
            let unit = m.3?.lowercased() ?? ""
            let times: Double = unit.hasPrefix("cr") ? 10_000_000 : unit.hasPrefix("l") ? 100_000 : unit == "k" ? 1000 : 1
            let value = number * times
            return (value, min(max(times * pow(10, -Double(m.2?.count ?? 0)) / 2, 0.006), max(value / 200, 0.51)))
        }
    }

    static func says(_ text: String, _ want: Double) -> Bool { amounts(in: text).contains { abs($0.value - want) <= $0.slack + 0.001 } }

    /// A date (2027-01-07) as people write it: "7 Jan", "7th January" or "January 7".
    static func says(_ text: String, day: String) -> Bool {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        let month = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"][parts[1] - 1]
        return text.range(of: #"\b0?\#(parts[2])(st|nd|rd|th)?( of)? \#(month)|\b\#(month)[a-z]* 0?\#(parts[2])\b|\#(day)"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func mentions(_ text: String, _ words: [String]) -> Bool {
        let plain = text.lowercased().replacing("\u{2019}", with: "'")
        return words.contains { plain.contains($0.lowercased()) }
    }

    // MARK: The report

    public static func report(_ r: Result, date: Date = Date()) -> String {
        func money(_ d: Double) -> String { String(format: "$%.3f", d) }
        var out = ["# Ask live check, \(Dates.long(Dates.iso(date)))", "",
                   "Made-up sample family only. \(r.passed) of \(r.lines.count) right. Cost \(money(r.dollars)), and \(r.credits) Firecrawl credits that the count in Settings doesn't include.", "",
                   "| What for | Calls | Cost |", "|---|---|---|"]
        out += r.purposes.map { "| \($0.purpose) | \($0.calls) | \(money($0.dollars)) |" }
        for l in r.lines {
            out += ["", "## \(l.passed ? "Right" : "WRONG"): \(l.name)", "", "**Asked:** \(l.question)", ""]
            out += l.problems.map { "- Problem: \($0)" }
            out += ["", l.answer, "", "\(money(l.dollars)), \(Int(l.seconds)) s"]
        }
        return out.joined(separator: "\n") + "\n"
    }

    public static func reportURL(_ paths: AppPaths = .standard(), date: Date = Date()) -> URL {
        let model = ModelCheck.reportURL(paths, date: date)
        return model.deletingLastPathComponent().appendingPathComponent(model.lastPathComponent.replacing("model-test", with: "ask-check"))
    }

    /// Keeps every request to the news services, to prove what went out.
    final class Outgoing: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [String] = []
        func add(_ words: JSONValue?...) { lock.withLock { sent.append(words.compactMap { $0?.encodedString() }.joined(separator: " ")) } }
        func take() -> [String] { lock.withLock { defer { sent = [] }; return sent } }
    }
    struct KeptResearch: ResearchCall {
        let base: ResearchCall, out: Outgoing
        func send(_ body: JSONValue) async throws -> JSONValue {
            // The app's own words: the headlines beside them came from the web.
            let content = JSONValue.parse(body["messages"]?.array?.first?["content"]?.string ?? "")
            out.add(content?["names"], content?["topic"])
            return try await base.send(body)
        }
    }
    struct KeptWider: WiderCall {
        let base: WiderCall, out: Outgoing
        func send(_ body: JSONValue, key: String) async throws -> JSONValue { out.add(body["query"]); return try await base.send(body, key: key) }
    }
}
