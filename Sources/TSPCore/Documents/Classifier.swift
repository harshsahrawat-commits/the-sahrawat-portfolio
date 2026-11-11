import Foundation

/// Guesses what a statement is and who sent it, on the Mac, from plain words in the text.
/// The guess only steers the reader; Claude confirms the type when it reads the file.
public enum Classifier {
    public struct Guess: Equatable, Sendable {
        public var docType: String
        public var institution: String?
    }

    /// Known senders: institution name, words that identify it, and email domains.
    public struct Institution: Sendable {
        public let name: String
        public let keywords: [String]
        public let domains: [String]
    }

    public static let institutions: [Institution] = [
        .init(name: "CDSL", keywords: ["central depository services", "cdsl", "consolidated account statement"], domains: ["cdslstatement.com", "cdslindia.com", "cdslindia.co.in"]),
        .init(name: "NSDL", keywords: ["national securities depository", "nsdl"], domains: ["nsdl.co.in", "nsdl.com"]),
        .init(name: "CAMS", keywords: ["computer age management services", "camsonline"], domains: ["camsonline.com"]),
        .init(name: "KFintech", keywords: ["kfin technologies", "kfintech"], domains: ["kfintech.com"]),
        .init(name: "SBI", keywords: ["state bank of india"], domains: ["sbi.co.in", "onlinesbi.com", "sbi.bank.in"]),
        .init(name: "HDFC Bank", keywords: ["hdfc bank"], domains: ["hdfcbank.net", "hdfcbank.com", "hdfcbank.bank.in"]),
        .init(name: "Canara Bank", keywords: ["canara bank"], domains: ["canarabank.com", "canarabank.in", "canarabank.bank.in"]),
        .init(name: "Kotak Mahindra Bank", keywords: ["kotak mahindra bank"], domains: ["kotak.com", "kotakbank.com", "kotak.bank.in"]),
        .init(name: "Kotak Securities", keywords: ["kotak securities", "kotak neo"], domains: ["kotaksecurities.com", "kotakneo.com", "nmail.kotakneo.com"]),
        .init(name: "Zerodha", keywords: ["zerodha"], domains: ["zerodha.com", "zerodha.net"]),
        .init(name: "Groww", keywords: ["groww", "nextbillion technology"], domains: ["groww.in"]),
        .init(name: "1% Club", keywords: ["one centurion ventures", "1% club", "onepercentclub"], domains: ["onepercentclub.io"]),
        .init(name: "Paytm", keywords: ["paytm payments bank", "paytm"], domains: ["paytm.com", "paytmbank.com"]),
        .init(name: "ICICI Bank", keywords: ["icici bank"], domains: ["icicibank.com"]),
        .init(name: "Axis Bank", keywords: ["axis bank"], domains: ["axisbank.com"]),
        .init(name: "LIC", keywords: ["life insurance corporation"], domains: ["licindia.com", "licindia.in"]),
        .init(name: "Income Tax Department", keywords: ["income tax department", "annual information statement"], domains: ["incometax.gov.in"]),
        .init(name: "EPFO", keywords: ["employees' provident fund", "epfo"], domains: ["epfindia.gov.in"]),
        .init(name: "India Post", keywords: ["india post", "department of posts"], domains: ["indiapost.gov.in"]),
    ]

    /// Words that suggest a fund house.
    static let fundHouseWords = ["mutual fund", "asset management", " amc", "amc ", "folio"]

    public static func guess(text: String, fileName: String = "") -> Guess {
        let t = (fileName + "\n" + text.prefix(6000)).lowercased()
        let institution = institutions.first { inst in inst.keywords.contains { t.contains($0) } }?.name

        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }

        let type: String
        if has(["consolidated account statement", "ecas", "cas summary"]) && has(["cdsl", "nsdl", "depository"]) {
            type = "cas"
        } else if has(["contract note"]) {
            type = "contract_note"
        } else if has(["us stocks", "us stock", "nasdaq", "nyse", "alpaca", "drivewealth"]) && institution == "Groww" {
            type = "us_stocks"
        } else if has(["holding statement", "holdings statement", "demat holding", "transaction cum holding", "portfolio holdings"]) {
            type = "broker_holdings"
        } else if has(["fixed deposit", "term deposit", "fd advice", "deposit receipt"]) && !has(["statement of account"]) {
            type = "fd"
        } else if has(["public provident fund", "ppf account"]) {
            type = "ppf"
        } else if has(["policy schedule", "premium receipt", "sum assured", "policy number"]) {
            type = "insurance"
        } else if has(["loan account", "emi schedule", "loan statement", "outstanding principal"]) {
            type = "loan"
        } else if has(["units allotted", "allotment", "purchase confirmation", "transaction confirmation", "sip registration", "redemption"]) && has(fundHouseWords) {
            type = "fund_confirmation"
        } else if has(["statement of account", "account statement", "opening balance", "closing balance", "withdrawal", "deposit", "narration"]) {
            type = "bank_statement"
        } else if has(fundHouseWords) {
            type = "fund_confirmation"
        } else {
            type = "other"
        }
        return Guess(docType: type, institution: institution)
    }

    /// Institution for an email domain, if known.
    public static func institution(forEmail address: String) -> String? {
        let domain = address.lowercased().split(separator: "@").last.map(String.init) ?? ""
        return institutions.first { inst in inst.domains.contains { domain == $0 || domain.hasSuffix("." + $0) } }?.name
    }
}
