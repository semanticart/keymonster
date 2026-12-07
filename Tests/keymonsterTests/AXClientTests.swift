import AppKit
import XCTest
@testable import keymonster

final class AXClientTests: XCTestCase {
    func testValidatedFrameRejectsNonFiniteAndNegativeSizes() {
        let size = CGSize(width: 10, height: 10)
        XCTAssertNil(AXClient.validatedFrame(origin: CGPoint(x: CGFloat.nan, y: 0), size: size))
        XCTAssertNil(AXClient.validatedFrame(origin: CGPoint(x: 0, y: CGFloat.infinity), size: size))
        XCTAssertNil(AXClient.validatedFrame(origin: .zero, size: CGSize(width: CGFloat.infinity, height: 10)))
        XCTAssertNil(AXClient.validatedFrame(origin: .zero, size: CGSize(width: -1, height: 10)))
        XCTAssertNil(AXClient.validatedFrame(origin: .zero, size: CGSize(width: 10, height: -0.1)))

        let valid = AXClient.validatedFrame(origin: CGPoint(x: -100, y: 20), size: CGSize(width: 0, height: 50))
        XCTAssertEqual(valid, CGRect(x: -100, y: 20, width: 0, height: 50))
    }

    func testIsOwnProcessDetectsCurrentApplication() {
        XCTAssertTrue(AXClient.isOwnProcess(.current))
        XCTAssertNil(AXClient.application(.current))
    }
}
