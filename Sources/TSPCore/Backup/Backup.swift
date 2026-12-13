import Foundation

/// "Back up now": the database and stored files go into an encrypted macOS disk image (AES-256) on the pen drive.
/// Passwords and keychain items are never included; after a restore on a new Mac they are typed in again.
public final class BackupManager: @unchecked Sendable {
    public enum BackupError: Error, LocalizedError {
        case noPassphrase, failed(String), wrongPassphrase
        public var errorDescription: String? {
            switch self {
            case .noPassphrase: return "Set a backup passphrase first."
            case .failed(let s): return "The backup did not finish: \(s)"
            case .wrongPassphrase: return "That passphrase doesn't open this backup."
            }
        }
    }

    let server: PostgresServer
    let paths: AppPaths
    let secrets: SecretStore

    public init(server: PostgresServer, paths: AppPaths, secrets: SecretStore) {
        self.server = server; self.paths = paths; self.secrets = secrets
    }

    public var hasPassphrase: Bool { secrets.read(service: SecretService.backup, account: "passphrase")?.isEmpty == false }

    public func setPassphrase(_ value: String) throws {
        try secrets.write(service: SecretService.backup, account: "passphrase", value: value)
    }

    /// Removes unencrypted backup copies this data folder left behind if the app stopped mid-backup. Only its own
    /// cache folder is touched, so another copy of the app (a debug run, say) never deletes a backup in progress.
    public func clearLeftovers() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: paths.cache.path)) ?? [] where name.hasPrefix("backup-staging-") {
            try? fm.removeItem(at: paths.cache.appendingPathComponent(name))
        }
    }

    @discardableResult
    private func hdiutil(_ args: [String], passphrase: String? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let input = Pipe()
        p.standardInput = input
        try p.run()
        if let passphrase {
            input.fileHandleForWriting.write(Data(passphrase.utf8) + Data([0]))
        }
        try? input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        guard p.terminationStatus == 0 else {
            if text.contains("Authentication error") || text.contains("authentication") { throw BackupError.wrongPassphrase }
            throw BackupError.failed(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text
    }

    /// Writes a new encrypted backup into `folder` and checks it opens. Returns the file's URL.
    public func backUp(to folder: URL) throws -> URL {
        guard let passphrase = secrets.read(service: SecretService.backup, account: "passphrase"), !passphrase.isEmpty else {
            throw BackupError.noPassphrase
        }
        let fm = FileManager.default
        // The unencrypted copy is built in the app's own private folder (owner-only) and removed straight after.
        clearLeftovers()
        let staging = paths.cache.appendingPathComponent("backup-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }

        try server.dump(to: staging.appendingPathComponent("tsp.dump"))
        if fm.fileExists(atPath: paths.documents.path) {
            try fm.copyItem(at: paths.documents, to: staging.appendingPathComponent("documents"))
        }
        let readme = """
        The Sahrawat Portfolio: encrypted backup made \(Dates.today()).
        To restore, open the app, go to Settings, then Backup, then Restore, and choose this file.
        Passwords are not in this backup; you type them in again after restoring.
        """
        try readme.write(to: staging.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)

        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let target = folder.appendingPathComponent("TSP-backup-\(f.string(from: Date())).dmg")
        try hdiutil(["create", "-quiet", "-srcfolder", staging.path, "-volname", "TSP Backup", "-encryption", "AES-256",
                     "-stdinpass", "-format", "UDZO", "-ov", target.path], passphrase: passphrase)
        try verify(target, passphrase: passphrase)
        return target
    }

    /// Opens the image read-only and checks the database dump is inside.
    func verify(_ image: URL, passphrase: String) throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mount) }
        try hdiutil(["attach", "-quiet", "-readonly", "-nobrowse", "-stdinpass", "-mountpoint", mount.path, image.path], passphrase: passphrase)
        let ok = FileManager.default.fileExists(atPath: mount.appendingPathComponent("tsp.dump").path)
        _ = try? hdiutil(["detach", "-quiet", "-force", mount.path])
        if !ok { throw BackupError.failed("the copy could not be checked") }
    }

    /// Replaces everything with a backup. The passphrase is typed in by Harsh for this restore. `database` puts the
    /// backup's database in place (the engine stages it, brings it up to date and only then swaps it in); the documents
    /// are copied only after that worked.
    public func restore(from image: URL, passphrase: String, database: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("tsp-restore-\(UUID().uuidString)")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: mount) }
        try hdiutil(["attach", "-quiet", "-readonly", "-nobrowse", "-stdinpass", "-mountpoint", mount.path, image.path], passphrase: passphrase)
        defer { _ = try? hdiutil(["detach", "-quiet", "-force", mount.path]) }
        let dump = mount.appendingPathComponent("tsp.dump")
        guard fm.fileExists(atPath: dump.path) else { throw BackupError.failed("this is not a TSP backup") }
        try await database(dump)
        let docs = mount.appendingPathComponent("documents")
        if fm.fileExists(atPath: docs.path) {
            for name in (try? fm.contentsOfDirectory(atPath: docs.path)) ?? [] {
                let dest = paths.documents.appendingPathComponent(name)
                if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: docs.appendingPathComponent(name), to: dest) }
            }
        }
    }
}
