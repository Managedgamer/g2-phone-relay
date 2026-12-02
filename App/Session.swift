// The display session and the HUD, the phone-side twin of g2/glasses.py and
// apps/hud.py, plus the handover to the PC (g2/relay.py).
//
// The phone always owns the link: logins, and the heartbeats every 5 s that keep
// whatever is on the lens alive (our HUD page, the PC's page, or Even's navigation
// screen the PC opened). When a PC app runs with --relay, the PC takes the display
// and sends the payloads; the phone frames them and forwards everything the
// glasses say. When the PC goes away, the phone's own HUD comes back.
//
// Measured on the glasses (2026-12-01, tools/link_tests.py on the PC):
//  - without heartbeats the glasses close the page after ~15 s;
//  - the right arm alone was unstable, so we connect and log in on both.

import CoreLocation
import Foundation

final class Session: ObservableObject {
    @Published private(set) var lines: [String] = ["", "", ""]
    @Published private(set) var status = "Waiting for the glasses"
    @Published private(set) var battery: Int?
    @Published private(set) var logLines: [String] = []
    @Published private(set) var remote = false  // the PC has the display
    @Published private(set) var ringStatus = "off"

    let link = GlassesLink()
    let keepAlive = KeepAlive()
    let weather = WeatherService()
    let pc = PCLink()
    let calls = CallWatcher()
    let ringLink = RingLink()  // the R1 ring's own link (battery, health), driven by the PC
    let replies = ReplySender()  // replies to texts, sent by the user's Shortcut
    var use24Hour: Bool { UserDefaults.standard.bool(forKey: "clock24") }
    var pcCode: String { UserDefaults.standard.string(forKey: "pcCode") ?? "" }

    private var magic = 0
    private var waiters: [String: ([UInt8]?) -> Void] = [:]
    private var loggedIn: Set<Arm> = []
    private var starting = false
    private var sessionReady = false
    private var display = DisplayState()
    private var hud = HudPage.none
    private var hudPausedUntil = Date.distantPast
    private var shown: [Int: String] = [:]
    private var full = true
    private var infoIndex = 0
    private var toast = ""
    private var toastUntil = Date.distantPast
    private var tick = 0
    private var timer: Timer?

    private enum HudPage { case none, creating, shown }

    static let clock = TextBox(
        id: 1, name: "clock", x: 8, y: 4, width: 420, height: 32, captureEvents: true)
    static let statusBox = TextBox(id: 2, name: "status", x: 496, y: 4, width: 80, height: 32)
    static let info = TextBox(id: 3, name: "info", x: 8, y: 252, width: 560, height: 32)
    static let infoKinds = ["weather", "help"]

