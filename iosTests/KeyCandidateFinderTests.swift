import XCTest
@testable import Navil

final class KeyCandidateFinderTests: XCTestCase {
    func testRanksPairingKeyAheadOfTokens() {
        let token = "0123456789abcdef0123456789abcdef", key = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        var finder = KeyCandidateFinder()
        finder.scan(Data("{\"token\":\"\(token)\",\"detail\":\"{\\\"encrypt_key\\\":\\\"\(key.uppercased())\\\"}\"}".utf8), source: "a.db")
        XCTAssertEqual(finder.keys, [key, token])
    }
}
