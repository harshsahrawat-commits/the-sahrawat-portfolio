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
        XCTAssertEqual(c.categorize(description: "TRF TO FIXED DEPOSIT XXXXXXXX4521", direction: "out").category, "Investments")
    }

    /// Insurers' premium notices are money mail even when the sender sent only one email.
    func testInsurersAreMoneySenders() {
        XCTAssertTrue(MailService.looksMoney(address: "service@hdfclife.com", subjects: ["Premium received - thank you"]))
        XCTAssertTrue(MailService.looksMoney(address: "renewals@starhealth.in", subjects: ["Your policy renewal"]))
    }

    func testSampleMarkersAreFoundEvenWhenAScanMisreadsAZero() {
        XCTAssertEqual(SampleReader.marker(in: "This is a made-up sample document (sample 06)."), 6)
        XCTAssertEqual(SampleReader.marker(in: "This is a made-up sample document (sample O6)."), 6)
        XCTAssertNil(SampleReader.marker(in: "A real statement with no marker"))
    }
}
