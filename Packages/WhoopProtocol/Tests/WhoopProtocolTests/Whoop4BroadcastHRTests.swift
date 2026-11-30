import XCTest
@testable import WhoopProtocol

final class Whoop4BroadcastHRTests: XCTestCase {
    func testEnableAndDisableMatchCapturedWhoop4Frames() {
        XCTAssertEqual(WhoopCommand.toggleGenericHRProfile.frame(seq: 8, payload: Whoop4BroadcastHR.payload(enabled: true)),
                       [0xaa, 0x08, 0x00, 0xa8, 0x23, 0x08, 0x0e, 0x01, 0x6c, 0x93, 0x54, 0x74])
        XCTAssertEqual(WhoopCommand.toggleGenericHRProfile.frame(seq: 7, payload: Whoop4BroadcastHR.payload(enabled: false)),
                       [0xaa, 0x08, 0x00, 0xa8, 0x23, 0x07, 0x0e, 0x00, 0xc7, 0xe4, 0x0f, 0x08])
    }

    func testEnableRequiresOptInAndDisableRemainsAvailable() {
        XCTAssertTrue(Whoop4BroadcastHR.allowsWrite(payload: [1], enabledInPreferences: true))
        XCTAssertFalse(Whoop4BroadcastHR.allowsWrite(payload: [1], enabledInPreferences: false))
        XCTAssertTrue(Whoop4BroadcastHR.allowsWrite(payload: [0], enabledInPreferences: false))
        for payload: [UInt8] in [[], [2], [0, 1], [1, 0]] {
            XCTAssertFalse(Whoop4BroadcastHR.allowsWrite(payload: payload, enabledInPreferences: true))
        }
    }
}
