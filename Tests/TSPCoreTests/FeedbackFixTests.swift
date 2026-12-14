import XCTest
@testable import TSPCore

/// Fixes for what the made-up household's end-to-end run turned up. All values are made up.
final class FeedbackFixTests: XCTestCase {
    /// An SBI alert says "SBI", the statement says "State Bank of India": the same bank, so the same account.
    func testInstitutionNamesAreMatchedHoweverWritten() {
        XCTAssertEqual(Classifier.canonical("State Bank of India"), "SBI")
        XCTAssertEqual(Classifier.canonical("SBI"), "SBI")
        XCTAssertEqual(Classifier.canonical("Zerodha Broking Limited"), "Zerodha")
        XCTAssertEqual(Classifier.canonical("Kotak Mahindra Bank Ltd"), "Kotak Mahindra Bank")
        XCTAssertNil(Classifier.canonical("SBI Mutual Fund"), "a fund house is not the bank")
        XCTAssertNil(Classifier.canonical(""))
    }

    func testSpendingCategoriesFromTheSampleRun() {
        let c = Categorizer(rules: [])
        XCTAssertEqual(c.categorize(description: "TRF TO CURRENT A/C 1234", direction: "out").category, "Other", "CURRENT is not rent")
        XCTAssertEqual(c.categorize(description: "UPI/CR/412345678901/AMIT VERMA/ICIC/Flat rent", direction: "in").category, "Rent received")
        XCTAssertEqual(c.categorize(description: "UPI-MANOJ KUMAR-UTIB0000123-FLAT RENT", direction: "out").category, "Rent")
        XCTAssertEqual(c.categorize(description: "FROM PARENTS FOR BOOKS", direction: "in").category, "Other income", "PARENTS is not rent")
        XCTAssertEqual(c.categorize(description: "TO TRANSFER-UPI/DR/412345678901/MOTHER DAIRY/YESB/Milk", direction: "out").category, "Groceries")
        XCTAssertEqual(c.categorize(description: "CRED CLUB CREDIT CARD BILL HDFC", direction: "out").category, "Card bills")
        XCTAssertEqual(c.categorize(description: "AIRTEL POSTPAID BILL BBPS", direction: "out").category, "Phone and internet")
        XCTAssertEqual(c.categorize(description: "TO TRANSFER-UHBVN ELECTRICITY BILL BBPS", direction: "out").category, "Bills")
        // Was "Investments" until Harsh's answer on issue #143 (14 December 2026, "2. A"): opening a fixed deposit is
        // neither spending nor income.
        XCTAssertEqual(c.categorize(description: "TRF TO FIXED DEPOSIT XXXXXXXX4521", direction: "out").category, "Fixed deposit")
    }

    /// Insurers' premium notices are money mail even when the sender sent only one email.
    func testInsurersAreMoneySenders() {
        XCTAssertTrue(MailService.looksMoney(address: "service@hdfclife.com", subjects: ["Premium received - thank you"]))
        XCTAssertTrue(MailService.looksMoney(address: "renewals@starhealth.in", subjects: ["Your policy renewal"]))
    }

    /// A debug run may use a throwaway folder (in-memory keychain, no lock) only if it is not the real data.
    func testDebugRunsNeverTreatTheRealFolderAsThrowaway() {
        let real = AppPaths(root: URL(fileURLWithPath: "/Users/someone/Library/Application Support/TSP", isDirectory: true))
        XCTAssertNil(ThrowawayRun.dataFolder(environment: [:], real: real), "no folder asked for: the real app")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": ""], real: real))
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": real.root.path], real: real), "the real folder")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": real.root.path + "/"], real: real), "the real folder, written with a slash")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": real.root.path + "/db"], real: real), "inside the real folder")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": real.root.path + "/../TSP"], real: real), "the real folder by another path")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": real.root.path + " Sample"], real: real), "the real sample folder")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": "/Users/someone/Library"], real: real), "a folder holding the real one")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": "/"], real: real), "the whole disk")
        XCTAssertNil(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": "/users/someone/library/application support/tsp sample"], real: real),
                     "the real sample folder in other letters: the Mac's disk ignores case")
        XCTAssertEqual(ThrowawayRun.dataFolder(environment: ["TSP_DATA_DIR": "/tmp/tsp-shots"], real: real)?.root.lastPathComponent, "tsp-shots")
    }

    /// Clearing backup leftovers touches only this data folder's own cache, never the shared temporary folder.
    func testBackupLeftoversAreClearedOnlyInTheOwnFolder() throws {
        let root = URL(fileURLWithPath: "/tmp/tspb-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let paths = AppPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }
        let own = paths.cache.appendingPathComponent("backup-staging-made-up", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-backup-another-copy-\(UUID().uuidString.prefix(6))")
        try Data("made up".utf8).write(to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        BackupManager(server: PostgresServer(paths: paths), paths: paths, secrets: MemorySecretStore()).clearLeftovers()
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "another copy's file is left alone")
    }

    func testSampleMarkersAreFoundEvenWhenAScanMisreadsAZero() {
        XCTAssertEqual(SampleReader.marker(in: "This is a made-up sample document (sample 06)."), 6)
        XCTAssertEqual(SampleReader.marker(in: "This is a made-up sample document (sample O6)."), 6)
        XCTAssertNil(SampleReader.marker(in: "A real statement with no marker"))
    }
}
