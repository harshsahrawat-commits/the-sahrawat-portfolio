import Foundation
import Security

/// Where secrets live. The real app uses the Mac keychain; tests use a made-up in-memory store.
/// Secrets are never written to the database, backups, logs, or anything sent to Claude.
public protocol SecretStore: Sendable {
    func read(service: String, account: String?) -> String?
    func write(service: String, account: String, value: String) throws
    func delete(service: String, account: String) throws
    func accounts(service: String) -> [String]
}

public enum SecretService {
    /// Created by Harsh with `security add-generic-password -s finance-platform-claude-key -w`.
    public static let claudeKey = "finance-platform-claude-key"
    /// Typed by Harsh in Settings, for the wider web part of a news look-up.
    public static let firecrawlKey = "tsp.firecrawl-key"
    public static let googleClient = "tsp.google-client"
    public static let mail = "tsp.mail"
    public static let pdfPassword = "tsp.pdf-password"
    public static let backup = "tsp.backup"
}

public enum KeychainError: Error, LocalizedError {
    case status(OSStatus)
    public var errorDescription: String? {
        switch self {
        case .status(let s): return "The keychain refused (\(s))."
        }
    }
}

public struct Keychain: SecretStore {
    public init() {}

    public func read(service: String, account: String?) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// True when an item exists, without reading its secret.
    public func exists(service: String, account: String? = nil) -> Bool {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess
    }

    public func write(service: String, account: String, value: String) throws {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "The Sahrawat Portfolio"
            let s = SecItemAdd(add as CFDictionary, nil)
            guard s == errSecSuccess else { throw KeychainError.status(s) }
        } else if status != errSecSuccess {
            throw KeychainError.status(status)
        }
    }

    public func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let s = SecItemDelete(query as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw KeychainError.status(s) }
    }

    public func accounts(service: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
}

/// Made-up secrets for tests. Never holds real values.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: String] = [:]
    private let lock = NSLock()
    public init(_ seed: [String: String] = [:]) { items = seed }
    private func key(_ s: String, _ a: String) -> String { s + "\u{1F}" + a }
    public func read(service: String, account: String?) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let account { return items[key(service, account)] }
        return items.first { $0.key.hasPrefix(service + "\u{1F}") }?.value
    }
    public func write(service: String, account: String, value: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[key(service, account)] = value
    }
    public func delete(service: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[key(service, account)] = nil
    }
    public func accounts(service: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return items.keys.filter { $0.hasPrefix(service + "\u{1F}") }.map { String($0.split(separator: "\u{1F}").last ?? "") }.sorted()
    }
}

/// For one run of many parallel reads (the model test): the Claude key is read from the keychain once, behind a
/// lock, and kept in memory until the run ends, so macOS asks at most once. Everything else goes to the keychain.
public final class OneKeyRead: SecretStore, @unchecked Sendable {
    private let base: SecretStore
    private let lock = NSLock()
    private var key: String??

    public init(_ base: SecretStore) { self.base = base }

    public func read(service: String, account: String?) -> String? {
        guard service == SecretService.claudeKey else { return base.read(service: service, account: account) }
        return lock.withLock {
            if let key { return key }
            let value = base.read(service: service, account: account)
            key = .some(value)
            return value
        }
    }
    public func write(service: String, account: String, value: String) throws { try base.write(service: service, account: account, value: value) }
    public func delete(service: String, account: String) throws { try base.delete(service: service, account: account) }
    public func accounts(service: String) -> [String] { base.accounts(service: service) }
}
