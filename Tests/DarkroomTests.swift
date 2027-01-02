import XCTest
@testable import Glance

final class DarkroomTests: XCTestCase {
    func testZoomStaysOnThePicture() {
        XCTAssertEqual(PhotoZoom(scale: 2, x: 0, y: 1).held(), PhotoZoom(scale: 2, x: 0.25, y: 0.75))
        XCTAssertEqual(PhotoZoom(scale: 0.3, x: 0.1, y: 0.9).held(), PhotoZoom())
        XCTAssertEqual(PhotoZoom(scale: 99).held().scale, PhotoZoom.most)
    }

    func testTheLargestFace() {
        let z = PhotoZoom.face([[0.1, 0.1, 0.15, 0.15], [0.4, 0.4, 0.6, 0.55], [0.5, 0.5, 0.4, 0.4], [1]])!
        XCTAssertEqual(z.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(z.scale, 2.25, accuracy: 0.001)
        XCTAssertNil(PhotoZoom.face([]))
        XCTAssertNil(PhotoZoom.face(nil))
    }

    func testTheServersAnswer() throws {
        let raw = #"{"left":1,"done":2,"spares":3,"spareSize":9000000000,"series":[{"id":"a","taken":"2026-12-01T10:00:00Z","best":"p","sure":true,"photos":[{"id":"p","size":5,"faces":[[0.1,0.2,0.3,0.4]]},{"id":"q","size":7,"note":"Blurred"}]}]}"#
        let s = try APIClient.decode(DarkroomState.self, from: Data(raw.utf8))
        XCTAssertEqual(s.series[0].spareSize(keeping: ["p"]), 7)
        XCTAssertEqual(s.series[0].photos[1].note, "Blurred")
    }
}
