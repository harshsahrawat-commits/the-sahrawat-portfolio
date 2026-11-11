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
        // More banks, so look-alike names ("Bank of Baroda" and "Bank of India") are told apart by their full names.
        .init(name: "Punjab National Bank", keywords: ["punjab national bank"], domains: ["pnb.co.in", "pnbindia.in", "pnb.bank.in"]),
        .init(name: "Punjab & Sind Bank", keywords: ["punjab & sind bank", "punjab and sind bank"], domains: ["psbindia.com"]),
        .init(name: "Bank of Baroda", keywords: ["bank of baroda"], domains: ["bankofbaroda.in", "bankofbaroda.co.in", "bankofbaroda.bank.in"]),
        .init(name: "Bank of India", keywords: ["bank of india"], domains: ["bankofindia.co.in", "boi.bank.in"]),
        .init(name: "Union Bank of India", keywords: ["union bank of india"], domains: ["unionbankofindia.co.in", "unionbankofindia.bank.in"]),
        .init(name: "Central Bank of India", keywords: ["central bank of india"], domains: ["centralbankofindia.co.in"]),
        .init(name: "Indian Bank", keywords: ["indian bank"], domains: ["indianbank.in", "indianbank.co.in", "indianbank.bank.in"]),
        .init(name: "Indian Overseas Bank", keywords: ["indian overseas bank"], domains: ["iob.in", "iob.bank.in"]),
        .init(name: "UCO Bank", keywords: ["uco bank"], domains: ["ucobank.com"]),
        .init(name: "Bank of Maharashtra", keywords: ["bank of maharashtra"], domains: ["bankofmaharashtra.in"]),
        .init(name: "IDBI Bank", keywords: ["idbi bank"], domains: ["idbibank.in", "idbi.co.in"]),
        .init(name: "IndusInd Bank", keywords: ["indusind bank"], domains: ["indusind.com"]),
        .init(name: "Yes Bank", keywords: ["yes bank"], domains: ["yesbank.in"]),
        .init(name: "IDFC First Bank", keywords: ["idfc first bank", "idfc bank"], domains: ["idfcfirstbank.com"]),
        .init(name: "Federal Bank", keywords: ["federal bank"], domains: ["federalbank.co.in"]),
        .init(name: "South Indian Bank", keywords: ["south indian bank"], domains: ["southindianbank.com", "sib.bank.in"]),
        .init(name: "RBL Bank", keywords: ["rbl bank", "ratnakar bank"], domains: ["rblbank.com"]),
        .init(name: "Bandhan Bank", keywords: ["bandhan bank"], domains: ["bandhanbank.com"]),
        .init(name: "AU Small Finance Bank", keywords: ["au small finance bank"], domains: ["aubank.in"]),
        .init(name: "Karnataka Bank", keywords: ["karnataka bank"], domains: ["karnatakabank.com"]),
        .init(name: "Karur Vysya Bank", keywords: ["karur vysya bank"], domains: ["kvb.co.in"]),
        .init(name: "City Union Bank", keywords: ["city union bank"], domains: ["cityunionbank.com"]),
        .init(name: "DCB Bank", keywords: ["dcb bank"], domains: ["dcbbank.com"]),
        .init(name: "Jammu & Kashmir Bank", keywords: ["jammu & kashmir bank", "jammu and kashmir bank", "j&k bank"], domains: ["jkbank.com"]),
        .init(name: "Standard Chartered", keywords: ["standard chartered"], domains: ["sc.com"]),
        .init(name: "HSBC", keywords: ["hsbc"], domains: ["hsbc.co.in"]),
        .init(name: "DBS Bank", keywords: ["dbs bank"], domains: ["dbs.com"]),
        .init(name: "India Post Payments Bank", keywords: ["india post payments bank"], domains: ["ippbonline.com"]),
        // Brokers and their banks' broking arms, which must never be taken for the bank.
        .init(name: "ICICI Securities", keywords: ["icici securities", "icicidirect", "icici direct"], domains: ["icicisecurities.com", "icicidirect.com"]),
        .init(name: "HDFC Securities", keywords: ["hdfc securities"], domains: ["hdfcsec.com"]),
        .init(name: "Axis Securities", keywords: ["axis securities", "axis direct"], domains: ["axisdirect.in"]),
        .init(name: "SBI Securities", keywords: ["sbi securities", "sbicap securities"], domains: ["sbisecurities.in"]),
        .init(name: "Upstox", keywords: ["upstox", "rksv securities"], domains: ["upstox.com"]),
        .init(name: "Angel One", keywords: ["angel one", "angel broking"], domains: ["angelone.in"]),
        .init(name: "Motilal Oswal", keywords: ["motilal oswal"], domains: ["motilaloswal.com"]),
        .init(name: "Sharekhan", keywords: ["sharekhan"], domains: ["sharekhan.com"]),
        .init(name: "5paisa", keywords: ["5paisa"], domains: ["5paisa.com"]),
        .init(name: "Paytm Money", keywords: ["paytm money"], domains: ["paytmmoney.com"]),
        .init(name: "INDmoney", keywords: ["indmoney"], domains: ["indmoney.com"]),
        // Insurers, so their premium notices and receipts are picked as money mail.
        .init(name: "HDFC Life", keywords: ["hdfc life"], domains: ["hdfclife.com"]),
        .init(name: "ICICI Prudential Life", keywords: ["icici prudential life"], domains: ["iciciprulife.com"]),
        .init(name: "SBI Life", keywords: ["sbi life"], domains: ["sbilife.co.in"]),
        .init(name: "Axis Max Life", keywords: ["max life insurance", "axis max life"], domains: ["maxlifeinsurance.com", "axismaxlife.com"]),
        .init(name: "Tata AIA Life", keywords: ["tata aia"], domains: ["tataaia.com"]),
        .init(name: "Star Health", keywords: ["star health"], domains: ["starhealth.in"]),
        .init(name: "HDFC ERGO", keywords: ["hdfc ergo"], domains: ["hdfcergo.com"]),
        .init(name: "Niva Bupa", keywords: ["niva bupa"], domains: ["nivabupa.com"]),
        .init(name: "Care Health", keywords: ["care health insurance"], domains: ["careinsurance.com"]),
        .init(name: "ICICI Lombard", keywords: ["icici lombard"], domains: ["icicilombard.com"]),
    ]

    /// The known name for an institution however a statement writes it: "State Bank of India" and "SBI" are both "SBI",
    /// "Zerodha Broking Limited" is "Zerodha". Nil if it isn't one of the known institutions.
    public static func canonical(_ name: String?) -> String? {
        guard let name else { return nil }
        let n = flat(name)
        guard !n.isEmpty else { return nil }
        if let exact = institutions.first(where: { flat($0.name) == n }) { return exact.name }
        return bestKeywordMatch(in: n)?.name
    }

    static func flat(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The institution whose words appear in the text, preferring the longest match, so "Central Bank of India" is not
    /// taken for "Bank of India" and "South Indian Bank" not for "Indian Bank".
    static func bestKeywordMatch(in flatText: String) -> Institution? {
        var best: (Institution, Int)?
        for inst in institutions {
            for k in inst.keywords {
                let fk = flat(k)
                if !fk.isEmpty, flatText.contains(fk), fk.count > (best?.1 ?? 0) { best = (inst, fk.count) }
            }
        }
        return best?.0
    }

    /// Words that suggest a fund house.
    static let fundHouseWords = ["mutual fund", "asset management", " amc", "amc ", "folio"]

    public static func guess(text: String, fileName: String = "") -> Guess {
        let t = (fileName + "\n" + text.prefix(6000)).lowercased()
        let institution = bestKeywordMatch(in: flat(t))?.name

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
