import Foundation
import XCTest
@testable import TSPCore

/// A throwaway PostgreSQL in /tmp for one test run. Only made-up data goes in.
final class TestDatabase {
    let paths: AppPaths
    let server: PostgresServer
    let db: DB

    init() throws {
        let dir = URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true)
        paths = AppPaths(root: dir)
        server = PostgresServer(paths: paths)
        try server.start()
        db = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
    }

    func close() {
        server.stop()
        try? FileManager.default.removeItem(at: paths.root)
    }
}

/// A stand-in for Claude that returns a fixed answer and records what it was sent.
final class FakeModel: ReadingModel, @unchecked Sendable {
    var answer: JSONValue
    var lastUser: String = ""
    init(_ answer: JSONValue) { self.answer = answer }
    func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        lastUser = user
        return answer
    }
}

func fixtureURL(_ name: String) -> URL {
    Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil)!
}
