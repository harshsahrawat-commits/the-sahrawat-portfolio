import Foundation

/// Guesses what a statement is and who sent it, on the Mac, from plain words in the text.
/// The guess only steers the reader; Claude confirms the type when it reads the file.
public enum Classifier {
    public struct Guess: Equatable, Sendable {
        public var docType: String
        public var institution: String?
    }

    /// Known senders: institution name, words that identify it, email domains, and short names it goes by when written
    /// alone ("HDFC" for HDFC Bank). A short name only counts as the whole name, never inside a longer one ("HDFC Life").
    public struct Institution: Sendable {
        public let name: String
        public let keywords: [String]
        public let domains: [String]
        public let aliases: [String]
        public init(name: String, keywords: [String], domains: [String], aliases: [String] = []) {
            self.name = name; self.keywords = keywords; self.domains = domains; self.aliases = aliases
        }
    }

    public static let institutions: [Institution] = [
        .init(name: "CDSL", keywords: ["central depository services", "cdsl", "consolidated account statement"], domains: ["cdslstatement.com", "cdslindia.com", "cdslindia.co.in"]),
        .init(name: "NSDL", keywords: ["national securities depository", "nsdl"], domains: ["nsdl.co.in", "nsdl.com"]),
        .init(name: "CAMS", keywords: ["computer age management services", "camsonline"], domains: ["camsonline.com"]),
        .init(name: "KFintech", keywords: ["kfin technologies", "kfintech"], domains: ["kfintech.com"]),
        .init(name: "SBI", keywords: ["state bank of india"], domains: ["sbi.co.in", "onlinesbi.com", "sbi.bank.in"], aliases: ["state bank", "sbi bank"]),
        .init(name: "HDFC Bank", keywords: ["hdfc bank"], domains: ["hdfcbank.net", "hdfcbank.com", "hdfcbank.bank.in"], aliases: ["hdfc"]),
        .init(name: "Canara Bank", keywords: ["canara bank"], domains: ["canarabank.com", "canarabank.in", "canarabank.bank.in"], aliases: ["canara"]),
        .init(name: "Kotak Mahindra Bank", keywords: ["kotak mahindra bank"], domains: ["kotak.com", "kotakbank.com", "kotak.bank.in"], aliases: ["kotak", "kotak bank", "kotak mahindra"]),
        .init(name: "Kotak Securities", keywords: ["kotak securities", "kotak neo"], domains: ["kotaksecurities.com", "kotakneo.com", "nmail.kotakneo.com"]),
        .init(name: "Zerodha", keywords: ["zerodha"], domains: ["zerodha.com", "zerodha.net"]),
        .init(name: "Groww", keywords: ["groww", "nextbillion technology"], domains: ["groww.in"]),
        .init(name: "1% Club", keywords: ["one centurion ventures", "1% club", "onepercentclub"], domains: ["onepercentclub.io"]),
        .init(name: "Paytm", keywords: ["paytm payments bank", "paytm"], domains: ["paytm.com", "paytmbank.com"], aliases: ["paytm bank"]),
        .init(name: "ICICI Bank", keywords: ["icici bank"], domains: ["icicibank.com"], aliases: ["icici"]),
        .init(name: "Axis Bank", keywords: ["axis bank"], domains: ["axisbank.com"], aliases: ["axis"]),
        .init(name: "LIC", keywords: ["life insurance corporation"], domains: ["licindia.com", "licindia.in"], aliases: ["lic of india"]),
        .init(name: "Income Tax Department", keywords: ["income tax department", "annual information statement"], domains: ["incometax.gov.in"]),
        .init(name: "EPFO", keywords: ["employees' provident fund", "epfo"], domains: ["epfindia.gov.in"]),
        .init(name: "India Post", keywords: ["india post", "department of posts"], domains: ["indiapost.gov.in"]),
        // More banks, so look-alike names ("Bank of Baroda" and "Bank of India") are told apart by their full names.
        .init(name: "Punjab National Bank", keywords: ["punjab national bank"], domains: ["pnb.co.in", "pnbindia.in", "pnb.bank.in"], aliases: ["pnb"]),
        .init(name: "Punjab & Sind Bank", keywords: ["punjab & sind bank", "punjab and sind bank"], domains: ["psbindia.com"]),
        .init(name: "Bank of Baroda", keywords: ["bank of baroda"], domains: ["bankofbaroda.in", "bankofbaroda.co.in", "bankofbaroda.bank.in"], aliases: ["bob", "baroda"]),
        .init(name: "Bank of India", keywords: ["bank of india"], domains: ["bankofindia.co.in", "boi.bank.in"], aliases: ["boi"]),
        .init(name: "Union Bank of India", keywords: ["union bank of india"], domains: ["unionbankofindia.co.in", "unionbankofindia.bank.in"], aliases: ["union bank"]),
        .init(name: "Central Bank of India", keywords: ["central bank of india"], domains: ["centralbankofindia.co.in"], aliases: ["central bank"]),
        .init(name: "Indian Bank", keywords: ["indian bank"], domains: ["indianbank.in", "indianbank.co.in", "indianbank.bank.in"]),
        .init(name: "Indian Overseas Bank", keywords: ["indian overseas bank"], domains: ["iob.in", "iob.bank.in"], aliases: ["iob"]),
        .init(name: "UCO Bank", keywords: ["uco bank"], domains: ["ucobank.com"], aliases: ["uco"]),
        .init(name: "Bank of Maharashtra", keywords: ["bank of maharashtra"], domains: ["bankofmaharashtra.in"], aliases: ["mahabank"]),
        .init(name: "IDBI Bank", keywords: ["idbi bank"], domains: ["idbibank.in", "idbi.co.in"], aliases: ["idbi"]),
        .init(name: "IndusInd Bank", keywords: ["indusind bank"], domains: ["indusind.com"], aliases: ["indusind"]),
        .init(name: "Yes Bank", keywords: ["yes bank"], domains: ["yesbank.in"]),
        .init(name: "IDFC First Bank", keywords: ["idfc first bank", "idfc bank"], domains: ["idfcfirstbank.com"], aliases: ["idfc first", "idfc"]),
        .init(name: "Federal Bank", keywords: ["federal bank"], domains: ["federalbank.co.in"], aliases: ["federal"]),
        .init(name: "South Indian Bank", keywords: ["south indian bank"], domains: ["southindianbank.com", "sib.bank.in"]),
        .init(name: "RBL Bank", keywords: ["rbl bank", "ratnakar bank"], domains: ["rblbank.com"], aliases: ["rbl"]),
        .init(name: "Bandhan Bank", keywords: ["bandhan bank"], domains: ["bandhanbank.com"], aliases: ["bandhan"]),
        .init(name: "AU Small Finance Bank", keywords: ["au small finance bank"], domains: ["aubank.in"], aliases: ["au bank", "au sfb"]),
        .init(name: "Karnataka Bank", keywords: ["karnataka bank"], domains: ["karnatakabank.com"]),
        .init(name: "Karur Vysya Bank", keywords: ["karur vysya bank"], domains: ["kvb.co.in"], aliases: ["kvb", "karur vysya"]),
        .init(name: "City Union Bank", keywords: ["city union bank"], domains: ["cityunionbank.com"]),
        .init(name: "DCB Bank", keywords: ["dcb bank"], domains: ["dcbbank.com"], aliases: ["dcb"]),
        .init(name: "Jammu & Kashmir Bank", keywords: ["jammu & kashmir bank", "jammu and kashmir bank", "j&k bank"], domains: ["jkbank.com"], aliases: ["jk bank"]),
        .init(name: "Standard Chartered", keywords: ["standard chartered"], domains: ["sc.com"], aliases: ["standard chartered bank"]),
        .init(name: "HSBC", keywords: ["hsbc"], domains: ["hsbc.co.in"], aliases: ["hsbc bank"]),
        .init(name: "DBS Bank", keywords: ["dbs bank"], domains: ["dbs.com"], aliases: ["dbs"]),
        .init(name: "India Post Payments Bank", keywords: ["india post payments bank"], domains: ["ippbonline.com"], aliases: ["ippb"]),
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
        .init(name: "ICICI Prudential Life", keywords: ["icici prudential life"], domains: ["iciciprulife.com"], aliases: ["icici prudential", "icici pru life"]),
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
    /// "HDFC" alone is "HDFC Bank", "Zerodha Broking Limited" is "Zerodha". Nil if it isn't one of the known institutions.
    /// `shortNames: false` leaves out short names such as "Kotak" or "HDFC", which mean the bank only when the item is a
    /// bank's (an account, FD, loan or PPF); a demat account or an insurer written that way is not the bank.
    public static func canonical(_ name: String?, shortNames: Bool = true) -> String? {
        let n = tidyName(name)
        guard !n.isEmpty else { return nil }
        if let whole = known.first(where: { $0.name == n || (shortNames && $0.aliases.contains(n)) }) { return whole.inst.name }
        if let named = matches(in: n).first { return named.name }
        // Text pulled from some PDFs loses its spaces ("HDFCBANKLIMITED"): only then compare letters and digits alone,
        // so a name with spaces ("eyes bank") is never read as another ("Yes Bank").
        return n.contains(" ") ? nil : flatMatch(in: flat(n))?.name
    }

    /// Letters and digits only, for comparing.
    static func flat(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Lower-case words separated by single spaces, with "&" read as "and". Line breaks and punctuation become spaces,
    /// so words keep their edges ("Bank of India" is never found inside "Reserve Bank of India" once that is removed,
    /// and "Indian Bank" is not found in "Indian Banks' Association").
    static func words(_ s: String) -> String {
        let t = s.lowercased().replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "\u{2018}", with: "")
        return t.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: " ")
    }

