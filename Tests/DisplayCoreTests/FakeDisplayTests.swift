import XCTest
@testable import DisplayCore

final class DisplayCorePlaceholderTests: XCTestCase {
    func testFakeDisconnectKeepsMain() {
        let f = FakeDisplaySystem()
        XCTAssertFalse(f.disconnect(1))
        XCTAssertTrue(f.disconnect(2))
        XCTAssertTrue(f.reconnect(uuid: "DELL"))
    }
}
