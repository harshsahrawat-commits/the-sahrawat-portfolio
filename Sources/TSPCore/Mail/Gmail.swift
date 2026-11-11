import Foundation
import Network
import CryptoKit

/// Google sign-in for a desktop app: the browser shows Google's own page, and Google hands a one-time
/// code back to the app on this Mac (http://127.0.0.1). Only the read-only Gmail permission is asked for.
public final class GoogleSignIn: @unchecked Sendable {
    public static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    static let authURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    public struct Client: Sendable { public var id: String; public var secret: String }

    let secrets: SecretStore
    public init(secrets: SecretStore) { self.secrets = secrets }

    public var client: Client? {
        guard let id = secrets.read(service: SecretService.googleClient, account: "client_id")?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
              let secret = secrets.read(service: SecretService.googleClient, account: "client_secret")?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty else { return nil }
        return Client(id: id, secret: secret)
    }

    public func saveClient(id: String, secret: String) throws {
        try secrets.write(service: SecretService.googleClient, account: "client_id", value: id.trimmingCharacters(in: .whitespacesAndNewlines))
        try secrets.write(service: SecretService.googleClient, account: "client_secret", value: secret.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Runs the sign-in. `open` shows the URL in the browser. Returns the refresh token and the mailbox address.
    public func signIn(loginHint: String? = nil, open: @escaping @Sendable (URL) -> Void) async throws -> (refreshToken: String, email: String) {
        guard let client else { throw MailError.setup("Add the Google sign-in details in Settings first.") }
        var verifierBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, verifierBytes.count, &verifierBytes)
        let verifier = Self.base64url(Data(verifierBytes))
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = UUID().uuidString

        let listener = try LoopbackListener()
        let port = try await listener.start()
        defer { listener.stop() }
        let redirect = "http://127.0.0.1:\(port)"

        var c = URLComponents(string: Self.authURL)!
        c.queryItems = [
            .init(name: "client_id", value: client.id), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent select_account"),
        ]
        if let loginHint { c.queryItems?.append(.init(name: "login_hint", value: loginHint)) }
        open(c.url!)

        let query = try await listener.waitForRedirect(timeout: 600)
        guard query["state"] == state else { throw MailError.setup("The sign-in reply didn't match. Try again.") }
        if let err = query["error"] { throw MailError.setup(err == "access_denied" ? "Sign-in was cancelled." : "Google said: \(err)") }
        guard let code = query["code"] else { throw MailError.setup("Google didn't send a sign-in code.") }

        let tokens = try await tokenRequest([
            "code": code, "client_id": client.id, "client_secret": client.secret, "redirect_uri": redirect,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = tokens["refresh_token"]?.string, let access = tokens["access_token"]?.string else {
            throw MailError.setup("Google didn't give a lasting sign-in. Remove TSP from the Google account's connected apps and try again.")
        }
        let api = GmailAPI(accessTokenProvider: { access })
        let email = try await api.profileEmail()
        return (refresh, email)
    }

    func tokenRequest(_ form: [String: String]) async throws -> JSONValue {
        var req = URLRequest(url: Self.tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? [:]
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            if json["error"]?.string == "invalid_grant" { throw MailError.needsSignIn }
            throw MailError.server(json["error_description"]?.string ?? json["error"]?.string ?? "sign-in failed")
        }
        return json
    }

    /// Exchanges a stored refresh token for a short-lived access token.
    public func accessToken(refreshToken: String) async throws -> (token: String, expires: Date) {
        guard let client else { throw MailError.setup("Add the Google sign-in details in Settings first.") }
        let r = try await tokenRequest(["client_id": client.id, "client_secret": client.secret, "refresh_token": refreshToken,
                                        "grant_type": "refresh_token"])
        guard let token = r["access_token"]?.string else { throw MailError.needsSignIn }
        return (token, Date().addingTimeInterval((r["expires_in"]?.double ?? 3000) - 60))
    }
}

/// Waits on 127.0.0.1 for Google's redirect and answers with a short "you can close this tab" page.
final class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tsp.loopback")
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var finished = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { [listener] state in
                guard !resumed else { return }
                switch state {
                case .ready: resumed = true; cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let e): resumed = true; cont.resume(throwing: MailError.connection(e.localizedDescription))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func waitForRedirect(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.continuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    guard !self.finished else { return }
                    self.finished = true
                    self.continuation?.resume(throwing: MailError.setup("Sign-in took too long. Try again."))
                }
            }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8),
                  let first = text.split(separator: "\r\n").first else { conn.cancel(); return }
            let parts = first.split(separator: " ")
            guard parts.count >= 2, let comps = URLComponents(string: "http://127.0.0.1" + parts[1]) else { conn.cancel(); return }
            var query: [String: String] = [:]
            for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
            guard query["code"] != nil || query["error"] != nil else {
                conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let body = """
            <!doctype html><meta charset="utf-8"><title>TSP</title>
            <body style="font-family:-apple-system,sans-serif;background:#fff;color:#0A0A0A;display:flex;align-items:center;justify-content:center;height:90vh">
            <div style="border:2px solid #0A0A0A;border-radius:20px;box-shadow:5px 5px 0 #0A0A0A;padding:28px 36px;text-align:center">
            <h1 style="margin:0 0 8px">Done</h1><p style="margin:0">You can close this tab and go back to The Sahrawat Portfolio.</p></div></body>
            """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
            if !self.finished {
                self.finished = true
                self.continuation?.resume(returning: query)
            }
        }
    }
}

