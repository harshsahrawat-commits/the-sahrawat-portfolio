import SwiftUI
import TSPCore

/// One field in a typing form.
struct FieldSpec: Identifiable {
    enum Kind { case text, number, date, choice([(String, String)]), person, toggle, secret }
    var id: String { key }
    let key: String
    let label: String
    var kind: Kind = .text
    var required = false
    var hint: String? = nil
}

/// What to edit: a table and its fields.
struct RecordSpec {
    let table: String
    let title: String
    let fields: [FieldSpec]
    var fixed: [String: JSONValue] = [:]
}

/// A plain form for typing in or correcting anything by hand. Saving and deleting are logged and undoable.
struct RecordEditor: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let spec: RecordSpec
    let id: Int?
    @State var values: [String: String]
    @State private var error: String?
    @State private var confirmDelete = false
    /// An existing holding's notes, for its "Why" box (memory step 3b).
    @State private var why: [MemoryPage.Item] = []
    @State private var confirmLeave = false
    /// A new property's owners, one share box per person: every property has an owner (issue #27, option A).
    @State private var shares: [Int: String] = [:]
    /// The values the window opened with, to tell whether anything typed would be lost.
    private let opened: [String: String]

    init(spec: RecordSpec, id: Int? = nil, values: [String: String] = [:]) {
        self.spec = spec
        self.id = id
        _values = State(initialValue: values)
        opened = values
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(id == nil ? "Add \(spec.title.lowercased())" : spec.title).font(.tsp(22, 800))
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            ScrollView {
                // An existing holding's notes, at the top of its window (memory step 3b). Its link closes the window,
                // asking first when something typed would be lost.
                if !why.isEmpty {
                    WhyBox(items: why, limit: 3, open: { if values == opened { leaveForMemory() } else { confirmLeave = true } }).padding(4)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], alignment: .leading, spacing: 14) {
                    ForEach(spec.fields) { f in field(f) }
                }
                .padding(4)
                if addingProperty { ownerBoxes.padding(4) }
            }
            if let error { Text(error).font(.small).padding(8).outlined(10, fill: .coral) }
            HStack {
                if id != nil {
                    Button { confirmDelete = true } label: { HStack { Icon(name: "trash", size: 15); Text("Delete") } }
                        .buttonStyle(.smallPlain)
                        .confirmationDialog("Delete this \(spec.title.lowercased())?", isPresented: $confirmDelete) {
                            Button("Delete", role: .destructive) { delete() }
                        } message: { Text("You can undo this from History.") }
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.plainButton)
                Button("Save") { save() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640, height: min(CGFloat(220 + (spec.fields.count + 1) / 2 * 72), 680))
        .background(Color.paper)
        .task { if spec.table == "holdings", let id { why = await WhyBox.notes(app, NoteLink(.holding, id)) } }
        .onAppear {
            // Added on one person's view, or in a family of one, it starts as that person's (a property in full).
            guard id == nil, let whose = app.people.count == 1 ? app.people[0].id : app.person else { return }
            if addingProperty { shares[whose] = "100" }
            if spec.fields.contains(where: { $0.key == "person_id" && $0.required }), (values["person_id"] ?? "").isEmpty {
                values["person_id"] = String(whose)
            }
        }
        .confirmationDialog("Leave without saving?", isPresented: $confirmLeave) {
            Button("Leave without saving", role: .destructive) { leaveForMemory() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("Your changes to this \(spec.title.lowercased()) aren't saved yet.") }
    }

    /// Adding a property asks who owns it, as the "Who owns" sheet does: a share for each owner, adding up to 100.
    var addingProperty: Bool { spec.table == "properties" && id == nil }

    var ownerBoxes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who owns it").font(.bodyStrong)
            Text("Give each owner a share. Leave blank for people who don't own it.").font(.small).foregroundStyle(Color.muted)
            ForEach(app.people) { p in
                HStack {
                    Text(p.label).font(.bodyStrong).frame(width: 120, alignment: .leading)
                    TSPTextField(placeholder: "%", text: Binding(get: { shares[p.id] ?? "" }, set: { shares[p.id] = $0 })).frame(width: 100)
                    Text("%").font(.bodyStrong)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func leaveForMemory() {
        dismiss()
        app.openMemory()
    }

    @ViewBuilder func field(_ f: FieldSpec) -> some View {
        FieldRow(label: f.label + (f.required ? "" : "")) {
            switch f.kind {
            case .text, .number, .date, .secret:
                TSPTextField(placeholder: f.hint ?? (f.kindIsDate ? "DD/MM/YYYY" : ""), text: binding(f.key), secure: f.kindIsSecret)
            case .choice(let options):
                TSPPicker(options: options, selection: binding(f.key))
            case .person:
                // Whose an item is must be chosen (issue #27); a watchlist item can still be for nobody in particular.
                TSPPicker(options: [("", f.required ? "Choose" : "Nobody yet")] + app.people.map { (String($0.id), $0.label) }, selection: binding(f.key))
            case .toggle:
                Toggle("", isOn: Binding(get: { values[f.key] == "true" }, set: { values[f.key] = $0 ? "true" : "false" }))
                    .toggleStyle(.switch).labelsHidden()
            }
        }
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    func payload() throws -> [String: JSONValue] {
        var out = spec.fixed
        for f in spec.fields {
            let raw = (values[f.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // A switch never touched is off, never empty: yes/no columns don't accept "not known".
            if case .toggle = f.kind { out[f.key] = .bool(raw == "true"); continue }
            if raw.isEmpty {
                if f.required { throw EditorError.missing(f.label) }
                out[f.key] = .null
                continue
            }
            switch f.kind {
            case .number:
                guard let v = Money.parse(raw) else { throw EditorError.badNumber(f.label) }
                out[f.key] = .number(v)
            case .date:
                guard let d = Dates.normalize(raw) else { throw EditorError.badDate(f.label) }
                out[f.key] = .string(d)
            case .person:
                out[f.key] = Int(raw).map { .number(Double($0)) } ?? .null
            case .toggle:
                out[f.key] = .bool(raw == "true")
            default:
                out[f.key] = .string(raw)
            }
        }
        return out
    }

    func save() {
        do {
            let data = try payload()
            // A new property's owners are checked before anything is saved; empty boxes are refused.
            let owners: [PropertyOwner] = try addingProperty ? (PropertyOwner.owners(from: shares, saved: []) ?? []) : []
            Task {
                do {
                    if let id { try await app.store.editByHand(spec.table, id: id, data, label: "Edit \(spec.title.lowercased())") }
                    else if addingProperty { try await app.store.addProperty(data, owners: owners, label: "Add \(spec.title.lowercased())") }
                    else { try await app.store.addByHand(spec.table, data, label: "Add \(spec.title.lowercased())") }
                    await app.afterChange("Saved")
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }

    func delete() {
        guard let id else { return }
        Task {
            do {
                try await app.store.remove(spec.table, id: id, label: "Delete \(spec.title.lowercased())")
                await app.afterChange("Deleted. Undo it from History.")
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

enum EditorError: Error, LocalizedError {
    case missing(String), badNumber(String), badDate(String)
    var errorDescription: String? {
        switch self {
        case .missing(let f): return "\(f) is needed."
        case .badNumber(let f): return "\(f) should be a number."
        case .badDate(let f): return "\(f) should be a date like 31/03/2027."
        }
    }
}

extension FieldSpec {
    var kindIsDate: Bool { if case .date = kind { return true }; return false }
    var kindIsSecret: Bool { if case .secret = kind { return true }; return false }
}

/// Turns a model into the string values the editor shows.
enum EditValues {
    static func from(_ value: some Encodable) -> [String: String] {
        let enc = JSONEncoder()
        enc.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? enc.encode(value), let json = JSONValue.parse(String(decoding: data, as: UTF8.self))?.object else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in json {
            switch v {
            case .string(let s): out[k] = s.count == 10 && Dates.parseISO(s) != nil ? Self.dmy(s) : s
            case .number(let n): out[k] = n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
            case .bool(let b): out[k] = b ? "true" : "false"
            default: break
            }
        }
        return out
    }

    static func dmy(_ iso: String) -> String {
        let p = iso.split(separator: "-")
        guard p.count == 3 else { return iso }
        return "\(p[2])/\(p[1])/\(p[0])"
    }
}

/// Field lists for each kind of record.
enum Specs {
    static let holdingKinds: [(String, String)] = [("stock_in", "Indian stock"), ("stock_us", "US stock"), ("mutual_fund", "Mutual fund"),
                                                   ("etf", "ETF"), ("gold_bond", "Gold bond"), ("bond", "Bond"), ("other", "Other")]
    static func holding(kind: String) -> RecordSpec {
        RecordSpec(table: "holdings", title: kind == "mutual_fund" ? "Fund" : "Stock", fields: [
            .init(key: "name", label: "Name", required: true),
            .init(key: "kind", label: "Kind", kind: .choice(holdingKinds)),
            .init(key: "symbol", label: "Ticker", hint: "e.g. RELIANCE or AAPL"),
            .init(key: "isin", label: "ISIN", hint: "12 letters and digits"),
            .init(key: "units", label: "Units", kind: .number, required: true),
            .init(key: "avg_cost", label: "Average price paid", kind: .number),
            .init(key: "invested", label: "Total paid", kind: .number),
            .init(key: "currency", label: "Currency", kind: .choice([("INR", "Rupees"), ("USD", "Dollars")])),
            .init(key: "plan", label: "Plan", kind: .choice([("", "Not a fund"), ("direct", "Direct"), ("regular", "Regular")])),
            .init(key: "metal", label: "Gold or silver fund", kind: .choice([("", "No"), ("gold", "Gold"), ("silver", "Silver")])),
            .init(key: "person_id", label: "Whose", kind: .person, required: true),
            .init(key: "as_of", label: "Units as of", kind: .date),
            .init(key: "note", label: "Note"),
        ])
    }

    static let bankAccount = RecordSpec(table: "accounts", title: "Account", fields: [
        .init(key: "institution", label: "Bank", required: true),
        .init(key: "kind", label: "Kind", kind: .choice([("bank", "Bank account"), ("cash", "Cash at home"), ("wallet", "Wallet")])),
        .init(key: "name", label: "Name", hint: "e.g. Savings"),
        .init(key: "number", label: "Account number"),
        .init(key: "person_id", label: "Whose", kind: .person, required: true),
        .init(key: "note", label: "Note"),
    ])

    static let balance = RecordSpec(table: "balances", title: "Balance", fields: [
        .init(key: "amount", label: "Balance", kind: .number, required: true),
        .init(key: "as_of", label: "On date", kind: .date, required: true),
    ])

    static let fd = RecordSpec(table: "fixed_deposits", title: "Fixed deposit", fields: [
        .init(key: "bank", label: "Bank", required: true),
        .init(key: "principal", label: "Amount put in", kind: .number, required: true),
        .init(key: "rate", label: "Interest rate (% a year)", kind: .number),
        .init(key: "start_date", label: "Start date", kind: .date),
        .init(key: "maturity_date", label: "Maturity date", kind: .date),
        .init(key: "maturity_amount", label: "Amount at maturity", kind: .number),
        .init(key: "payout", label: "Interest paid", kind: .choice([("cumulative", "At the end"), ("monthly", "Monthly"), ("quarterly", "Quarterly"), ("yearly", "Yearly")])),
        .init(key: "number", label: "FD number"),
        .init(key: "closed", label: "Closed (paid out or renewed)", kind: .toggle),
        .init(key: "person_id", label: "Whose", kind: .person, required: true),
        .init(key: "note", label: "Note"),
    ])

    static let ppf = RecordSpec(table: "ppf_accounts", title: "PPF account", fields: [
        .init(key: "institution", label: "Bank or post office", required: true),
        .init(key: "balance", label: "Balance", kind: .number, required: true),
        .init(key: "as_of", label: "Balance on", kind: .date),
        .init(key: "opened_on", label: "Opened on", kind: .date),
        .init(key: "maturity_date", label: "Matures on", kind: .date),
        .init(key: "deposited_this_year", label: "Put in this year", kind: .number),
        .init(key: "number", label: "Account number"),
        .init(key: "person_id", label: "Whose", kind: .person, required: true),
    ])

    static let metal = RecordSpec(table: "metals", title: "Gold or silver item", fields: [
        .init(key: "metal", label: "Metal", kind: .choice([("gold", "Gold"), ("silver", "Silver")])),
        .init(key: "form", label: "Form", kind: .choice([("jewellery", "Jewellery"), ("coin", "Coin"), ("bar", "Bar"), ("digital", "Digital"), ("other", "Other")])),
        .init(key: "description", label: "What it is"),
        .init(key: "grams", label: "Weight (grams)", kind: .number),
        .init(key: "purity", label: "Purity", hint: "e.g. 22K or 999"),
        .init(key: "bought_on", label: "Bought on", kind: .date),
        .init(key: "cost", label: "Paid", kind: .number),
        .init(key: "value", label: "Worth now", kind: .number),
        .init(key: "value_date", label: "Worth on", kind: .date),
        .init(key: "person_id", label: "Whose", kind: .person, required: true),
    ])

    static let insurance = RecordSpec(table: "insurance_policies", title: "Policy", fields: [
        .init(key: "insurer", label: "Insurer", required: true),
        .init(key: "kind", label: "Kind", kind: .choice([("life", "Life"), ("term", "Term"), ("health", "Health"), ("vehicle", "Vehicle"), ("home", "Home"), ("other", "Other")])),
        .init(key: "name", label: "Plan name"),
        .init(key: "sum_assured", label: "Cover", kind: .number),
        .init(key: "premium", label: "Premium", kind: .number),
        .init(key: "frequency", label: "Paid", kind: .choice([("yearly", "Yearly"), ("half_yearly", "Every 6 months"), ("quarterly", "Quarterly"), ("monthly", "Monthly"), ("single", "Once")])),
        .init(key: "next_due", label: "Next premium due", kind: .date),
        .init(key: "end_date", label: "Ends on", kind: .date),
        .init(key: "fund_value", label: "Cash value now", kind: .number, hint: "Only for plans that build savings"),
        .init(key: "number", label: "Policy number"),
        .init(key: "person_id", label: "Who is covered", kind: .person, required: true),
        .init(key: "note", label: "Note"),
    ])

    /// A watchlist item. A property area takes the locality and city only, never a house or plot number.
    static let watchlist = RecordSpec(table: "watchlist", title: "Watchlist item", fields: [
        .init(key: "kind", label: "What it is", kind: .choice(WatchItem.kinds.map { ($0.key, $0.label) })),
        .init(key: "name", label: "Name", required: true),
        .init(key: "code", label: "Code", hint: "For a share or fund: INFY.NS, or the fund's ISIN"),
        .init(key: "locality", label: "Locality", hint: "For a property area, such as Sector 150"),
        .init(key: "city", label: "City"),
        .init(key: "target_price", label: "Price you'd like to buy at", kind: .number),
        .init(key: "person_id", label: "For", kind: .person),
        .init(key: "note", label: "Why you're watching it"),
        .init(key: "active", label: "Still watching", kind: .toggle),
        .init(key: "bought_on", label: "Bought on", kind: .date),
    ])

    static func loan(properties: [Property]) -> RecordSpec {
        RecordSpec(table: "loans", title: "Loan", fields: [
            .init(key: "lender", label: "Lender", required: true),
            .init(key: "kind", label: "Kind", kind: .choice([("home", "Home"), ("car", "Car"), ("personal", "Personal"), ("education", "Education"), ("gold", "Gold"), ("card", "Credit card"), ("other", "Other")])),
            .init(key: "outstanding", label: "Still to pay", kind: .number, required: true),
            .init(key: "as_of", label: "On date", kind: .date),
            .init(key: "principal", label: "Borrowed", kind: .number),
            .init(key: "rate", label: "Interest rate (% a year)", kind: .number),
            .init(key: "emi", label: "Monthly payment", kind: .number),
            .init(key: "emi_day", label: "Paid on day", kind: .number, hint: "1 to 28"),
            .init(key: "start_date", label: "Started", kind: .date),
            .init(key: "end_date", label: "Ends", kind: .date),
            .init(key: "property_id", label: "For property", kind: .choice([("", "None")] + properties.map { (String($0.id), $0.name) })),
            .init(key: "person_id", label: "Whose", kind: .person, required: true),
            .init(key: "number", label: "Loan number"),
            .init(key: "note", label: "Note"),
        ])
    }

    static let property = RecordSpec(table: "properties", title: "Property", fields: [
        .init(key: "name", label: "Name", required: true, hint: "e.g. Flat in Kochi"),
        .init(key: "kind", label: "Kind", kind: .choice([("house", "House"), ("flat", "Flat"), ("land", "Land"), ("plot", "Plot"), ("shop", "Shop"), ("other", "Other")])),
        .init(key: "city", label: "City"),
        .init(key: "address", label: "Address"),
        .init(key: "area", label: "Area", kind: .number),
        .init(key: "area_unit", label: "Area unit", kind: .choice([("sqft", "Square feet"), ("sqm", "Square metres"), ("acre", "Acres"), ("gaj", "Gaj"), ("bigha", "Bigha")])),
        .init(key: "bought_on", label: "Bought on", kind: .date),
        .init(key: "cost", label: "Paid", kind: .number),
        .init(key: "value", label: "Worth now", kind: .number),
        .init(key: "value_date", label: "Worth on", kind: .date),
        .init(key: "rent_monthly", label: "Rent a month", kind: .number),
        .init(key: "tenant", label: "Tenant"),
        .init(key: "property_tax_yearly", label: "Property tax a year", kind: .number),
        .init(key: "tax_due", label: "Tax due on", kind: .date),
        .init(key: "note", label: "Note"),
    ])
}
