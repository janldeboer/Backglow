import XCTest
@testable import BackglowCore

final class BaudRateSearchTests: XCTestCase {
    func testTriesTheOtherFirmwareRateAfterTheConfiguredOne() {
        let steps = BaudRateSearch.schedule(configured: 230_400)
        XCTAssertEqual(steps.prefix(3).map(\.baudRate), [230_400, 230_400, 230_400])
        XCTAssertEqual(steps.dropFirst(3).dropLast().map(\.baudRate), [250_000, 250_000])
        XCTAssertEqual(steps.last, .init(delay: 4.6, baudRate: 230_400, action: .giveUp))
        XCTAssertEqual(steps.map(\.delay), steps.map(\.delay).sorted())
    }

    func testOlderSketchRateFallsBackAfterBothFirmwareRates() {
        let steps = BaudRateSearch.schedule(configured: 115_200)
        XCTAssertEqual(Set(steps.filter { $0.action == .probe }.map(\.baudRate)), [115_200, 230_400, 250_000])
        XCTAssertEqual(steps.last?.baudRate, 115_200)
        XCTAssertEqual(steps.last?.action, .giveUp)
    }
}
