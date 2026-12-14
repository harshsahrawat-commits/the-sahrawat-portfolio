import Foundation

public struct Person: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var label: String
    public var sort: Int
}

public struct Account: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var kind: String
    public var institution: String
    public var name: String?
    public var number: String?
    public var currency: String
    public var closed: Bool
    public var note: String?

    /// "••1234" so the full number is never on screen.
    public var masked: String { Self.mask(number) }

    /// The last four letters or digits of an account number, as "••1234", or nothing for a number shorter than that.
    public static func mask(_ number: String?) -> String {
        guard let n = number?.filter({ $0.isNumber || $0.isLetter }), n.count >= 4 else { return "" }
        return "••" + n.suffix(4)
    }
}

/// A bank or cash account with its latest balance.
public struct BankAccountRow: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var kind: String
    public var institution: String
    public var name: String?
    public var number: String?
    public var balance: Double?
    public var asOf: String?
    public var monthIn: Double?
    public var monthOut: Double?

    public var masked: String { Account.mask(number) }
}

public struct Holding: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var accountId: Int?
    public var personId: Int?
    public var kind: String
    public var name: String
    public var isin: String?
    public var symbol: String?
    public var plan: String?
    public var metal: String?
    public var units: Double
    public var avgCost: Double?
    public var invested: Double?
    public var currency: String
    public var lastPrice: Double?
    public var lastPriceDate: String?
    public var priceSource: String?
    public var statementValue: Double?
    public var statementDate: String?
    public var asOf: String?
    public var notSure: Bool
    public var note: String?
    public var institution: String?
    public var accountNumber: String?

    /// Value in the holding's own currency.
    public var value: Double? {
        if let p = lastPrice { return p * units }
        return statementValue
    }

    public var valueDate: String? { lastPrice != nil ? lastPriceDate : statementDate }

    public var cost: Double? {
        if let invested { return invested }
        if let avgCost { return avgCost * units }
        return nil
    }
}

public struct BankTransaction: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var accountId: Int
    public var date: String
    public var description: String
    public var amount: Double
    public var direction: String
    public var balanceAfter: Double?
    public var ref: String?
    public var category: String?
    public var categoryBy: String?
    public var isTransfer: Bool
    public var notSure: Bool
    public var institution: String?
    public var personId: Int?
    /// Harsh's own short note, written on a family transfer (Harsh, 13 December 2026). Stays on the Mac: the assistant's
    /// answers about transactions leave it out.
    public var note: String?
    /// Harsh's own label for the row, such as "Meera's salary", given in Everyone's view (Harsh, 14 December 2026). It
    /// names what the money was and changes no total: the row still counts once, under its category.
    public var label: String?
}

public struct FixedDeposit: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var bank: String
    public var number: String?
    public var principal: Double
    public var rate: Double?
    public var startDate: String?
    public var maturityDate: String?
    public var maturityAmount: Double?
    public var payout: String?
    public var closed: Bool
    public var note: String?

    /// One rule, used by the FD page and by every total (Home, Holdings, net worth), for whether a deposit still counts.
    /// A deposit marked closed never counts. Whether a matured deposit not yet marked closed or renewed still counts is
    /// Harsh's decision (asked 2026-11-13); until he answers, it counts, as it always has.
    public static let maturedStillCounts = true

    /// Past its maturity date (a deposit maturing today hasn't matured yet).
    public func hasMatured(_ today: String = Dates.today()) -> Bool { (maturityDate ?? "9999-12-31") < today }

    /// Counts in the page totals and net worth.
    public func counts(_ today: String = Dates.today()) -> Bool { !closed && (Self.maturedStillCounts || !hasMatured(today)) }

    /// Value today: interest added quarterly for cumulative deposits, otherwise the principal.
    public func valueToday(_ today: String = Dates.today()) -> Double {
        guard payout == nil || payout?.lowercased() == "cumulative", let rate, let start = startDate,
              let days = Dates.daysBetween(start, min(today, maturityDate ?? today)), days > 0 else { return principal }
        let years = Double(days) / 365.0
        return principal * pow(1 + rate / 400.0, 4 * years)
    }
}

