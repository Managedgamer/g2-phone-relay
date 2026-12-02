// Builders and parsers for the G2 messages the phone relay uses.
// A port of g2/messages.py; tests compare every builder with the Python bytes.
// Every payload starts with field 1 = command and field 2 = "magic", a request
// number the glasses echo back in their reply.

import Foundation

enum Service {
    static let dashboard: UInt8 = 0x01
    static let notification: UInt8 = 0x04  // the glasses' own iPhone notification pop-ups
    static let navigation: UInt8 = 0x08
    static let settings: UInt8 = 0x09
    static let device: UInt8 = 0x80  // auth, heartbeat, time. DANGEROUS: only the builders below.
    static let evenHub: UInt8 = 0xE0  // pages, text, input events
}

enum Flag {
    static let plain: UInt8 = 0x00
    static let app: UInt8 = 0x20
}

struct TextBox {
    var id: Int
    var name: String  // 1-14 bytes, unique on the page
    var x = 0
    var y = 0
    var width = 576
    var height = 288
    var content = " "
    var captureEvents = false  // exactly one box per page

    func encoded() -> Proto {
        Proto()
            .varint(1, x)
            .varint(2, y)
            .varint(3, width)
            .varint(4, height)
            .varint(9, id)
            .text(10, name)
            .bool(11, captureEvents)
            .text(12, content.isEmpty ? " " : content)
    }
}

struct GlassesStatus: Equatable {
    var battery: Int?
    var charging: Bool
    var firmwareLeft: String?
    var firmwareRight: String?
    var wearDetection: Bool
}

struct InputEvent: Equatable {
    static let kinds: [Int: String] = [
        0: "click", 1: "scroll_up", 2: "scroll_down", 3: "double_click",
        4: "foreground_enter", 5: "foreground_exit", 6: "abnormal_exit", 7: "system_exit",
        8: "imu", 9: "long_press", 10: "long_press_release",
    ]
    static let sources: [Int: String] = [1: "right_temple", 2: "ring", 3: "left_temple"]
    static let pageGone: Set<String> = ["abnormal_exit", "system_exit"]

    var type: String
    var source: String?
    var boxID: Int?
    var boxName: String?
}

enum Messages {
    static let phoneAndroid = 4  // what the PC app sends; known to work

    // ---- 0x80 device: only the four commands known to be safe ----

    static func auth(_ magic: Int, phoneType: Int = phoneAndroid) -> [UInt8] {
        let body = Proto().bool(1, true).varint(2, phoneType)
        return Proto().varint(1, 4).varint(2, magic).message(3, body).bytes
    }

    static func pipeRole(_ magic: Int) -> [UInt8] {
        Proto().varint(1, 5).varint(2, magic).message(4, Proto().varint(1, 1)).bytes
    }

    static func baseHeartbeat(_ magic: Int) -> [UInt8] {
        Proto().varint(1, 14).varint(2, magic).message(13, Proto()).bytes
    }

    /// Local wall-clock time with the time zone folded in, like the PC app.
    static func timeSync(_ magic: Int, timestamp: Int? = nil) -> [UInt8] {
        let now = Date()
        let stamp =
            timestamp ?? Int(now.timeIntervalSince1970) + TimeZone.current.secondsFromGMT(for: now)
        let body = Proto().varint(1, stamp).varint(2, 0)
        return Proto().varint(1, 128).varint(2, magic).message(128, body).bytes
    }

    // ---- 0x04 the glasses' own notification pop-ups (from iOS) ----

    /// NOTIFICATION_CTRL: {3: {1 on, 2 pop up, 3 seconds, 5 do-not-disturb}}. The PC
    /// turns the pop-ups off while its own banners run; the phone turns them back on.
    static func notificationSettings(
        _ magic: Int, enabled: Bool = true, autoDisplay: Bool = true, seconds: Int = 5,
        doNotDisturb: Bool = false
    ) -> [UInt8] {
        let body = Proto().bool(1, enabled).bool(2, autoDisplay).varint(3, seconds)
            .bool(5, doNotDisturb)
        return Proto().varint(1, 1).varint(2, magic).message(3, body).bytes
    }

    // ---- 0x09 settings ----

    static func statusQuery(_ magic: Int) -> [UInt8] {
        Proto().varint(1, 2).varint(2, magic).message(4, Proto().varint(1, 1)).bytes
    }

