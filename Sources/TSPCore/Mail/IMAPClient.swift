import Foundation
import Network

public enum MailError: Error, LocalizedError {
    case connection(String)
    case login
    case server(String)
    case needsSignIn
    case setup(String)
    public var errorDescription: String? {
        switch self {
        case .connection(let s): return "Couldn't reach the mail server: \(s)"
        case .login: return "The mailbox refused the app password. Make a new one and type it in again."
        case .server(let s): return "The mail server said: \(s)"
        case .needsSignIn: return "This mailbox needs to be signed in again."
        case .setup(let s): return s
        }
    }
}

/// Header facts for the one-time sender scan.
public struct MailHeader: Sendable {
    public var id: String
    public var from: String
    public var address: String
    public var subject: String
    public var date: Date?
}

/// A read-only IMAP client for Yahoo Mail. Folders are opened with EXAMINE and messages fetched with
/// BODY.PEEK, so nothing is changed and nothing is marked as read.
public final class IMAPClient: @unchecked Sendable {
    let host: String
    let port: UInt16
    private var conn: NWConnection?
    private var buffer = Data()
    private var tagCounter = 0
    private let queue = DispatchQueue(label: "tsp.imap")

    public init(host: String = "imap.mail.yahoo.com", port: UInt16 = 993) {
        self.host = host; self.port = port
    }

    struct Response {
        var lines: [(text: String, literals: [Data])] = []
        var status: String = ""
    }

