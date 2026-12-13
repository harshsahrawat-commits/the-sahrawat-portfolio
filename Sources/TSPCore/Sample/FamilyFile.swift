import Foundation

/// The family's own figures, for checking the app on them instead of on the made-up sample family (Harsh, 2026-12-13:
/// "I just want you to use the names and everything from the document that I've already given to you").
///
/// The file is made from the family's papers and stays on Harsh's Mac beside them, in a folder .gitignore keeps out of
/// the public repository. A debug check run (TSP_DATA_DIR on a throwaway folder and TSP_FAMILY_FILE naming the file)
/// loads it into that folder's own empty database, so a check never opens or changes the real data. Tests use a made-up
/// file.
///
/// The file holds the app's own records, by table: people, properties (with their owners), accounts (with their
/// balances and statement rows), fixed deposits, PPF, gold and silver, insurance, loans, holdings, and dollar rates.
/// A row names its person, account or property by the "ref" that item has earlier in the file. Anything the papers
/// don't show yet is made up, and says so in its note.
public enum FamilyFile {
    public static let format = "tsp-family-file-1"

    public struct Summary: Sendable, Equatable {
        public var people = 0
        public var records = 0
        public var transactions = 0
    }

    /// The tables in the order they are filled, so every ref names something already saved.
    static let tables = ["people", "properties", "accounts", "fixed_deposits", "ppf_accounts", "metals", "insurance_policies", "loans", "holdings"]
    /// A row's "person", "account" or "property" names an item of that table by its ref.
    static let links: [(key: String, table: String, column: String)] = [("person", "people", "person_id"), ("account", "accounts", "account_id"),
                                                                       ("property", "properties", "property_id")]

    /// The family's figures go only into a throwaway folder: never the real data folder, a folder inside it or holding
    /// it, or the sample family's.
    public static func allowed(_ paths: AppPaths, real: AppPaths = .standard()) -> Bool {
        ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": paths.root.path], real: real) != nil
    }

    static func problem(_ text: String) -> DatabaseError { .message("The family file: \(text)") }

    /// The reader for a check run on the family's figures. It reads nothing, so a check never sends a file to Claude or
    /// spends anything, and the app asks for no Claude key; reading is checked on the sample family's made-up files.
    public struct NoReading: ReadingModel {
        public static let refusal = "In a check on the family's figures, files aren't read. Reading is checked on the sample family's made-up files."
        public init() {}
        public func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { throw DatabaseError.message(Self.refusal) }
    }

    /// Reads and checks the file's outline. Every problem is said in plain words, with where it is.
    public static func read(_ url: URL) throws -> [String: JSONValue] {
        guard let data = try? Data(contentsOf: url) else { throw problem("nothing could be read at \(url.path).") }
        guard let all = JSONValue.parse(String(decoding: data, as: UTF8.self))?.object else { throw problem("\(url.lastPathComponent) isn't JSON.") }
        guard all["format"]?.string == format else { throw problem("\(url.lastPathComponent) doesn't say \"format\": \"\(format)\".") }
        let unknown = Set(all.keys).subtracting(tables + ["format", "about", "fx_rates"]).sorted()
        guard unknown.isEmpty else { throw problem("it has parts the app doesn't know: \(unknown.joined(separator: ", ")).") }
        return all
    }

