import Foundation

/// Where the app keeps its private files. Everything lives under one folder so a backup can take it whole.
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// ~/Library/Application Support/TSP
    public static func standard() -> AppPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return AppPaths(root: base.appendingPathComponent("TSP", isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("db", isDirectory: true) }
    public var socketDir: URL { root.appendingPathComponent("run", isDirectory: true) }
    public var documents: URL { root.appendingPathComponent("documents", isDirectory: true) }
    public var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    public var cache: URL { root.appendingPathComponent("cache", isDirectory: true) }

    public func prepare() throws {
        let fm = FileManager.default
        for dir in [root, database, socketDir, documents, logs, cache] {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }
        // Only the owner may enter the socket folder, so only Harsh's Mac user can reach the database.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: socketDir.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }
}

/// A tiny log that never receives secrets. Callers pass plain status words, never file contents or passwords.
public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()
    private let queue = DispatchQueue(label: "tsp.log")
    private var url: URL?

    public func configure(_ paths: AppPaths) { url = paths.logs.appendingPathComponent("tsp.log") }

    public func note(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async { [url] in
            guard let url else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.data(using: .utf8)!.write(to: url)
            }
        }
    }
}

/// Debug test runs of the app on made-up data. They must never open the real data folder, read the real keychain
/// or skip the lock on real data.
public enum ThrowawayRun {
    /// The data folder a debug run asked for with TSP_DATA_DIR, but only if it is not the real one, inside it,
    /// or the real sample folder. Nil means: treat this run as the real app.
    public static func dataFolder(environment: [String: String], real: AppPaths = .standard()) -> AppPaths? {
        guard let dir = environment["TSP_DATA_DIR"], !dir.isEmpty else { return nil }
        func clean(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let root = clean(URL(fileURLWithPath: dir, isDirectory: true))
        // The Mac's disk ignores case, so paths are compared lowercased.
        func within(_ inner: String, _ outer: String) -> Bool {
            let i = inner.lowercased(), o = outer.lowercased()
            return i == o || i.hasPrefix(o.hasSuffix("/") ? o : o + "/")
        }
        for protected in [clean(real.root), clean(SampleHousehold.paths(beside: real).root)] where within(root, protected) || within(protected, root) {
            return nil
        }
        return AppPaths(root: URL(fileURLWithPath: root, isDirectory: true))
    }

    /// The family file a debug check run asked for with TSP_FAMILY_FILE (FamilyFile), only together with a throwaway
    /// data folder. Nil means: no family file, so a run on the real data can never load one.
    public static func familyFile(environment: [String: String], real: AppPaths = .standard()) -> URL? {
        guard dataFolder(environment: environment, real: real) != nil, let file = environment["TSP_FAMILY_FILE"], !file.isEmpty else { return nil }
        return URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
    }
}