    /// A bank's name tidied for comparing: no "The" in front, no "Ltd", "Limited", "Pvt" or "Private" at the end, and
    /// "Co-operative", "Cooperative" and "Co-op" all as "coop". "Saraswat Co-operative Bank" and "Saraswat Co-op Bank Ltd"
    /// are the same.
    public static func tidyName(_ s: String?) -> String {
        var w = words(s ?? "").replacingOccurrences(of: "co operative", with: "coop").replacingOccurrences(of: "cooperative", with: "coop")
            .replacingOccurrences(of: "co op", with: "coop").split(separator: " ").map(String.init)
        if w.first == "the" { w.removeFirst() }
        while let last = w.last, ["ltd", "limited", "pvt", "private"].contains(last) { w.removeLast() }
        return w.joined(separator: " ")
    }

    /// Bodies that are not banks but carry "bank" in their names, so they are left out of the guess.
    static let notBanks = ["reserve bank of india", "small industries development bank of india", "export import bank of india",
                           "exim bank", "indian banks association", "national bank for agriculture and rural development",
                           "deposit insurance and credit guarantee corporation"]

    /// Each institution's tidied name, short names and keywords, worked out once.
    static let known: [(inst: Institution, name: String, aliases: [String], keywords: [String])] = institutions.map { inst in
        (inst, tidyName(inst.name), inst.aliases.map { tidyName($0) }, inst.keywords.map(words).filter { !$0.isEmpty })
    }

