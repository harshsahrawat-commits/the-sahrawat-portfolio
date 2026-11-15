import XCTest
@testable import TSPCore

/// Issue 66: the "Who owns" sheet fills each box with the exact saved share, so saving it unchanged moves nothing
/// between people (a 12.5% share stayed 12.5%, not 13%; a share under 0.5% was not dropped). Made-up people only.
final class OwnerSharesTests: XCTestCase {
    func testSharesKeepTheirDecimals() {
        XCTAssertEqual(Money.shareText(50), "50")
        XCTAssertEqual(Money.shareText(12.5), "12.5")
        XCTAssertEqual(Money.shareText(100.0 / 3), "33.3333")
        XCTAssertEqual(Money.shareText(0.25), "0.25")
        XCTAssertEqual(Money.shareText(.nan), "")

        let saved = [PropertyOwner(personId: 1, share: 12.5), PropertyOwner(personId: 2, share: 87.5)]
        let boxes = PropertyOwner.boxes(for: saved)
        XCTAssertEqual(boxes, [1: "12.5", 2: "87.5"])
        XCTAssertNil(PropertyOwner.owners(from: boxes, saved: saved), "saved unchanged, nothing is written")
        let thirds = [PropertyOwner(personId: 1, share: 100.0 / 3), PropertyOwner(personId: 2, share: 200.0 / 3)]
        XCTAssertNil(PropertyOwner.owners(from: PropertyOwner.boxes(for: thirds), saved: thirds), "more decimals than shown are kept")
        let tiny = [PropertyOwner(personId: 1, share: 0.25), PropertyOwner(personId: 2, share: 99.75)]
        XCTAssertNil(PropertyOwner.owners(from: PropertyOwner.boxes(for: tiny), saved: tiny), "a small share isn't dropped")

        // A real change is written; an emptied box means that person doesn't own it; one box changed keeps the other exact.
        XCTAssertEqual(PropertyOwner.owners(from: [1: "25", 2: "75"], saved: saved),
                       [PropertyOwner(personId: 1, share: 25), PropertyOwner(personId: 2, share: 75)])
        XCTAssertEqual(PropertyOwner.owners(from: [1: "", 2: "100"], saved: saved), [PropertyOwner(personId: 2, share: 100)])
        XCTAssertEqual(PropertyOwner.owners(from: [1: "33.3333", 2: "50", 3: " 16.6667 "], saved: thirds),
                       [PropertyOwner(personId: 1, share: 100.0 / 3), PropertyOwner(personId: 2, share: 50), PropertyOwner(personId: 3, share: 16.6667)])
        // A first owner with nothing saved before is written.
        XCTAssertEqual(PropertyOwner.owners(from: [1: "100"], saved: []), [PropertyOwner(personId: 1, share: 100)])
    }

    /// The decimals survive the database too: what the sheet would save comes back the same.
    func testTheStoreKeepsTheDecimals() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspo-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let a = try await store.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        let b = try await store.add("people", ["name": "Made Up Two", "label": "Mother"], label: "made up")
        let house = try await store.add("properties", ["name": "Made Up House", "kind": "house"], label: "made up")
        try await store.setPropertyOwners(house, owners: [PropertyOwner(personId: a, share: 12.5), PropertyOwner(personId: b, share: 87.5)])
        let all = try await store.properties()
        let saved = try XCTUnwrap(all.first { $0.id == house }?.owners)
        XCTAssertEqual(Set(saved), [PropertyOwner(personId: a, share: 12.5), PropertyOwner(personId: b, share: 87.5)])
        XCTAssertNil(PropertyOwner.owners(from: PropertyOwner.boxes(for: saved), saved: saved))
        await engine.stop()
    }
}
