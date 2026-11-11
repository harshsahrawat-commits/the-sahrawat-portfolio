import Foundation
import Logging
import PostgresNIO

/// A value bound into a query. Values are always sent as parameters, never pasted into SQL.
public enum SQLValue: Sendable {
    case text(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    public static func opt(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    public static func opt(_ d: Double?) -> SQLValue { d.map { .double($0) } ?? .null }
    public static func opt(_ i: Int?) -> SQLValue { i.map { .int($0) } ?? .null }
}

public enum DatabaseError: Error, LocalizedError {
    case badIdentifier(String)
    case empty
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .badIdentifier(let s): return "Not a safe name: \(s)"
        case .empty: return "Nothing came back from the database."
        case .message(let s): return s
        }
    }
}

/// Runs SQL against the app's PostgreSQL. Rows come back as JSON and decode straight into models.
public protocol SQLRunner: Sendable {
    func execute(_ sql: String, _ args: [SQLValue]) async throws
    func jsonText(_ sql: String, _ args: [SQLValue]) async throws -> String
}

public extension SQLRunner {
    func execute(_ sql: String) async throws { try await execute(sql, []) }

    /// Runs a SELECT and decodes every row.
    func rows<T: Decodable>(_ type: T.Type, _ sql: String, _ args: [SQLValue] = []) async throws -> [T] {
        let text = try await jsonText("select coalesce(json_agg(q), '[]'::json)::text from (\(sql)) q", args)
        return try DB.decoder.decode([T].self, from: Data(text.utf8))
    }

    func row<T: Decodable>(_ type: T.Type, _ sql: String, _ args: [SQLValue] = []) async throws -> T? {
        try await rows(type, sql, args).first
    }

    func scalarInt(_ sql: String, _ args: [SQLValue] = []) async throws -> Int? {
        let text = try await jsonText("select to_json((\(sql)))::text", args)
        return Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n")))
    }

    func scalarDouble(_ sql: String, _ args: [SQLValue] = []) async throws -> Double? {
        let text = try await jsonText("select to_json((\(sql)))::text", args)
        return Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n")))
    }

    func scalarText(_ sql: String, _ args: [SQLValue] = []) async throws -> String? {
        let text = try await jsonText("select to_json((\(sql)))::text", args)
        guard let v = JSONValue.parse(text) else { return nil }
        return v.string
    }

    /// Inserts a row from a JSON object; returns the new id.
    @discardableResult
    func insert(_ table: String, _ values: [String: JSONValue]) async throws -> Int {
        try DB.checkIdentifier(table)
        let keys = values.keys.sorted()
        try keys.forEach(DB.checkIdentifier)
        let cols = keys.joined(separator: ", ")
        let json = JSONValue.object(values).encodedString()
        let sql = "insert into \(table) (\(cols)) select \(cols) from jsonb_populate_record(null::\(table), $1::jsonb) returning id"
        let text = try await jsonText("with ins as (\(sql)) select to_json((select id from ins))::text", [.text(json)])
        guard let id = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw DatabaseError.empty }
        return id
    }

    /// Updates named columns of one row from a JSON object.
    func update(_ table: String, id: Int, _ values: [String: JSONValue]) async throws {
        guard !values.isEmpty else { return }
        try DB.checkIdentifier(table)
        let keys = values.keys.sorted()
        try keys.forEach(DB.checkIdentifier)
        let set = keys.map { "\($0) = r.\($0)" }.joined(separator: ", ")
        let json = JSONValue.object(values).encodedString()
        try await execute("update \(table) t set \(set) from jsonb_populate_record(null::\(table), $1::jsonb) r where t.id = $2",
                          [.text(json), .int(id)])
    }

    func delete(_ table: String, id: Int) async throws {
        try DB.checkIdentifier(table)
        try await execute("delete from \(table) where id = $1", [.int(id)])
    }
}