    /// Text (in `words` form) with the non-banks taken out, padded so every word has a space on each side.
    static func withoutNotBanks(_ text: String) -> String {
        var padded = " " + text + " "
        for n in notBanks {
            // Repeat, as two names side by side share the space between them.
            while padded.contains(" " + n + " ") { padded = padded.replacingOccurrences(of: " " + n + " ", with: "  ") }
        }
        return padded
    }

    /// The institutions named in the text (already in `words` form), in the order they first appear. Where two names
    /// start at the same word, or one sits inside the other, the longer counts, so "Central Bank of India" is not taken
    /// for "Bank of India". Words must match whole.
    static func matches(in text: String) -> [Institution] {
        let padded = withoutNotBanks(text)
        var found: [(inst: Institution, start: Int, end: Int)] = []
        for k in known {
            for wk in k.keywords {
                guard let r = padded.range(of: " " + wk + " ") else { continue }
                let start = padded.distance(from: padded.startIndex, to: r.lowerBound), end = start + wk.count
                found.append((k.inst, start, end))
            }
        }
        // Drop a name lying inside a longer one (the longer starts no later and ends no earlier).
        let kept = found.filter { f in !found.contains { g in g.inst.name != f.inst.name && g.start <= f.start && g.end >= f.end && (g.end - g.start) > (f.end - f.start) } }
        var seen = Set<String>()
        return kept.sorted { $0.start < $1.start || ($0.start == $1.start && $0.end > $1.end) }.map(\.inst).filter { seen.insert($0.name).inserted }
    }

