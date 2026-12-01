import XCTest

@testable import G2Protocol

final class DisplayStateTests: XCTestCase {
    private func incoming(_ service: UInt8, _ hex: String) -> Frame {
        Frame(arm: .right, sync: 0, service: service, flag: 0, payload: [UInt8](hex: hex)!, crcOK: true)
    }

    func testNavigationBytesMatchThePCApp() {
        XCTAssertEqual(Messages.navCommand(0, 9).hex, "080010091a00")
        XCTAssertEqual(Messages.navCommand(5, 11).hex, "0805100b1a00")
        XCTAssertEqual(Messages.navCommand(12, 10).hex, "080c100a1a00")
    }

    func testPageLifecycle() {
        var state = DisplayState()
        state.noteIncoming(incoming(Service.evenHub, "080110072200"))  // create acknowledged
        XCTAssertTrue(state.pageExists)
        state.noteIncoming(incoming(Service.evenHub, "08026a061a0408072800"))  // system exit
        XCTAssertFalse(state.pageExists)
        state.noteIncoming(incoming(Service.evenHub, "0808102b42020806"))  // rebuild done (6)
        XCTAssertTrue(state.pageExists)
        state.noteOutgoing(service: Service.evenHub, payload: Messages.shutdownPage(3))
        XCTAssertFalse(state.pageExists)
    }

    func testNavigationLifecycle() {
        var state = DisplayState()
        state.noteOutgoing(service: Service.navigation, payload: Messages.navCommand(5, 11))
        XCTAssertTrue(state.navActive)
        state.noteIncoming(incoming(Service.navigation, "080d1003"))  // the glasses closed it
        XCTAssertFalse(state.navActive)
        state.noteOutgoing(service: Service.navigation, payload: Messages.navCommand(5, 12))
        state.noteOutgoing(service: Service.navigation, payload: Messages.navCommand(12, 13))
        XCTAssertFalse(state.navActive)
    }

    func testATextUpdateToAClosedPageDoesNotReviveIt() {
        var state = DisplayState()
        state.noteIncoming(incoming(Service.evenHub, "0806102c52020809"))  // text reply, code 9
        XCTAssertFalse(state.pageExists)
    }
}