/// The database connection pool.
public final class DB: SQLRunner, @unchecked Sendable {
    let client: PostgresClient
    private var runTask: Task<Void, Never>?
    static let logger: Logger = {
        var l = Logger(label: "tsp.db")
        l.logLevel = .critical  // never log queries or values
        return l
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    static func checkIdentifier(_ s: String) throws {
        guard !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), s.first!.isLetter else {
            throw DatabaseError.badIdentifier(s)
        }
    }

    public init(socketPath: String, user: String, database: String) {
        var config = PostgresClient.Configuration(unixSocketPath: socketPath, username: user, password: nil, database: database)
        config.options.maximumConnections = 8
        client = PostgresClient(configuration: config, backgroundLogger: DB.logger)
        let c = client
        runTask = Task.detached { await c.run() }
    }

    deinit { runTask?.cancel() }

    static func bindings(_ args: [SQLValue]) throws -> PostgresBindings {
        var b = PostgresBindings(capacity: args.count)
        for a in args {
            switch a {
            case .text(let s): try b.append(s)
            case .int(let i): try b.append(i)
            case .double(let d): try b.append(d)
            case .bool(let v): try b.append(v)
            case .null: b.appendNull()
            }
        }
        return b
    }

    // Every result is read to the end: the pool only gets a connection back when its stream finishes.
    public func execute(_ sql: String, _ args: [SQLValue]) async throws {
        let q = PostgresQuery(unsafeSQL: sql, binds: try DB.bindings(args))
        let rows = try await client.query(q, logger: DB.logger)
        for try await _ in rows {}
    }

    public func jsonText(_ sql: String, _ args: [SQLValue]) async throws -> String {
        let q = PostgresQuery(unsafeSQL: sql, binds: try DB.bindings(args))
        let rows = try await client.query(q, logger: DB.logger)
        var first: String??
        for try await value in rows.decode(String?.self) where first == nil { first = .some(value) }
        guard let value = first else { throw DatabaseError.empty }
        return value ?? "null"
    }

    /// Runs `body` in one transaction tagged with a change batch, so every change it makes is logged
    /// under that batch and can be undone together.
    public func batch<T>(_ label: String, source: String, _ body: (Tx) async throws -> T) async throws -> (T, Int) {
        try await client.withConnection { conn in
            let tx = Tx(conn: conn)
            try await tx.execute("BEGIN")
            do {
                let id = try await tx.insert("batches", ["label": .string(label), "source": .string(source)])
                try await tx.execute("select set_config('tsp.batch', $1, true)", [.text(String(id))])
                let value = try await body(tx)
                try await tx.execute("COMMIT")
                return (value, id)
            } catch {
                try? await tx.execute("ROLLBACK")
                throw error
            }
        }
    }

    /// Runs `body` in one plain transaction on a single connection (no change batch).
    public func transaction<T>(_ body: (Tx) async throws -> T) async throws -> T {
        try await client.withConnection { conn in
            let tx = Tx(conn: conn)
            try await tx.execute("BEGIN")
            do {
                let value = try await body(tx)
                try await tx.execute("COMMIT")
                return value
            } catch {
                try? await tx.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func close() async {
        runTask?.cancel()
    }
}

/// One connection inside a transaction.
public struct Tx: SQLRunner, @unchecked Sendable {
    let conn: PostgresConnection

    public func execute(_ sql: String, _ args: [SQLValue]) async throws {
        let q = PostgresQuery(unsafeSQL: sql, binds: try DB.bindings(args))
        let rows = try await conn.query(q, logger: DB.logger)
        for try await _ in rows {}
    }

    public func jsonText(_ sql: String, _ args: [SQLValue]) async throws -> String {
        let q = PostgresQuery(unsafeSQL: sql, binds: try DB.bindings(args))
        let rows = try await conn.query(q, logger: DB.logger)
        var first: String??
        for try await value in rows.decode(String?.self) where first == nil { first = .some(value) }
        guard let value = first else { throw DatabaseError.empty }
        return value ?? "null"
    }
}