    /// Fills an empty throwaway database from the file in one batch of the change history, so History lists it and
    /// Undo can take its records back. The dollar rates and the made-up net worth line stay outside the history, as the
    /// app keeps prices and its daily net worth. Statement rows are sorted by the app's own categorizer and transfer
    /// check, as when a statement is read, and every date is read the way a statement's are (day before month). A
    /// database that already has people is left as it is (nil), so a check run keeps its changes.
    @discardableResult
    public static func load(_ url: URL, into engine: Engine, today: Date = Date(), real: AppPaths = .standard()) async throws -> Summary? {
        guard !engine.isSample, allowed(engine.paths, real: real) else {
            throw problem("the family's figures only go into a throwaway folder for checks, never the app's own data or the sample family.")
        }
        let file = try read(url)
        let db = engine.db!
        guard (try await db.scalarInt("select count(*) from people") ?? 0) == 0 else { return nil }
        let rules = try await db.rows(CategoryRule.self, "select * from category_rules")
        let categorizer = Categorizer(rules: rules)
        var summary = Summary()
        var people: [Int] = []

        _ = try await db.batch("The family's figures for checks, from the family file", source: "setup") { tx in
            var refs: [String: [String: Int]] = [:]
            var keys: Set<String> = []
            var columns: [String: [String: String]] = [:]
            // A name the table doesn't have is refused in plain words before the database sees the row, and a date is
            // read as a statement's is: "05/11/2026" is 5 November, never the database's own month-first reading.
            func save(_ table: String, _ values: [String: JSONValue], at place: String) async throws -> Int {
                struct Column: Decodable { let name: String; let type: String }
                if columns[table] == nil {
                    columns[table] = Dictionary(uniqueKeysWithValues: try await tx.rows(Column.self, """
                    select column_name::text as name, data_type::text as type from information_schema.columns
                    where table_schema = current_schema() and table_name = $1
                    """, [.text(table)]).map { ($0.name, $0.type) })
                }
                let known = columns[table] ?? [:]
                let unknown = values.keys.filter { known[$0] == nil }.sorted()
                guard unknown.isEmpty else { throw problem("\(place) has \(unknown.joined(separator: ", ")), which \(table) doesn't have.") }
                var values = values
                for (key, value) in values where known[key] == "date" && !value.isNull {
                    guard let date = value.string.flatMap(Dates.normalize) else { throw problem("\(place) has a \(key) that isn't a date.") }
                    values[key] = .string(date)
                }
                do { return try await tx.insert(table, values) } catch { throw problem("\(place) couldn't be saved (\(error.localizedDescription)).") }
            }
            // Ids are the database's own: the file links items by ref.
            func noIds(_ values: [String: JSONValue], at place: String) throws {
                if let key = values.keys.sorted().first(where: { $0 == "id" || $0.hasSuffix("_id") }) {
                    throw problem("\(place) gives \(key); name a person, account or property by its ref instead.")
                }
            }
            for table in tables {
                for (n, item) in (file[table]?.array ?? []).enumerated() {
                    let place = "\(table), item \(n + 1)"
                    guard var values = item.object else { throw problem("\(place) isn't a set of names and values.") }
                    try noIds(values, at: place)
                    let ref = values.removeValue(forKey: "ref")?.string
                    let balances = table == "accounts" ? values.removeValue(forKey: "balances")?.array ?? [] : []
                    let rows = table == "accounts" ? values.removeValue(forKey: "transactions")?.array ?? [] : []
                    let owners = table == "properties" ? values.removeValue(forKey: "owners")?.array ?? [] : []
                    for link in links {
                        guard let named = values.removeValue(forKey: link.key) else { continue }
                        guard let id = named.string.flatMap({ refs[link.table]?[$0] }) else {
                            throw problem("\(place) names \(link.key) \"\(named.string ?? "?")\", which isn't earlier in the file.")
                        }
                        values[link.column] = .number(Double(id))
                    }
                    if table == "people" && values["sort"] == nil { values["sort"] = .number(Double(n)) }
                    let id = try await save(table, values, at: place)
                    summary.records += 1
                    if table == "people" { people.append(id); summary.people += 1 }
                    if let ref {
                        guard refs[table]?[ref] == nil else { throw problem("\(place) has the ref \"\(ref)\" twice.") }
                        refs[table, default: [:]][ref] = id
                    }
                    for (m, owner) in owners.enumerated() {
                        let at = "\(place), owner \(m + 1)"
                        guard let who = owner["person"]?.string, let person = refs["people"]?[who] else {
                            throw problem("\(at) names a person who isn't earlier in the file.")
                        }
                        _ = try await save("property_owners", ["property_id": .number(Double(id)), "person_id": .number(Double(person)),
                                                               "share": owner["share"] ?? 100], at: at)
                        summary.records += 1
                    }
                    for (m, balance) in balances.enumerated() {
                        var v = balance.object ?? [:]
                        try noIds(v, at: "\(place), balance \(m + 1)")
                        v["account_id"] = .number(Double(id))
                        _ = try await save("balances", v, at: "\(place), balance \(m + 1)")
                        summary.records += 1
                    }
                    for (m, row) in rows.enumerated() {
                        let at = "\(place), statement row \(m + 1)"
                        guard var v = row.object, let date = v["date"]?.string.flatMap(Dates.normalize),
                              let amount = v["amount"]?.double.map(abs), amount > 0,
                              let direction = v["direction"]?.string, ["in", "out"].contains(direction),
                              let description = v["description"]?.string else {
                            throw problem("\(at) needs a date, an amount above zero, a direction (in or out) and a description.")
                        }
                        try noIds(v, at: at)
                        v["account_id"] = .number(Double(id))
                        v["date"] = .string(date)
                        v["amount"] = .number(amount)
                        // Money moved between the family's own accounts is a transfer, whatever category the file gives.
                        let transfer = v["is_transfer"]?.bool ?? Importer.looksLikeTransfer(description)
                        v["is_transfer"] = .bool(transfer)
                        if v["category"] == nil {
                            let sorted = categorizer.categorize(description: description, direction: direction)
                            v["category"] = .string(transfer ? "Transfer" : sorted.category)
                            v["category_by"] = .string(transfer ? "rule" : sorted.by)
                        }
                        // The same key a read statement gives its rows, so reading that statement in a check finds them saved.
                        let tail = v["balance_after"]?.double.map { "b" + Importer.r2($0) } ?? v["ref"]?.string.map { "r" + Importer.norm($0) }
                            ?? "d" + Importer.norm(description).prefix(40)
                        var key = "\(id)|\(date)|\(Importer.r2(amount))|\(direction)|\(tail)"
                        if keys.contains(key) { key += "|\(m)" }
                        keys.insert(key)
                        v["dedup_key"] = .string(key)
                        _ = try await save("transactions", v, at: at)
                        summary.transactions += 1
                    }
                }
            }
            // Dollar rates for US holdings until the first live price check (market data, outside the change history).
            for (n, rate) in (file["fx_rates"]?.array ?? []).enumerated() {
                guard let pair = rate["pair"]?.string, let date = rate["date"]?.string.flatMap(Dates.normalize), let value = rate["rate"]?.double else {
                    throw problem("fx_rates, item \(n + 1) needs a pair, a date and a rate.")
                }
                try await tx.execute("insert into fx_rates(pair, date, rate, source) values ($1, $2::date, $3, 'family file') on conflict do nothing",
                                     [.text(pair), .text(date), .double(value)])
            }
        }

        // Money moved between the family's own accounts is a transfer, not income or spending.
        try? await engine.markTransfers()
        // The papers give no net worth history, so the past year's line is made up, ending at today's total from the file.
        try await SampleHousehold.netWorthHistory(engine, today: today, people: people)
        return summary
    }
}
