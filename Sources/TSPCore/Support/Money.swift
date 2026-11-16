import Foundation

/// Indian number formatting: ₹2,48,62,400 and short forms ₹1.84 L, ₹2.81 Cr.
public enum Money {
    /// Groups digits the Indian way: last three, then pairs.
    public static func groupIndian(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        let last3 = String(digits.suffix(3))
        var rest = String(digits.dropLast(3))
        var parts: [String] = []
        while rest.count > 2 {
            parts.insert(String(rest.suffix(2)), at: 0)
            rest = String(rest.dropLast(2))
        }
        if !rest.isEmpty { parts.insert(rest, at: 0) }
        return parts.joined(separator: ",") + "," + last3
    }

    /// Past this a figure can't be a whole number in the app (a 64-bit whole number ends near 9.2 × 10^18), so it is
    /// written out instead. No real amount comes near it; a misread or mistyped one can.
    static let wholeLimit = 1e15

    /// A figure as a whole number for showing: rounded, and held within ±10^15, so an absurd figure never stops the app.
    public static func whole(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value.rounded(), -wholeLimit), wholeLimit))
    }

    /// An owner's share as it is typed: up to four decimals, with no trailing zeros ("50", "12.5", "33.3333"), never
    /// rounded to a whole number, so a share saved again unchanged stays exactly as it was. Labels pass `digits: 2`.
    public static func shareText(_ value: Double, digits: Int = 4) -> String {
        guard value.isFinite else { return "" }
        var s = String(format: "%.\(max(0, min(digits, 6)))f", value)
        guard s.contains(".") else { return s == "-0" ? "0" : s }
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    /// Full rupee amount, rounded to whole rupees: ₹2,48,62,400. Negative values get a leading minus.
    public static func full(_ value: Double, symbol: String = "₹", paise: Bool = false) -> String {
        guard value.isFinite else { return "\(symbol)0" }
        let negative = value < 0
        let absValue = abs(value)
        var text: String
        if absValue >= wholeLimit {
            // Written out digit by digit rather than turned into a whole number, which would stop the app.
            text = groupIndian(String(format: "%.0f", absValue))
        } else if paise {
            let whole = Int64(absValue)
            let fraction = Int64(((absValue - Double(whole)) * 100).rounded())
            let carry = fraction == 100
            text = groupIndian(String(carry ? whole + 1 : whole)) + "." + String(format: "%02lld", carry ? 0 : fraction)
        } else {
            text = groupIndian(String(Int64(absValue.rounded())))
        }
        return (negative ? "-" : "") + symbol + text
    }

    /// Short form: ₹1.84 L, ₹2.81 Cr, ₹73,550 below one lakh.
    public static func short(_ value: Double, symbol: String = "₹") -> String {
        guard value.isFinite else { return "\(symbol)0" }
        let negative = value < 0
        let a = abs(value)
        let sign = negative ? "-" : ""
        if a >= 1_00_00_000 {
            return sign + symbol + trim(a / 1_00_00_000) + " Cr"
        } else if a >= 1_00_000 {
            return sign + symbol + trim(a / 1_00_000) + " L"
        } else {
            return sign + full(a, symbol: symbol)
        }
    }

    /// US dollars with western grouping: "$1,234.50", or "$1,235" with `cents: false` for totals and bars.
    public static func dollars(_ value: Double, cents: Bool = true) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = cents ? 2 : 0
        f.maximumFractionDigits = cents ? 2 : 0
        f.roundingMode = .halfUp
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.decimalSeparator = "."
        return (value < 0 ? "-$" : "$") + (f.string(from: NSNumber(value: abs(value))) ?? (cents ? "0.00" : "0"))
    }

    public static func units(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 3
        f.groupingSeparator = ","
        f.decimalSeparator = "."
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    public static func percent(_ value: Double, digits: Int = 1) -> String {
        guard value.isFinite else { return "0%" }
        return String(format: "%.\(digits)f%%", value)
    }

    private static func trim(_ v: Double) -> String {
        let s = String(format: "%.2f", v)
        if s.hasSuffix(".00") { return String(s.dropLast(3)) }
        if s.hasSuffix("0") { return String(s.dropLast(1)) }
        return s
    }

    /// Parses Indian or western formatted amounts such as "1,23,456.78", "₹ 2,000", "(1,200.00)", "1,200.00 Dr".
    public static func parse(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        let upper = s.uppercased()
        if upper.hasSuffix("DR") { negative = true; s = String(s.dropLast(2)) }
        if upper.hasSuffix("CR") { s = String(s.dropLast(2)) }
        s = s.replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: "INR", with: "")
            .replacingOccurrences(of: "Rs.", with: "")
            .replacingOccurrences(of: "Rs", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
        if s.hasPrefix("-") { negative = true; s.removeFirst() }
        guard let v = Double(s) else { return nil }
        return negative ? -v : v
    }
}