    init() {
        link.log = { [weak self] in self?.log($0) }
        keepAlive.log = { [weak self] in self?.log($0) }
        weather.log = { [weak self] in self?.log($0) }
        pc.log = { [weak self] in self?.log($0) }
        link.onFrame = { [weak self] in self?.handle($0) }
        link.onAudio = { [weak self] arm, data in self?.forwardAudio(arm, data) }
        link.onArmReady = { [weak self] in self?.armReady($0) }
        link.onArmLost = { [weak self] in self?.armLost($0) }
        keepAlive.onLocation = { [weak self] in self?.locationChanged($0) }
        pc.onOpen = { [weak self] in self?.sayHello() }
        pc.onMessage = { [weak self] in self?.fromPC($0) }
        pc.onClose = { [weak self] in self?.pcGone() }
        ringLink.log = { [weak self] in self?.log($0) }
        ringLink.onState = { [weak self] state, detail in self?.ringChanged(state, detail) }
        ringLink.onData = { [weak self] in self?.forwardRing($0) }
        calls.onRinging = { [weak self] in self?.callRinging() }
        calls.onOver = { [weak self] in self?.callOver() }
        replies.log = { [weak self] in self?.log($0) }
        replies.askPermission()
        keepAlive.start()
        pc.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.everySecond()
        }
    }

    func log(_ text: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        logLines.append("\(stamp)  \(text)")
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        print(text)
    }

    func forgetGlasses() {
        loggedIn.removeAll()
        sessionReady = false
        hud = .none
        display = DisplayState()
        link.forgetAndRescan()
    }

    // MARK: - Session start

    private func armReady(_ arm: Arm) {
        if sessionReady {
            if arm == .right {
                // The right arm came back: log in again and rebuild the page.
                sessionReady = false
                loggedIn.removeAll()
                startSession()
            } else {
                login(.left) { [weak self] in self?.reportState() }
            }
            return
        }
        // Give the other arm a moment to connect too, then start.
        DispatchQueue.main.asyncAfter(deadline: .now() + (arm == .right ? 3 : 0.5)) {
            [weak self] in self?.startSession()
        }
    }

    private func armLost(_ arm: Arm) {
        loggedIn.remove(arm)
        if arm == .right {
            sessionReady = false
            hud = .none
            display = DisplayState()  // after a reconnect the glasses start fresh
            status = "Right arm lost; reconnecting"
        }
        reportState()
    }

    private func startSession() {
        guard !starting, !sessionReady, link.isReady(.right) else { return }
        starting = true
        status = "Logging in"
        let arms = Arm.allCases.filter { link.isReady($0) }  // left first, like the PC app
        loginAll(arms) { [weak self] in
            guard let self else { return }
            self.send(.right, Service.device, Messages.pipeRole(self.nextMagic()))
            self.after(0.2) {
                self.send(.right, Service.device, Messages.timeSync(self.nextMagic()))
                self.after(0.2) {
                    let launch = Messages.appLaunch(self.nextMagic())
                    self.request(.right, Service.dashboard, launch, flag: Flag.app, wait: 2) {
                        reply in
                        self.log("App launch: \(reply == nil ? "no reply" : "ok")")
                        self.starting = false
                        self.sessionReady = true
                        self.hud = .none
                        self.status = self.remote ? "Connected; the PC has the display" : "Connected"
                        self.requestStatus()
                        self.reportState()
                    }
                }
            }
        }
    }

    private func loginAll(_ arms: [Arm], then done: @escaping () -> Void) {
        guard let arm = arms.first else { return done() }
        login(arm) { [weak self] in
            self?.after(0.2) { self?.loginAll(Array(arms.dropFirst()), then: done) }
        }
    }

    private func login(_ arm: Arm, then done: @escaping () -> Void) {
        request(arm, Service.device, Messages.auth(nextMagic()), flag: Flag.plain, wait: 5) {
            [weak self] reply in
            self?.log("\(arm.rawValue) arm login: \(reply == nil ? "no reply" : "ok")")
            if reply != nil { self?.loggedIn.insert(arm) }
            done()
        }
    }

    // MARK: - Every second: heartbeats, HUD, status

    private func everySecond() {
        tick += 1
        guard sessionReady else { return }
        // Heartbeats every 5 s for whatever is on the lens, whoever put it there.
        if tick % 5 == 0 {
            if display.navActive {
                send(.right, Service.navigation, Messages.navCommand(0, nextMagic()), flag: Flag.app)
            } else if display.pageExists {
                send(.right, Service.evenHub, Messages.evenHubHeartbeat(nextMagic()), flag: Flag.app)
            }
        }
        if tick % 5 == 2 || tick % 5 == 3 {
            let arm: Arm = tick % 5 == 2 ? .right : .left
            if loggedIn.contains(arm) {
                send(arm, Service.device, Messages.baseHeartbeat(nextMagic()))
            }
        }
        if tick % 60 == 30 { requestStatus() }
        render()
    }

    private func requestStatus() {
        send(.right, Service.settings, Messages.statusQuery(nextMagic()), flag: Flag.app)
    }

    // MARK: - The HUD

    private func texts(now: Date) -> [Int: String] {
        let time = formatTime(now)
        let date = now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let clock = full ? "\(time)   \(date)" : time
        let statusText = full ? (battery.map { "\($0)%" } ?? "--%") : " "
        var info = " "
        if Date() < toastUntil {
            info = toast
        } else if full {
            switch Self.infoKinds[infoIndex] {
            case "weather": info = weather.line
            default: info = "Swipe: next info   Tap: time only"
            }
        }
        return [Self.clock.id: clock, Self.statusBox.id: statusText, Self.info.id: info]
    }

    func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = use24Hour ? "HH:mm" : "h:mm a"
        return formatter.string(from: date)
    }

    private func render() {
        if remote {
            lines = ["The PC has the display", "", ""]
            return
        }
        let now = texts(now: Date())
        lines = [now[1] ?? "", now[2] ?? "", now[3] ?? ""]
        guard Date() >= hudPausedUntil else { return }  // just after the PC left
        switch hud {
        case .creating:
            return
        case .none:
            if display.navActive {
                // The PC left Even's navigation screen up and hasn't come back: close it.
                send(.right, Service.navigation, Messages.navCommand(12, nextMagic()), flag: Flag.app)
                hudPausedUntil = Date().addingTimeInterval(1)
                return
            }
            hud = .creating
            var boxes = [Self.clock, Self.statusBox, Self.info]
            for i in boxes.indices { boxes[i].content = now[boxes[i].id] ?? " " }
            // A page already on the lens (the PC's, say) is rebuilt; otherwise created.
            let payload =
                display.pageExists
                ? Messages.rebuildPage(nextMagic(), boxes) : Messages.createPage(nextMagic(), boxes)
            request(.right, Service.evenHub, payload, flag: Flag.app, wait: 3) { [weak self] reply in
                guard let self, self.hud == .creating else { return }
                if reply != nil {
                    self.hud = .shown
                    self.shown = now
                    self.log("HUD page shown")
                } else {
                    self.hud = .none  // try again on a later tick
                    self.log("HUD page not acknowledged; retrying")
                }
            }
        case .shown:
            for box in [Self.clock, Self.statusBox, Self.info] {
                guard let text = now[box.id], shown[box.id] != text else { continue }
                let payload = Messages.updateText(
                    nextMagic(), boxID: box.id, boxName: box.name, content: text)
                send(.right, Service.evenHub, payload, flag: Flag.app)
                shown[box.id] = text
            }
        }
    }

    private func handleEvent(_ event: InputEvent) {
        log("Event: \(event.type)\(event.source.map { " (\($0))" } ?? "")")
        if InputEvent.pageGone.contains(event.type) {
            hud = .none  // the glasses closed our page: build it again
            return
        }
        switch event.type {
        case "scroll_down":
            infoIndex = (infoIndex + 1) % Self.infoKinds.count
            full = true
        case "scroll_up":
            infoIndex = (infoIndex + Self.infoKinds.count - 1) % Self.infoKinds.count
            full = true
        case "click":
            full.toggle()
        case "double_click":
            toast = pc.isOpen ? "Phone link OK, PC reachable" : "Phone link OK"
            toastUntil = Date().addingTimeInterval(3)
        default:
            break
        }
        render()
    }

    // MARK: - Incoming messages

    private func handle(_ frame: Frame) {
        display.noteIncoming(frame)
        if remote {
            pc.send([
                "t": "frame", "arm": frame.arm.rawValue, "svc": Int(frame.service),
                "flag": Int(frame.flag), "p": Data(frame.payload).base64EncodedString(),
                "ok": frame.crcOK,
            ])
        }
        let (command, magic) = Messages.header(frame.payload)
        if frame.service == Service.evenHub, command == 2,
            let event = Messages.parseInputEvent(frame.payload)
        {
            if !remote { handleEvent(event) }
            return
        }
        if frame.service == Service.settings, let status = Messages.parseStatus(frame.payload) {
            battery = status.battery
        }
        if let magic, let waiter = waiters.removeValue(forKey: "\(frame.service)-\(magic)") {
            waiter(frame.payload)
        }
    }

    // The mic, for the PC's voice assistant (apps/assistant.py): passed on as it
    // comes, about 20 packets a second (4 KB/s) while Even AI listens.
    private func forwardAudio(_ arm: Arm, _ data: [UInt8]) {
        guard remote else { return }
        pc.send(["t": "audio", "arm": arm.rawValue, "p": Data(data).base64EncodedString()])
    }

    // MARK: - The PC (g2/relay.py)

    private func stateMessage(_ kind: String) -> [String: Any] {
        [
            "t": kind, "ready": sessionReady,
            "arms": ["L": loggedIn.contains(.left), "R": loggedIn.contains(.right)],
            "page": display.pageExists, "nav": display.navActive, "version": "0.7",
            "ring": ringLink.state,
        ]
    }

    private func sayHello() {
        var hello = stateMessage("hello")
        hello["code"] = pcCode
        pc.send(hello)
    }

    private func reportState() {
        if remote { pc.send(stateMessage("state")) }
    }

    private func fromPC(_ message: [String: Any]) {
        switch message["t"] as? String {
        case "welcome":
            remote = true
            hud = .none
            pc.markWelcome()
            status = "Connected; the PC has the display"
            log("The PC took the display")
            pc.send(stateMessage("state"))
        case "denied":
            pc.markDenied(message["why"] as? String ?? "refused")
        case "send":
            guard remote, let armText = message["arm"] as? String, let arm = Arm(rawValue: armText),
                let service = message["svc"] as? Int, let text = message["p"] as? String,
                let data = Data(base64Encoded: text)
            else { return }
            let payload = [UInt8](data)
            display.noteOutgoing(service: UInt8(service), payload: payload)
            link.send(arm, service: UInt8(service), payload: payload, flag: UInt8(message["flag"] as? Int ?? 0))
        case "bye":
            pcGone()
        case "gps_mode":  // precise GPS while the PC runs a driving trip
            if remote { keepAlive.setPrecise(message["fine"] as? Bool ?? false) }
        case "reply":  // a reply to a text, said on the glasses: the Shortcut sends it
            guard remote, let to = message["to"] as? String, let text = message["text"] as? String,
                !to.isEmpty, !text.isEmpty
            else { return }
            replies.post(to: to, text: text) { [weak self] ok, why in
                self?.pc.send(["t": "reply_status", "ok": ok, "why": why])
            }
        case "ring_connect":  // the PC wants the ring's battery and health readings
            if remote { ringLink.start() }
        case "ring_disconnect":
            ringLink.stop()
        case "ring_send":  // a request for the ring; RingLink refuses anything not allowed
            guard remote, let text = message["p"] as? String, let data = Data(base64Encoded: text)
            else { return }
            if let problem = ringLink.send([UInt8](data)) {
                log("Ring request not sent: \(problem)")
                pc.send(["t": "ring_refused", "why": problem])
            }
        default:
            break
        }
    }

    // MARK: - The R1 ring (only while the PC asks for it, for now)

    private func ringChanged(_ state: String, _ detail: String) {
        ringStatus = detail.isEmpty ? state : "\(state): \(detail)"
        if remote { pc.send(["t": "ring_state", "state": state, "detail": detail]) }
    }

    private func forwardRing(_ data: [UInt8]) {
        guard remote else { return }
        pc.send(["t": "ring", "p": Data(data).base64EncodedString()])
    }

    private func pcGone() {
        guard remote else { return }
        remote = false
        ringLink.stop()  // the PC reads the ring; nobody to pass its replies to now
        keepAlive.setPrecise(false)  // no trip without the PC: back to battery-friendly GPS
        // The PC may have switched the glasses' own notification pop-ups off (its own
        // banners replace them); without the PC, Even's pop-ups are the only ones.
        if sessionReady {
            send(.right, Service.notification, Messages.notificationSettings(nextMagic()), flag: Flag.app)
        }
        hud = .none
        // Give a PC that is only blinking (Wi-Fi to mobile data) a moment to come back.
        hudPausedUntil = Date().addingTimeInterval(display.navActive ? 60 : 5)
        status = sessionReady ? "Connected" : status
        log("The PC let go of the display")
    }

    // MARK: - Calls (iOS says a call is ringing, never who it is)

    private func callRinging() {
        log("Incoming call")
        if remote {
            pc.send(["t": "notify", "kind": "call", "title": "Incoming call", "text": "Answer on your phone"])
        } else {
            toast = "Incoming call"
            toastUntil = Date().addingTimeInterval(45)
            render()
        }
    }

    private func callOver() {
        if remote {
            pc.send(["t": "notify", "kind": "call_over", "title": "", "text": ""])
        } else if toast == "Incoming call" {
            toastUntil = .distantPast
            render()
        }
    }

    private func locationChanged(_ location: CLLocation) {
        weather.update(for: location)
        guard remote else { return }
        pc.send([
            "t": "gps", "lat": location.coordinate.latitude, "lon": location.coordinate.longitude,
            "acc": location.horizontalAccuracy, "course": location.course,
            "speed": location.speed, "time": location.timestamp.timeIntervalSince1970,
        ])
    }

    // MARK: - Sending (the phone's own messages use magic 1-63; the PC uses 64-127)

    private func nextMagic() -> Int {
        magic = magic % 63 + 1
        return magic
    }

    private func send(_ arm: Arm, _ service: UInt8, _ payload: [UInt8], flag: UInt8 = Flag.plain) {
        display.noteOutgoing(service: service, payload: payload)
        link.send(arm, service: service, payload: payload, flag: flag)
    }

    private func request(
        _ arm: Arm, _ service: UInt8, _ payload: [UInt8], flag: UInt8, wait: TimeInterval,
        reply: @escaping ([UInt8]?) -> Void
    ) {
        let key = "\(service)-\(Messages.header(payload).magic ?? 0)"
        waiters[key] = reply
        send(arm, service, payload, flag: flag)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            if let waiter = self?.waiters.removeValue(forKey: key) { waiter(nil) }
        }
    }

    private func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
