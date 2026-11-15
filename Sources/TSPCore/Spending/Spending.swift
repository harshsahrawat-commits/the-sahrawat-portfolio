import Foundation

/// The spending guards on the assistant's Claude key (the AI agent build plan, section 7; build step 6).
///
/// Harsh chose not to fix a monthly ceiling yet (2026-11-15), so it starts as a low guard of $15 a month that he can
/// change in Settings. At three quarters of it a "Needs you" card says what is used and what is left; when it is
/// reached the assistant pauses until he allows $10 more this month or raises the guard. A one-day guard of $3, past
/// even heavy use, pauses it for the rest of the day, to catch a fault such as a loop long before it costs much.
///
/// Both guards count what the assistant's calls cost (questions, "Think harder", chat titles, memory checks, and later
/// the daily run), from `ai_costs`. Statement reading has its own weekly plan: the meter shows it beside them, but it
/// never pauses the assistant, and the guards never stop a statement being read. The $90 limit on the workspace in
/// Anthropic's Console stays as the final backstop.
public struct Spending: Sendable {
    public static let startingMonthly = 15.0
    public static let dayLimit = 3.0
    /// What one press of "Allow $10 more this month" adds.
    public static let extraStep = 10.0
    public static let warnShare = 0.75
    /// The monthly guard Harsh may set in Settings, in whole dollars.
    public static let monthlyRange = 1.0...1000.0

    /// The kinds of call that count as the daily run (build step 8) and as "Think harder"; everything else the
    /// assistant spends counts with questions, news look-ups from the Ask panel ("research") included.
    static let dailyRun: Set<String> = ["news_sort", "brief"]

    let db: SQLRunner
    let now: @Sendable () -> Date
    let calendar: Calendar

    public init(db: SQLRunner, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.db = db
        self.now = now
        self.calendar = calendar
    }

    /// What has been spent, and where the guards stand.
    public struct Meter: Sendable, Equatable {
        /// This month, as YYYY-MM, on the Mac's own calendar.
        public var month: String
        /// The assistant's spend this month and today, in US dollars: everything it spends, so a fault in a background
        /// run is caught by the day guard too.
        public var spent: Double
        public var today: Double
        public var questions: Double
        public var thinkHarder: Double
        public var dailyRuns: Double
        /// Statement and email reading this month, shown beside the assistant's spend. A read is counted in the month it
        /// last finished, or the month the file was added when it never finished (a failed or waiting read is paid too).
        public var reading: Double
        /// The guard Harsh set, and what he allowed on top this month.
        public var monthly: Double
        public var extra: Double
        /// Harsh pressed "Carry on today" today.
        public var carryOnToday: Bool
        /// Each press of "Allow $10 more this month" and "Carry on today", newest first.
        public var log: [LogEntry]

        public var limit: Double { monthly + extra }
        public var left: Double { max(limit - spent, 0) }
        public var monthReached: Bool { spent >= limit }
        public var dayReached: Bool { !carryOnToday && today >= Spending.dayLimit }
        public var nearLimit: Bool { !monthReached && spent >= limit * Spending.warnShare }
        public var paused: Bool { monthReached || dayReached }
    }

    public struct LogEntry: Codable, Sendable, Equatable {
        /// When it was pressed, as the Mac's local date and time, "2026-11-16 09:30".
        public var at: String
        /// "more" for "Allow $10 more this month", "day" for "Carry on today", "monthly" for a new guard.
        public var what: String
        public var dollars: Double?
    }

    /// Why a request was stopped. It reads as the plain reason, so the Ask tab shows it as it is.
    public enum Paused: Error, LocalizedError, Equatable {
        case month(spent: Double, limit: Double)
        case day(spent: Double)

        public var errorDescription: String? {
            switch self {
            case .month(let spent, let limit):
                return "The assistant is paused for this month: it has cost \(Money.dollars(spent)) of the \(Money.dollars(limit, cents: false)) allowed. Press \"Allow $10 more this month\" in Needs you, or change the limit in Settings."
            case .day(let spent):
                return "The assistant is paused for today: it has cost \(Money.dollars(spent)) today, past the \(Money.dollars(Spending.dayLimit, cents: false)) a day guard, which is there to catch a fault. Press \"Carry on today\" in Needs you to go on."
            }
        }
    }

    // MARK: Reading the meter

