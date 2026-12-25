import XCTest
@testable import Navil

/// Same cases as android/app/src/test/.../data/SharedPlaceTest.kt.
final class SharedPlaceTests: XCTestCase {

    func testPrefersPinOverCamera() {
        let place = SharedPlaceParser.parseLink(
            "https://www.google.com/maps/place/Monumen+Nasional/@-6.2,106.9,17z/data=!3d-6.1753924!4d106.8271528"
        )
        XCTAssertEqual(place.name, "Monumen Nasional")
        XCTAssertEqual(place.coordinate?.latitude, -6.1753924)
        XCTAssertEqual(place.coordinate?.longitude, 106.8271528)
    }

    func testReadsCoordinateSearch() {
        let place = SharedPlaceParser.parseLink("https://www.google.com/maps/search/-6.1753924,+106.8271528")
        XCTAssertNil(place.name)
        XCTAssertEqual(place.coordinate?.latitude, -6.1753924)
    }

    func testFollowsShortLinkAndKeepsSharedTitle() async {
        let resolver = SharedPlaceResolver { _ in "https://maps.google.com/maps?q=Jl.+Medan+Merdeka&ftid=0x2e:0x3d" }
        let place = await resolver.resolve("Monas\nhttps://maps.app.goo.gl/abc")
        XCTAssertEqual(place.name, "Monas")
        XCTAssertNil(place.coordinate)
    }

    func testDoesNotRequestForeignHosts() async {
        let resolver = SharedPlaceResolver { link in
            XCTFail("requested \(link)")
            return nil
        }
        let place = await resolver.resolve("https://example.com/?q=-6.1,106.8")
        XCTAssertNil(place.name)
        XCTAssertNil(place.coordinate)
    }

    func testDirectionsUseLastStop() {
        let place = SharedPlaceParser.parseLink(
            "https://www.google.com/maps/dir/25.0340,121.5645/Taipei+Main/@25.05,121.52,15z/data=!4m9!1m2!2m2!1d121.52!2d25.05!1m5!1m1!1s0x1!2m2!1d121.5170!2d25.0478!3e2"
        )
        XCTAssertEqual(place.name, "Taipei Main")
        XCTAssertEqual(place.coordinate?.latitude, 25.0478)
        XCTAssertEqual(place.coordinate?.longitude, 121.5170)
    }
}
