import Foundation

/// Runs the app's own private PostgreSQL. It listens only on a socket file inside the app's folder:
/// no network port, and the folder is readable only by the Mac user.
public final class PostgresServer: @unchecked Sendable {
    public enum ServerError: Error, LocalizedError {
        case notInstalled
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .notInstalled: return "PostgreSQL is not installed. Run: brew install postgresql@18"
            case .failed(let s): return "The database could not start: \(s)"
            }
        }
    }

    public let paths: AppPaths
    public let port = 5432
    public let user = "tsp"
    public let databaseName = "tsp"

    public init(paths: AppPaths) { self.paths = paths }

    public var socketPath: String { paths.socketDir.appendingPathComponent(".s.PGSQL.\(port)").path }

    /// Finds the server programs from Homebrew or Postgres.app.
    public static func binDirectory() -> URL? {
        let candidates = [
            "/opt/homebrew/opt/postgresql@18/bin",
            "/usr/local/opt/postgresql@18/bin",
            "/opt/homebrew/opt/postgresql@17/bin",
            "/usr/local/opt/postgresql@17/bin",
            "/Applications/Postgres.app/Contents/Versions/latest/bin",
        ]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c + "/pg_ctl") {
            return URL(fileURLWithPath: c, isDirectory: true)
        }
        return nil
    }

    private func bin(_ name: String) throws -> String {
        guard let dir = Self.binDirectory() else { throw ServerError.notInstalled }
        return dir.appendingPathComponent(name).path
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String], allowFailure: Bool = false) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try bin(tool))
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        if p.terminationStatus != 0 && !allowFailure {
            throw ServerError.failed(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (p.terminationStatus, out)
    }

    private var isInitialised: Bool {
        FileManager.default.fileExists(atPath: paths.database.appendingPathComponent("PG_VERSION").path)
    }

    /// Creates the database files the first time.
    public func initialiseIfNeeded() throws {
        try paths.prepare()
        guard !isInitialised else { return }
        try run("initdb", ["-D", paths.database.path, "-U", user, "--auth=trust", "--encoding=UTF8", "--locale=C", "--no-instructions"])
        let conf = """

        # The Sahrawat Portfolio: private, socket-only.
        listen_addresses = ''
        port = \(port)
        unix_socket_directories = '\(paths.socketDir.path.replacingOccurrences(of: "'", with: "''"))'
        unix_socket_permissions = 0700
        max_connections = 20
        shared_buffers = 64MB
        log_destination = 'stderr'
        logging_collector = off
        log_min_messages = warning
        log_statement = 'none'
        log_min_error_statement = panic
        log_error_verbosity = terse
        wal_recycle = off
        timezone = 'Asia/Kolkata'
        """
        let confURL = paths.database.appendingPathComponent("postgresql.conf")
        let handle = try FileHandle(forWritingTo: confURL)
        handle.seekToEndOfFile()
        handle.write(conf.data(using: .utf8)!)
        try handle.close()
    }

    public func isRunning() -> Bool {
        guard isInitialised, let r = try? run("pg_ctl", ["-D", paths.database.path, "status"], allowFailure: true) else { return false }
        return r.0 == 0
    }

    public func start() throws {
        try initialiseIfNeeded()
        if !isRunning() {
            // A stale lock file can be left behind if the Mac shut down suddenly.
            let pid = paths.database.appendingPathComponent("postmaster.pid")
            if FileManager.default.fileExists(atPath: pid.path) {
                try? FileManager.default.removeItem(at: pid)
            }
            let log = paths.logs.appendingPathComponent("postgres.log").path
            try run("pg_ctl", ["-D", paths.database.path, "-l", log, "-w", "-t", "30", "start"])
        }
        // Also when the server was still running: the app can quit without stopping it, in the middle of a restore too.
        try createDatabaseIfNeeded()
    }

    public func stop() {
        guard isInitialised else { return }
        _ = try? run("pg_ctl", ["-D", paths.database.path, "-m", "fast", "-w", "stop"], allowFailure: true)
    }

    /// Makes the database the first time. If it is missing because an older version of the app stopped a restore
    /// between its two renames (issue #110), today's data is still there under its before-restore name: it is put back
    /// instead, so the app never opens empty and the next restore can't delete it. An empty database is made only when
    /// the server says plainly that neither is there; if it can't say, the start stops rather than guess.
    private func createDatabaseIfNeeded() throws {
        if try databaseExists(databaseName) { return }
        let host = ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user]
        if try databaseExists(beforeRestoreName) {
            try run("psql", host + ["-d", "postgres", "-v", "ON_ERROR_STOP=1", "-c",
                                    "alter database \(beforeRestoreName) rename to \(databaseName)"])
            AppLog.shared.note("start: a restore had stopped half-way, so the data from before it was put back")
        } else {
            try run("createdb", host + [databaseName])
        }
    }

    /// Whether a database by this name is there. Throws when the server can't say.
    private func databaseExists(_ name: String) throws -> Bool {
        let (_, out) = try run("psql", ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user, "-d", "postgres", "-tAc",
                                         "select 1 from pg_database where datname = '\(name)'"])
        return out.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Writes a full database dump (custom format) to `url`.
    public func dump(to url: URL) throws {
        try run("pg_dump", ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user, "-Fc", "-f", url.path, databaseName])
    }

    /// Replaces the database with a dump: staged, then swapped in.
    public func restore(from url: URL) throws {
        try stage(from: url)
        try swapInStaged()
    }

    /// The separate database a dump is restored into before it replaces the live one.
    public var stagedName: String { databaseName + "_restore" }

    /// Restores a dump into the staged database. The live one is untouched, so a failure here, or a staged copy that is
    /// then dropped, leaves everything as it was.
    public func stage(from url: URL) throws {
        let host = ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user]
        let staging = stagedName
        try run("dropdb", host + ["--if-exists", "--force", staging])
        try run("createdb", host + [staging])
        do {
            try run("pg_restore", host + ["-d", staging, "--no-owner", "--exit-on-error", url.path])
        } catch {
            dropStaged()
            throw error
        }
    }

    /// Drops the staged copy, leaving the live database as it was.
    public func dropStaged() {
        let host = ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user]
        _ = try? run("dropdb", host + ["--if-exists", "--force", stagedName], allowFailure: true)
    }

    /// Whether a staged copy is still there (or the server can't say, which counts as yes).
    public var stagedLeftOver: Bool {
        let host = ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user]
        guard let (status, out) = try? run("psql", host + ["-d", "postgres", "-tAc", "select 1 from pg_database where datname = '\(stagedName)'"],
                                           allowFailure: true), status == 0 else { return true }
        return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The name today's data has for a moment while a restore swaps a backup in.
    public var beforeRestoreName: String { databaseName + "_before_restore" }

    /// Swaps the staged copy in for the live database. Both renames run in one transaction (issue #110), so either both
    /// happen or neither does: a second rename that fails, or the app or Mac stopping part-way, leaves today's data
    /// where it was instead of leaving no live database. The drops stay outside it, as PostgreSQL won't drop a database
    /// inside a transaction.
    public func swapInStaged() throws {
        let host = ["-h", paths.socketDir.path, "-p", "\(port)", "-U", user]
        let staging = stagedName
        let old = beforeRestoreName
        try run("dropdb", host + ["--if-exists", "--force", old])
        try run("psql", host + ["-d", "postgres", "-v", "ON_ERROR_STOP=1", "--single-transaction", "-c",
                                "select pg_terminate_backend(pid) from pg_stat_activity where datname = '\(databaseName)' and pid <> pg_backend_pid()",
                                "-c", "alter database \(databaseName) rename to \(old)",
                                "-c", "alter database \(staging) rename to \(databaseName)"])
        _ = try? run("dropdb", host + ["--if-exists", "--force", old], allowFailure: true)
    }
}