    public func meter() async throws -> Meter {
        let moment = now()
        let month = Self.monthKey(moment, calendar)
        let monthStart = calendar.dateInterval(of: .month, for: moment)!.start
        let dayStart = calendar.startOfDay(for: moment)
        struct Row: Decodable { let purpose: String; let month: Double; let today: Double }
        let rows = try await db.rows(Row.self, """
        select purpose, coalesce(sum(dollars), 0)::float8 as month,
               coalesce(sum(dollars) filter (where at >= $2::timestamptz), 0)::float8 as today
        from ai_costs where at >= $1::timestamptz group by purpose
        """, [.text(Self.stamp(monthStart)), .text(Self.stamp(dayStart))])
        let reading = try await db.scalarDouble("""
        select coalesce(sum(read_cost), 0)::float8 from documents where coalesce(read_at, added_at) >= $1::timestamptz
        """, [.text(Self.stamp(monthStart))]) ?? 0
        let monthly = try await setting("spending.monthly").flatMap(Double.init).flatMap { Self.monthlyRange.contains($0) ? $0.rounded(.down) : nil } ?? Self.startingMonthly
        let extra = try await setting("spending.extra.\(month)").flatMap(Double.init).map { max($0, 0) } ?? 0
        let carryOn = try await setting("spending.carry_on") == Self.dayKey(moment, calendar)
        let log = try await setting("spending.log").flatMap { try? JSONDecoder().decode([LogEntry].self, from: Data($0.utf8)) } ?? []
        func sum(_ keep: (String) -> Bool) -> Double { rows.filter { keep($0.purpose) }.reduce(0) { $0 + $1.month } }
        return Meter(month: month, spent: sum { _ in true }, today: rows.reduce(0) { $0 + $1.today },
                     questions: sum { $0 != "think_harder" && !Self.dailyRun.contains($0) }, thinkHarder: sum { $0 == "think_harder" },
                     dailyRuns: sum { Self.dailyRun.contains($0) }, reading: reading, monthly: monthly, extra: extra,
                     carryOnToday: carryOn, log: log)
    }

    /// Runs before every request the assistant makes: throws `Paused` when a guard has been reached.
    public func check() async throws {
        let m = try await meter()
        if m.monthReached { throw Paused.month(spent: m.spent, limit: m.limit) }
        if m.dayReached { throw Paused.day(spent: m.today) }
    }

    /// The guard as the assistant's `beforeEachRequest` (and the memory check's `guardCheck`) take it.
    public static func guardCheck(_ db: SQLRunner) -> @Sendable () async throws -> Void {
        { try await Spending(db: db).check() }
    }

    // MARK: Harsh's choices

    /// A new monthly guard, set in Settings. Logged.
    public func setMonthly(_ dollars: Double) async throws {
        // Whole dollars, so every card and the meter show the limit exactly as it pauses.
        guard Self.monthlyRange.contains(dollars), dollars == dollars.rounded() else { throw SpendingError.badLimit }
        try await set("spending.monthly", String(dollars))
        try await log("monthly", dollars)
    }

    /// "Allow $10 more this month": raises this month's guard by $10. Each press is logged.
    public func allowMore() async throws {
        let month = Self.monthKey(now(), calendar)
        // Added inside the database in one step, so two quick presses both count.
        try await db.execute("""
        insert into meta(key, value) values ($1, $2) on conflict (key)
        do update set value = (greatest(coalesce(nullif(meta.value, '')::numeric, 0), 0) + $3)::text
        """, [.text("setting.spending.extra.\(month)"), .text(String(Self.extraStep)), .double(Self.extraStep)])
        try await log("more", Self.extraStep)
    }

    /// "Carry on today": lifts the one-day guard until midnight. Logged.
    public func carryOnToday() async throws {
        try await set("spending.carry_on", Self.dayKey(now(), calendar))
        try await log("day", nil)
    }

    public enum SpendingError: Error, LocalizedError {
        case badLimit
        public var errorDescription: String? { "The monthly limit must be whole dollars, from $1 to $1,000." }
    }

    // MARK: Helpers

    func setting(_ key: String) async throws -> String? {
        try await db.scalarText("select value from meta where key = $1", [.text("setting." + key)])
    }

    func set(_ key: String, _ value: String) async throws {
        try await db.execute("insert into meta(key, value) values ($1, $2) on conflict (key) do update set value = excluded.value",
                             [.text("setting." + key), .text(value)])
    }

    /// Adds a press to the log, newest first, in one step inside the database: two quick presses are both kept, and a
    /// log that can't be read stops the press with an error rather than being written over.
    func log(_ what: String, _ dollars: Double?) async throws {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        let entry = String(decoding: try JSONEncoder().encode(LogEntry(at: f.string(from: now()), what: what, dollars: dollars)), as: UTF8.self)
        try await db.execute("""
        insert into meta(key, value) values ($1, $2) on conflict (key)
        do update set value = ($2::jsonb || coalesce(nullif(meta.value, '')::jsonb, '[]'::jsonb))::text
        """, [.text("setting.spending.log"), .text("[\(entry)]")])
    }

    static func monthKey(_ d: Date, _ c: Calendar) -> String {
        let p = c.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", p.year ?? 0, p.month ?? 0)
    }

    static func dayKey(_ d: Date, _ c: Calendar) -> String {
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }
}
