import Foundation

/// Memory never holds a money amount: amounts live in the app's own records, which keep their history and undo.
/// Years (2031), ages ("Mother is 62"), counts ("2 years", "3 people") and dates ("15 March") are fine.
public enum AmountGuard {
    private static let patterns: [NSRegularExpression] = [
        // A currency sign or word right before a number: ₹500, Rs. 500, INR 5000, $20, USD 20, rupees 300.
        #"(?:₹|\$|\b(?:rs\.?|inr|usd|rupees?|dollars?))\s*\d"#,
        // ...or right after one: 500₹, 500 Rs, 5000 INR, 20$, 20 USD, 300 rupees, and the Indian "5000/-".
        #"\d\s*(?:₹|\$|/-|(?:rs|inr|usd|rupees?|dollars?)\b)"#,
        // A number with an amount word: 5 lakh, 2 lacs, 3 crore, 2.5 cr, 50k, 10 L, 4 thousand, 1 million, 2 billion.
        #"\d\s*(?:lakhs?|lacs?|crores?|cr|k|l|thousands?|millions?|billions?)\b"#,
        // Digits grouped in thousands, Indian or Western: 1,00,000 or 100,000 (and 1,000).
        #"(?<![\d.,])\d{1,3}(?:,\d{2})*(?:,\d{3})+(?!\d)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func holdsAmount(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }
}