    /// The institution named first in the text, so the bank at the top of a statement wins over a payee further down.
    static func bestKeywordMatch(in text: String) -> Institution? { matches(in: text).first }

    /// Letters-only match for text whose spaces were lost, non-banks removed: the name that appears first, the longer
    /// where two start together.
    static func flatMatch(in flatText: String) -> Institution? {
        var t = flatText
        for n in notBanks { t = t.replacingOccurrences(of: flat(n), with: "") }
        var best: (inst: Institution, start: Int, length: Int)?
        for k in known {
            for wk in k.keywords {
                let fk = flat(wk)
                guard !fk.isEmpty, let r = t.range(of: fk) else { continue }
                let start = t.distance(from: t.startIndex, to: r.lowerBound)
                if best == nil || start < best!.start || (start == best!.start && fk.count > best!.length) { best = (k.inst, start, fk.count) }
            }
        }
        return best?.inst
    }

    /// Brokers, depositories and registrars: for a contract note or holdings statement, one of these named near the top
    /// is the sender, even when its bank is named first.
    static let brokers: Set<String> = ["CDSL", "NSDL", "CAMS", "KFintech", "Zerodha", "Groww", "Kotak Securities", "1% Club",
                                       "ICICI Securities", "HDFC Securities", "Axis Securities", "SBI Securities", "Upstox",
                                       "Angel One", "Motilal Oswal", "Sharekhan", "5paisa", "Paytm Money", "INDmoney"]

    /// Words that suggest a fund house.
    static let fundHouseWords = ["mutual fund", "asset management", " amc", "amc ", "folio"]

    /// `sender` is the email address a file came from, when it came by email: a known sender's domain decides the bank.
    /// Otherwise the bank named first wins (the file name, then the top of the page), so a payee in a narration or a
    /// footer about the Reserve Bank doesn't.
    public static func guess(text: String, fileName: String = "", sender: String? = nil) -> Guess {
        let t = (fileName + "\n" + text.prefix(6000)).lowercased()
        let named = matches(in: words(t))
        // The letters-only fallback is for text whose spaces were lost (line breaks often survive): fewer than one
        // character in 25 is a space.
        let head = String(t.prefix(600))
        let spacesLost = head.count > 20 && head.filter { $0 == " " }.count * 25 < head.count
        var institution = sender.flatMap(Self.institution(forEmail:)) ?? named.first?.name
            ?? (spacesLost ? flatMatch(in: flat(head))?.name : nil)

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
        if sender.flatMap(Self.institution(forEmail:)) == nil, ["cas", "contract_note", "broker_holdings", "us_stocks"].contains(type),
           let broker = named.first(where: { brokers.contains($0.name) }) {
            institution = broker.name
        }
        return Guess(docType: type, institution: institution)
    }

    /// Institution for an email domain, if known.
    /// Takes a bare address or a full sender line ("HDFC Bank <alerts@hdfcbank.net>").
    public static func institution(forEmail address: String) -> String? {
        guard address.contains("@") else { return nil }
        let after = address.lowercased().split(separator: "@").last.map(String.init) ?? ""
        let domain = String(after.prefix { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
        guard !domain.isEmpty else { return nil }
        return institutions.first { inst in inst.domains.contains { domain == $0 || domain.hasSuffix("." + $0) } }?.name
    }
}