/// The few Gmail API calls the app needs, all read-only.
public final class GmailAPI: @unchecked Sendable {
    static let base = "https://gmail.googleapis.com/gmail/v1/users/me"
    let accessTokenProvider: @Sendable () async throws -> String
    let session = URLSession(configuration: .ephemeral)

    public init(accessTokenProvider: @escaping @Sendable () async throws -> String) {
        self.accessTokenProvider = accessTokenProvider
    }

    func get(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        var c = URLComponents(string: Self.base + path)!
        if !query.isEmpty { c.queryItems = query }
        var attempt = 0
        while true {
            attempt += 1
            var req = URLRequest(url: c.url!)
            req.setValue("Bearer \(try await accessTokenProvider())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? [:] }
            if status == 401 { throw MailError.needsSignIn }
            if (status == 429 || status == 403 || status >= 500) && attempt < 6 {
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
                continue
            }
            let msg = (try? JSONDecoder().decode(JSONValue.self, from: data))?["error"]?["message"]?.string ?? "error \(status)"
            throw MailError.server(msg)
        }
    }

    public func profileEmail() async throws -> String {
        try await get("/profile")["emailAddress"]?.string ?? ""
    }

    /// One page of message ids for a Gmail search.
    public func list(query: String?, pageToken: String?) async throws -> (ids: [String], next: String?, estimate: Int) {
        var q: [URLQueryItem] = [.init(name: "maxResults", value: "500"), .init(name: "includeSpamTrash", value: "false")]
        if let query { q.append(.init(name: "q", value: query)) }
        if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
        let r = try await get("/messages", query: q)
        let ids = (r["messages"]?.array ?? []).compactMap { $0["id"]?.string }
        return (ids, r["nextPageToken"]?.string, Int(r["resultSizeEstimate"]?.double ?? 0))
    }

    public func header(id: String) async throws -> MailHeader {
        let r = try await get("/messages/\(id)", query: [.init(name: "format", value: "metadata"),
                                                          .init(name: "metadataHeaders", value: "From"),
                                                          .init(name: "metadataHeaders", value: "Subject"),
                                                          .init(name: "metadataHeaders", value: "Date")])
        var h: [String: String] = [:]
        for item in r["payload"]?["headers"]?.array ?? [] {
            if let n = item["name"]?.string?.lowercased(), let v = item["value"]?.string { h[n] = v }
        }
        let from = MIME.decodeWords(h["from"] ?? "")
        let internalDate = r["internalDate"]?.string.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) }
        return MailHeader(id: id, from: from, address: MIME.address(from), subject: MIME.decodeWords(h["subject"] ?? ""),
                          date: internalDate ?? MIME.parseDate(h["date"]))
    }

    public func raw(id: String) async throws -> Data {
        let r = try await get("/messages/\(id)", query: [.init(name: "format", value: "raw")])
        guard var s = r["raw"]?.string else { throw MailError.server("message had no content") }
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s) else { throw MailError.server("message could not be decoded") }
        return data
    }
}
