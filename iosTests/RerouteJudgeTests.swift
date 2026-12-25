import XCTest
@testable import Navil

final class RerouteJudgeTests: XCTestCase {
    private func firstHit(_ judge: RerouteJudge, off: Double, gap: Double, uTurn: Double? = nil) -> (Int, RerouteJudge.Reason)? {
        var judge = judge
        for second in 0..<60 {
            let fix = RerouteJudge.Fix(time: Date(timeIntervalSince1970: Double(second)), offRoute: off, accuracy: 8,
                                       mps: 4.5, headingGap: gap, metresToUTurn: uTurn)
            if let reason = judge.check(fix) { return (second, reason) }
        }
        return nil
    }

    func testReasons() {
        XCTAssertNil(firstHit(RerouteJudge(baseMetres: 25), off: 8, gap: 10))
        XCTAssertEqual(firstHit(RerouteJudge(baseMetres: 25), off: 20, gap: 90)?.1, .turnedOff)
        XCTAssertEqual(firstHit(RerouteJudge(baseMetres: 25), off: 5, gap: 175)?.1, .wrongWay)
        XCTAssertEqual(firstHit(RerouteJudge(baseMetres: 25), off: 70, gap: 10)?.1, .away)
        XCTAssertNil(firstHit(RerouteJudge(baseMetres: 25), off: 5, gap: 175, uTurn: 30))
    }

    func testPathBesideTheRoadDoesNotLoop() {
        var judge = RerouteJudge(baseMetres: 25)
        judge.succeeded(at: Date(timeIntervalSince1970: -60), startGap: 35)
        XCTAssertNil(firstHit(judge, off: 38, gap: 5))
    }
}