public struct PPFAccount: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var institution: String
    public var number: String?
    public var balance: Double
    public var asOf: String?
    public var openedOn: String?
    public var maturityDate: String?
    public var depositedThisYear: Double?
    public var note: String?
}

public struct MetalItem: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var metal: String
    public var form: String
    public var description: String?
    public var grams: Double?
    public var purity: String?
    public var boughtOn: String?
    public var cost: Double?
    public var value: Double?
    public var valueDate: String?
    public var note: String?
}

public struct InsurancePolicy: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var insurer: String
    public var kind: String
    public var name: String?
    public var number: String?
    public var sumAssured: Double?
    public var premium: Double?
    public var frequency: String?
    public var nextDue: String?
    public var startDate: String?
    public var endDate: String?
    public var fundValue: Double?
    public var note: String?
}

public struct Loan: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var lender: String
    public var kind: String
    public var number: String?
    public var principal: Double?
    public var outstanding: Double
    public var asOf: String?
    public var rate: Double?
    public var emi: Double?
    public var emiDay: Int?
    public var startDate: String?
    public var endDate: String?
    public var propertyId: Int?
    public var note: String?
}

public struct PropertyOwner: Codable, Hashable, Sendable {
    public var personId: Int
    public var share: Double
    public init(personId: Int, share: Double) { self.personId = personId; self.share = share }

    /// The "Who owns" sheet's boxes, one per person: each saved share written out exactly ("12.5", not "13").
    public static func boxes(for owners: [PropertyOwner]) -> [Int: String] {
        Dictionary(owners.map { ($0.personId, Money.shareText($0.share)) }, uniquingKeysWith: { a, _ in a })
    }

    /// The owners the sheet's boxes say, or nil when they say what is already saved, so nothing is written. A box left
    /// as it was shown keeps its saved share to the last decimal; an empty box, or 0, means that person doesn't own it;
    /// a "%" typed after the number is fine. A box that isn't a number, new shares that don't add up to 100, or no owner
    /// at all are refused with the reason, so no owner is ever dropped or miscounted without a word.
    public static func owners(from boxes: [Int: String], saved: [PropertyOwner]) throws -> [PropertyOwner]? {
        let before = Dictionary(saved.map { ($0.personId, $0.share) }, uniquingKeysWith: { a, _ in a })
        var owners: [PropertyOwner] = []
        for (k, v) in boxes {
            var typed = v.trimmingCharacters(in: .whitespaces)
            if typed.hasSuffix("%") { typed = String(typed.dropLast()).trimmingCharacters(in: .whitespaces) }
            if typed.isEmpty { continue }
            if let kept = before[k], kept > 0, Money.shareText(kept) != "0", typed == Money.shareText(kept) {
                owners.append(PropertyOwner(personId: k, share: kept))
                continue
            }
            guard let share = Double(typed), share.isFinite, share >= 0 else { throw OwnerBoxError.unreadable(v.trimmingCharacters(in: .whitespaces)) }
            if share > 0 { owners.append(PropertyOwner(personId: k, share: share)) }
        }
        owners.sort { $0.personId < $1.personId }
        // Every property has an owner (issue #27, option A), so boxes left all empty are refused, never saved as no one.
        if owners.isEmpty { throw OwnerBoxError.noOwner }
        let after = Dictionary(owners.map { ($0.personId, $0.share) }, uniquingKeysWith: { a, _ in a })
        if after == before.filter({ $0.value > 0 }) { return nil }
        let total = owners.reduce(0) { $0 + $1.share }
        // Compared in whole hundredths, a hundredth either way, so equal thirds typed as 33.33 (99.99) or 33.3333 still
        // fit; comparing the raw sum would miss 99.99 by a speck of floating point.
        if !owners.isEmpty, abs((total * 100).rounded() - 10_000) > 1 { throw OwnerBoxError.notHundred(total) }
        return owners
    }
}