    static func parseStatus(_ payload: [UInt8]) -> GlassesStatus? {
        guard let fields = try? decodeProto(payload), fields.int(1) == 2,
            let body = fields.data(4), let s = try? decodeProto(body),
            s.int(12) != nil || s.data(5) != nil
        else { return nil }
        return GlassesStatus(
            battery: s.int(12), charging: (s.int(13) ?? 0) != 0,
            firmwareLeft: s.string(5), firmwareRight: s.string(6),
            wearDetection: (s.int(10) ?? 0) != 0)
    }

    // ---- 0x01 dashboard: the "app launch" prelude ----

    static func appLaunch(_ magic: Int) -> [UInt8] {
        let inner = Proto().varint(1, 0, always: true).varint(2, 0, always: true)
        let nested = Proto().message(3, Proto().message(2, Proto().message(2, inner)))
        return Proto().varint(1, 2).varint(2, magic).message(4, nested).bytes
    }

    // ---- 0xE0 EvenHub pages ----

    private static func page(_ boxes: [TextBox]) -> Proto {
        precondition((1...8).contains(boxes.count), "a page holds 1-8 text boxes")
        precondition(boxes.filter(\.captureEvents).count == 1, "exactly one box captures events")
        var page = Proto().varint(1, boxes.count)
        for box in boxes { page = page.message(3, box.encoded()) }
        return page
    }

    static func createPage(_ magic: Int, _ boxes: [TextBox]) -> [UInt8] {
        Proto().varint(1, 0, always: true).varint(2, magic).message(3, page(boxes)).bytes
    }

    static func rebuildPage(_ magic: Int, _ boxes: [TextBox]) -> [UInt8] {
        Proto().varint(1, 7).varint(2, magic).message(7, page(boxes)).bytes
    }

    static func updateText(_ magic: Int, boxID: Int, boxName: String, content: String) -> [UInt8] {
        let text = content.isEmpty ? " " : content
        let body = Proto()
            .varint(1, boxID)
            .text(2, boxName)
            .varint(4, text.utf8.count)
            .text(5, text)
        return Proto().varint(1, 5).varint(2, magic).message(9, body).bytes
    }

    static func shutdownPage(_ magic: Int, exitMode: Int = 0) -> [UInt8] {
        Proto().varint(1, 9).varint(2, magic).message(11, Proto().varint(1, exitMode)).bytes
    }

    static func evenHubHeartbeat(_ magic: Int) -> [UInt8] {
        Proto().varint(1, 12).varint(2, magic).message(14, Proto()).bytes
    }

    // ---- 0x08 Even's navigation screen (the PC drives it; the phone keeps it alive) ----

    /// Heartbeat (0), start (5) or exit (12): no body, plus the empty field 3 Even's app sends.
    static func navCommand(_ command: Int, _ magic: Int) -> [UInt8] {
        Proto().varint(1, command, always: true).varint(2, magic).message(3, Proto()).bytes
    }

    // ---- Parsing ----

    /// (command, magic) of any payload; either can be nil.
    static func header(_ payload: [UInt8]) -> (command: Int?, magic: Int?) {
        guard let fields = try? decodeProto(payload) else { return (nil, nil) }
        return (fields.int(1), fields.int(2))
    }

    /// An EvenHub command-2 event (tap, swipe, ring, system), or nil.
    static func parseInputEvent(_ payload: [UInt8]) -> InputEvent? {
        guard let fields = try? decodeProto(payload), fields.int(1) == 2,
            let eventBytes = fields.data(13), let event = try? decodeProto(eventBytes)
        else { return nil }
        if let systemBytes = event.data(3), let s = try? decodeProto(systemBytes) {
            let kind = s.int(1) ?? 0
            return InputEvent(
                type: InputEvent.kinds[kind] ?? "unknown_\(kind)",
                source: s.int(2).flatMap { InputEvent.sources[$0] })
        }
        if let textBytes = event.data(2), let t = try? decodeProto(textBytes) {
            let kind = t.int(3) ?? 0
            return InputEvent(
                type: InputEvent.kinds[kind] ?? "unknown_\(kind)", source: nil,
                boxID: t.int(1), boxName: t.string(2))
        }
        return InputEvent(type: "unknown", source: nil)
    }

    /// The status code in a page reply (create 0, rebuild 6, text 8, ...), if any.
    static func replyCode(_ payload: [UInt8]) -> Int? {
        guard let fields = try? decodeProto(payload) else { return nil }
        for field in fields.keys.sorted() where field > 2 {
            if let body = fields.data(field), let inner = try? decodeProto(body),
                let code = inner.int(1)
            {
                return code
            }
        }
        return nil
    }
}

extension Array where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self = bytes
    }
}
