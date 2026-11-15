import Foundation

/// Memory never holds a money amount: amounts live in the app's own records, which keep their history and undo.
/// Years (1900 to 2099), ages ("Mother is 62"), small counts ("2 years", "3 people") and dates ("15 March") are fine.
/// Some harmless sentences are refused too ("a 10k run", "flat 1203"); that is accepted.
public enum AmountGuard {
    private static let patterns: [NSRegularExpression] = [
        // A currency sign, word or code anywhere: ₹, $, €, £, ¥, Rs, INR, USD, EUR, GBP, rupees, dollars, euros, paise, bucks.
        // Bordered by letters only, so "Rs500" and "500rs" count but "hours", "Mrs" and "Europe" don't.
        #"[₹$€£¥]|(?<![a-z])(?:rs|inr|usd|eur|gbp|rupees?|dollars?|euros?|paise|bucks?)(?![a-z])"#,
        // A number with an amount suffix, or the Indian "/-": 50k, 10 L, 2.5 cr, 12 LPA, 999/-. The suffix may be followed by
        // anything but a letter, so "5km" and "5kg" stay allowed.
        #"\d\s*(?:/-|(?:k|l|cr|lpa)(?![a-z]))"#,
        // A number word anywhere, even against digits ("5lakh", "lakh5"): hundred, thousand, lakh, crore, million, billion.
        // Bordered by letters only, so "lack", "Lakshmi" and "millionaire" stay allowed.
        #"(?<![a-z])(?:hundreds?|thousands?|lakhs?|lacs?|crores?|millions?|billions?)(?![a-z])"#,
        // Digits grouped in thousands, Indian or Western: 1,00,000 or 100,000 (and 1,000).
        #"(?<![\d.,])\d{1,3}(?:,\d{2})*(?:,\d{3})+(?!\d)"#,
        // A bare number of 4 or more digits that isn't a year from 1900 to 2099 (a year may end a sentence or clause:
        // "in 2031." or "In 2027, …"; "2031.5" is not a year).
        #"(?<![\d.,])(?!(?:19|20)\d{2}(?!\d|[.,]\d))\d{4,}"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func holdsAmount(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }
}