    public func connect() async throws {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tls)
        conn = c
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            c.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready: resumed = true; cont.resume()
                case .failed(let e): resumed = true; cont.resume(throwing: MailError.connection(e.localizedDescription))
                case .waiting(let e): resumed = true; c.cancel(); cont.resume(throwing: MailError.connection(e.localizedDescription))
                default: break
                }
            }
            c.start(queue: queue)
        }
        _ = try await readLine() // greeting
    }

    public func close() {
        conn?.cancel()
        conn = nil
    }

    private func send(_ text: String) async throws {
        guard let conn else { throw MailError.connection("not connected") }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: Data(text.utf8), completion: .contentProcessed { error in
                if let error { cont.resume(throwing: MailError.connection(error.localizedDescription)) } else { cont.resume() }
            })
        }
    }

    private func receiveMore() async throws {
        guard let conn else { throw MailError.connection("not connected") }
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                if let error { cont.resume(throwing: MailError.connection(error.localizedDescription)); return }
                if let data, !data.isEmpty { cont.resume(returning: data); return }
                if isComplete { cont.resume(throwing: MailError.connection("closed by server")); return }
                cont.resume(returning: Data())
            }
        }
        buffer.append(chunk)
    }

    private func readLine() async throws -> Data {
        while true {
            if let r = buffer.range(of: Data("\r\n".utf8)) {
                let line = buffer[buffer.startIndex..<r.lowerBound]
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return Data(line)
            }
            try await receiveMore()
        }
    }

    private func readBytes(_ n: Int) async throws -> Data {
        while buffer.count < n { try await receiveMore() }
        let out = buffer.prefix(n)
        buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + n))
        return Data(out)
    }

    /// Sends one command and gathers its untagged responses, reading any {n} literals.
    @discardableResult
    func command(_ cmd: String) async throws -> Response {
        tagCounter += 1
        let tag = String(format: "T%04d", tagCounter)
        try await send("\(tag) \(cmd)\r\n")
        var response = Response()
        var currentText = ""
        var currentLiterals: [Data] = []
        while true {
            let lineData = try await readLine()
            var line = String(decoding: lineData, as: UTF8.self)
            if let open = line.lastIndex(of: "{"), line.hasSuffix("}"), let n = Int(line[line.index(after: open)..<line.index(before: line.endIndex)]) {
                line = String(line[..<open])
                currentText += line
                currentLiterals.append(try await readBytes(n))
                continue
            }
            currentText += line
            if currentText.hasPrefix(tag + " ") {
                response.status = String(currentText.dropFirst(tag.count + 1))
                break
            }
            response.lines.append((currentText, currentLiterals))
            currentText = ""
            currentLiterals = []
        }
        guard response.status.hasPrefix("OK") else {
            throw MailError.server(response.status.replacingOccurrences(of: "NO ", with: "").replacingOccurrences(of: "BAD ", with: ""))
        }
        return response
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Signs in with an app password. The password is sent only to the mail server over TLS.
    public func login(user: String, appPassword: String) async throws {
        do { try await command("LOGIN \(Self.quote(user)) \(Self.quote(appPassword))") }
        catch MailError.server { throw MailError.login }
    }

    public func logout() async { _ = try? await command("LOGOUT"); close() }

    /// Folders worth reading (not trash, spam, drafts or sent).
    public func folders() async throws -> [String] {
        let r = try await command("LIST \"\" \"*\"")
        var out: [String] = []
        for (text, literals) in r.lines where text.hasPrefix("* LIST") {
            let attrs = text.lowercased()
            if ["\\trash", "\\junk", "\\sent", "\\drafts", "\\noselect", "\\all"].contains(where: attrs.contains) { continue }
            var name: String
            if let lit = literals.last { name = String(decoding: lit, as: UTF8.self) }
            else if text.hasSuffix("\""), let start = text.dropLast().lastIndex(of: "\"") {
                name = String(text[text.index(after: start)..<text.index(before: text.endIndex)])
            } else {
                name = String(text.split(separator: " ").last ?? "")
            }
            let lower = name.lowercased()
            if ["bulk", "bulk mail", "spam", "trash", "draft", "drafts", "sent", "deleted"].contains(lower) { continue }
            out.append(name)
        }
        return out.isEmpty ? ["INBOX"] : out
    }

    /// The open folder's UIDVALIDITY. If the server changes it, old message numbers point at other messages,
    /// so it is part of every message id the app stores.
    public private(set) var uidValidity: String = "0"

    /// Opens a folder read-only.
    public func examine(_ folder: String) async throws {
        let r = try await command("EXAMINE \(Self.quote(folder))")
        uidValidity = r.lines.compactMap { line -> String? in
            guard let range = line.text.range(of: "UIDVALIDITY ") else { return nil }
            return String(line.text[range.upperBound...].prefix { $0.isNumber })
        }.first ?? "0"
    }

    public func searchUIDs(since: Date?) async throws -> [Int] {
        let criteria = since.map { "SINCE \(Dates.imap($0))" } ?? "ALL"
        let r = try await command("UID SEARCH \(criteria)")
        return r.lines.filter { $0.text.hasPrefix("* SEARCH") }
            .flatMap { $0.text.split(separator: " ").dropFirst(2).compactMap { Int($0) } }
    }

    public func headers(uids: [Int], folder: String) async throws -> [MailHeader] {
        guard !uids.isEmpty else { return [] }
        let set = uids.map(String.init).joined(separator: ",")
        let r = try await command("UID FETCH \(set) (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID)])")
        var out: [MailHeader] = []
        for (text, literals) in r.lines where text.contains("FETCH") {
            guard let uid = Self.uid(in: text), let lit = literals.first else { continue }
            let h = MIME.parseHeaders(lit)
            out.append(MailHeader(id: "\(folder)/\(uidValidity)/\(uid)", from: h.from, address: h.address, subject: h.subject, date: h.date))
        }
        return out
    }

    public func message(uid: Int) async throws -> Data? {
        let r = try await command("UID FETCH \(uid) (UID BODY.PEEK[])")
        return r.lines.first { $0.text.contains("FETCH") && !$0.literals.isEmpty }?.literals.first
    }

    static func uid(in text: String) -> Int? {
        guard let r = text.range(of: "UID ") else { return nil }
        return Int(text[r.upperBound...].prefix { $0.isNumber })
    }
}
