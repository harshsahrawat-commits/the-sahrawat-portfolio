import Foundation

/// Dates are stored as ISO "yyyy-MM-dd" strings in India time.
public enum Dates {
    public static let india = TimeZone(identifier: "Asia/Kolkata")!

    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = india
        return c
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = india
        f.dateFormat = format
        return f
    }

    public static func iso(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
    public static func today() -> String { iso(Date()) }

    public static func parseISO(_ s: String?) -> Date? {
        guard let s, s.count >= 10 else { return nil }
        return formatter("yyyy-MM-dd").date(from: String(s.prefix(10)))
    }

    /// The full date with its weekday: "Sunday 15 November 2026".
    public static func long(_ iso: String) -> String {
        parseISO(iso).map { formatter("EEEE d MMMM yyyy").string(from: $0) } ?? iso
    }

    /// Friendly short date: "10 Nov" in the same year as `today`, "10 Nov 2025" otherwise. Code that is given the day it
    /// works on passes it, so its words don't depend on the computer's clock.
    public static func short(_ iso: String?, today: String = Dates.today()) -> String {
        guard let d = parseISO(iso) else { return "—" }
        let sameYear = parseISO(today).map { calendar.component(.year, from: $0) } == calendar.component(.year, from: d)
        return formatter(sameYear ? "d MMM" : "d MMM yyyy").string(from: d)
    }

    public static func dayLabel(_ date: Date = Date()) -> String { formatter("EEE d MMM").string(from: date) }
    public static func monthLabel(_ iso: String) -> String {
        guard let d = parseISO(iso.count == 7 ? iso + "-01" : iso) else { return iso }
        return formatter("MMM").string(from: d)
    }
    public static func monthYearLabel(_ iso: String) -> String {
        guard let d = parseISO(iso.count == 7 ? iso + "-01" : iso) else { return iso }
        return formatter("MMM yyyy").string(from: d)
    }

    /// "2026-11" for a date.
    public static func monthKey(_ date: Date) -> String { formatter("yyyy-MM").string(from: date) }

    /// The last `count` month keys, oldest first, ending with the current month.
    public static func recentMonths(_ count: Int, endingAt end: Date = Date()) -> [String] {
        (0..<count).reversed().compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: end).map(monthKey)
        }
    }

    public static func addDays(_ iso: String, _ days: Int) -> String? {
        guard let d = parseISO(iso), let r = calendar.date(byAdding: .day, value: days, to: d) else { return nil }
        return Dates.iso(r)
    }

    public static func daysBetween(_ a: String, _ b: String) -> Int? {
        guard let da = parseISO(a), let db = parseISO(b) else { return nil }
        return calendar.dateComponents([.day], from: da, to: db).day
    }

    /// Parses common statement date shapes into ISO.
    public static func normalize(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 10, parseISO(s) != nil, s.dropFirst(4).first == "-" { return String(s.prefix(10)) }
        let formats = ["dd/MM/yyyy", "dd-MM-yyyy", "dd.MM.yyyy", "dd-MMM-yyyy", "dd MMM yyyy", "d MMM yyyy",
                       "dd/MM/yy", "dd-MM-yy", "dd-MMM-yy", "dd MMM yy", "MMM dd, yyyy", "yyyy/MM/dd", "d-MMM-yyyy", "d/M/yyyy"]
        for f in formats {
            let fm = formatter(f)
            fm.isLenient = false
            if let d = fm.date(from: s) { return iso(d) }
        }
        return nil
    }

    /// IMAP SEARCH date: "10-Nov-2026".
    public static func imap(_ date: Date) -> String { formatter("dd-MMM-yyyy").string(from: date) }
    /// Gmail search date: "2026/11/10".
    public static func gmail(_ date: Date) -> String { formatter("yyyy/MM/dd").string(from: date) }

    /// Indian financial year label for a date, e.g. "2026-27".
    public static func financialYear(_ date: Date = Date()) -> (start: String, end: String) {
        let c = calendar
        let y = c.component(.year, from: date)
        let m = c.component(.month, from: date)
        let startYear = m >= 4 ? y : y - 1
        return (String(format: "%04d-04-01", startYear), String(format: "%04d-03-31", startYear + 1))
    }
}
