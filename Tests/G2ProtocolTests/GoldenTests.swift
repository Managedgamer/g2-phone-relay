// Every builder must produce exactly the bytes the working Python app sends.
// Expected values were printed by the Python code (g2/messages.py, g2/framing.py)
// on 2026-12-01.

import XCTest

@testable import G2Protocol

final class GoldenTests: XCTestCase {
    let hud = [
        TextBox(
            id: 1, name: "clock", x: 8, y: 4, width: 420, height: 32,
            content: "12:41 AM   Tue Dec 1", captureEvents: true),
        TextBox(id: 2, name: "status", x: 496, y: 4, width: 80, height: 32, content: "89%"),
        TextBox(id: 3, name: "info", x: 8, y: 252, width: 560, height: 32, content: "Cloudy 7°"),
    ]

    func testDeviceMessages() {
        XCTAssertEqual(Messages.auth(1).hex, "080410011a0408011004")
        XCTAssertEqual(Messages.pipeRole(2).hex, "0805100222020801")
        XCTAssertEqual(Messages.baseHeartbeat(3).hex, "080e10036a00")
        XCTAssertEqual(
            Messages.timeSync(4, timestamp: 1_764_547_200).hex, "08800110048208060880b5b3c906")
    }

    func testSettingsAndLaunch() {
        XCTAssertEqual(Messages.statusQuery(5).hex, "0802100522020801")
        XCTAssertEqual(Messages.appLaunch(6).hex, "08021006220a1a081206120408001000")
    }

    func testNotificationPopups() {  // g2/messages.py notification_settings, 2026-12-02
        XCTAssertEqual(
            Messages.notificationSettings(42, autoDisplay: false).hex, "0801102a1a0408011805")
        XCTAssertEqual(
            Messages.notificationSettings(42, autoDisplay: true).hex, "0801102a1a06080110011805")
    }

    func testPages() {
        let page =
            "6808031a2a0808100418a403202048015205636c6f636b5801621431323a343120414d2020205475652044"
            + "656320311a1808f0031004185020204802520673746174757362033839251a1e080810fc0118b00420204803"
            + "5204696e666f620a436c6f7564792037c2b0"
        XCTAssertEqual(Messages.createPage(7, hud).hex, "080010071a" + page)
        XCTAssertEqual(Messages.rebuildPage(8, hud).hex, "080710083a" + page)
        XCTAssertEqual(
            Messages.updateText(9, boxID: 1, boxName: "clock", content: "1:05 PM").hex,
            "080510094a1408011205636c6f636b20072a07313a303520504d")
        XCTAssertEqual(Messages.shutdownPage(10).hex, "0809100a5a00")
        XCTAssertEqual(Messages.evenHubHeartbeat(11).hex, "080c100b7200")
    }

    func testCRC() {
        XCTAssertEqual(Framing.crc16(Array("123456789".utf8)), 0x29B1)
    }

    func testOneFragment() {
        let payload = Messages.updateText(9, boxID: 1, boxName: "clock", content: "1:05 PM")
        let packets = Framing.packets(sync: 5, service: 0xE0, payload: payload, flag: 0x20)
        XCTAssertEqual(
            packets.map(\.hex),
            ["aa21051c0101e020080510094a1408011205636c6f636b20072a07313a303520504d0a1b"])
    }

    func testThreeFragmentsAndReassembly() {
        let payload = Array((0..<512).map { UInt8($0 & 0xFF) })
        let packets = Framing.packets(sync: 7, service: 0xE0, payload: payload, flag: 0x20)
        XCTAssertEqual(packets.count, 3)
        XCTAssertEqual(Array(packets[0].prefix(8)).hex, "aa2107e60301e020")
        XCTAssertEqual(Array(packets[1].prefix(8)).hex, "aa2107e60302e020")
        XCTAssertEqual(Array(packets[2].prefix(8)).hex, "aa2107360303e020")
        XCTAssertEqual(Array(packets[2].suffix(2)).hex, "ee56")

        let reassembler = Reassembler(arm: .right)
        XCTAssertNil(reassembler.feed(packets[0]))
        XCTAssertNil(reassembler.feed(packets[1]))
        let frame = reassembler.feed(packets[2])
        XCTAssertEqual(frame?.payload, payload)
        XCTAssertEqual(frame?.crcOK, true)
        XCTAssertEqual(frame?.service, 0xE0)
    }

    func testParseStatus() {
        // Sent unprompted by the glasses on 2026-11-30.
        let payload = [UInt8](
            hex: "080210d00322221064180620022a08322e342e302e32343208322e342e302e32343801401e50016059")!
        let status = Messages.parseStatus(payload)
        XCTAssertEqual(status?.battery, 89)
        XCTAssertEqual(status?.firmwareRight, "2.4.0.24")
        XCTAssertNil(Messages.parseStatus(Messages.statusQuery(5)))
    }

    func testParseEvents() {
        let doubleTap = [UInt8](hex: "08026a0d120b08011205636c6f636b1803")!
        XCTAssertEqual(
            Messages.parseInputEvent(doubleTap),
            InputEvent(type: "double_click", source: nil, boxID: 1, boxName: "clock"))
        let ringClick = [UInt8](hex: "08026a061a0408001002")!
        XCTAssertEqual(
            Messages.parseInputEvent(ringClick), InputEvent(type: "click", source: "ring"))
        let systemExit = [UInt8](hex: "08026a061a0408072800")!  // real, 2026-12-01
        XCTAssertEqual(Messages.parseInputEvent(systemExit)?.type, "system_exit")
    }

    func testHeader() {
        let (command, magic) = Messages.header(Messages.evenHubHeartbeat(11))
        XCTAssertEqual(command, 12)
        XCTAssertEqual(magic, 11)
        XCTAssertEqual(Messages.replyCode([UInt8](hex: "0808102b42020806")!), 6)  // rebuild ok
        XCTAssertEqual(Messages.replyCode([UInt8](hex: "0806102c52020809")!), 9)  // text: no page
    }
}