/// Why the "Who owns" sheet can't save what its boxes say.
public enum OwnerBoxError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case notHundred(Double)
    case noOwner

    public var errorDescription: String? {
        switch self {
        case .unreadable(let text): return "\"\(text)\" isn't a share. Type a number such as 50 or 12.5."
        case .notHundred(let total): return "The shares add up to \(Money.shareText(total, digits: 2))%. Make them add up to 100."
        case .noOwner: return "Give at least one person a share. Every property needs an owner."
        }
    }
}

public struct Property: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var kind: String
    public var city: String?
    public var address: String?
    public var area: Double?
    public var areaUnit: String?
    public var boughtOn: String?
    public var cost: Double?
    public var value: Double?
    public var valueDate: String?
    public var rentMonthly: Double?
    public var tenant: String?
    public var propertyTaxYearly: Double?
    public var taxDue: String?
    public var note: String?
    public var owners: [PropertyOwner]?

    /// Share of this property held by a person (0–1). Everyone together counts it whole.
    public func share(for personId: Int?) -> Double {
        guard let personId else { return 1 }
        guard let owners, !owners.isEmpty else { return 0 }
        let total = owners.reduce(0) { $0 + $1.share }
        let mine = owners.filter { $0.personId == personId }.reduce(0) { $0 + $1.share }
        return total > 0 ? mine / total : 0
    }
}

public struct PropertyPaper: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var propertyId: Int
    public var documentId: Int?
    public var title: String
    public var fileName: String?
}

public struct DocumentRow: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var sha256: String
    public var fileName: String
    public var storedName: String
    public var kind: String
    public var sizeBytes: Int
    public var source: String
    public var mailboxId: Int?
    public var personId: Int?
    public var status: String
    public var statusNote: String?
    public var docType: String?
    public var institution: String?
    public var periodStart: String?
    public var periodEnd: String?
    public var pages: Int?
    public var passwordLabel: String?
    public var batchId: Int?
    public var addedAt: String
    public var readAt: String?
    public var readBy: String?
    public var readCost: Double?
}

public struct ReviewItem: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var createdAt: String
    public var documentId: Int?
    public var entityTable: String?
    public var entityId: Int?
    public var message: String
    public var status: String
    public var fileName: String?
}

public struct Mailbox: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var personId: Int?
    public var provider: String
    public var address: String
    public var secretAccount: String
    public var status: String
    public var statusNote: String?
    public var scanDone: Int
    public var scanTotal: Int
    public var scannedAt: String?
    public var lastSyncAt: String?
    public var lastNewSenderCheck: String?
}

public struct MailSender: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var mailboxId: Int
    public var address: String
    public var displayName: String?
    public var mailCount: Int
    public var samples: [String]
    public var looksMoney: Bool
    public var decision: String
    public var firstSeen: String?
    public var lastSeen: String?
    public var backfillPending: Bool?
}

public struct ChangeBatch: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var at: String
    public var label: String
    public var source: String
    public var undoneAt: String?
    public var undoOf: Int?
    public var changes: Int
}

public struct CategoryRule: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var pattern: String
    public var category: String
    public var direction: String?
    public var fromYou: Bool
}

public struct NetWorthPoint: Codable, Hashable, Sendable {
    public var date: String
    public var assets: Double
    public var liabilities: Double
    public var net: Double { assets - liabilities }
}

/// Something on the "planning to buy" watchlist (the AI agent build plan, section 4).
public struct WatchItem: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var kind: String                 // share, fund, gold, property_area, other
    public var name: String
    public var code: String?
    public var locality: String?
    public var city: String?
    public var personId: Int?
    public var note: String?
    public var targetPrice: Double?
    public var lastPrice: Double?
    public var lastPriceDate: String?
    public var addedOn: String
    public var active: Bool
    public var boughtOn: String?

    /// Still being watched: switched on and not bought (a "Bought on" date means it's bought, whatever the switch says).
    public var isWatching: Bool { active && boughtOn == nil }

    /// The kinds an item can be, with their words; the database takes these only.
    public static let kinds: [(key: String, label: String)] = [
        ("share", "Share"), ("fund", "Mutual fund"), ("gold", "Gold"), ("property_area", "Property area"), ("other", "Other"),
    ]
}
