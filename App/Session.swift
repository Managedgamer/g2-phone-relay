// The display session and the HUD, the phone-side twin of g2/glasses.py and
// apps/hud.py. Log in on each arm, keep the heartbeats going, show the HUD page,
// update only the lines that changed, and rebuild the page whenever the glasses
// drop it. Everything runs on the main queue.
//
// Measured on the glasses (2026-12-01, tools/link_tests.py on the PC):
//  - without heartbeats the glasses close our page after ~15 s, so we send them
//    every 5 s and re-create the page if it is ever gone;
//  - the right arm alone was unstable, so we connect and log in on both.

import Foundation

final class Session: ObservableObject {
    @Published private(set) var lines: [String] = ["", "", ""]
    @Published private(set) var status = "Waiting for the glasses"
    @Published private(set) var battery: Int?
    @Published private(set) var logLines: [String] = []

    let link = GlassesLink()
    let keepAlive = KeepAlive()
    let weather = WeatherService()
    var use24Hour: Bool { UserDefaults.standard.bool(forKey: "clock24") }

    private var magic = 0
    private var waiters: [String: ([UInt8]?) -> Void] = [:]
    private var loggedIn: Set<Arm> = []
    private var starting = false
    private var sessionReady = false
    private var pageState = PageState.none
    private var shown: [Int: String] = [:]
    private var full = true
    private var infoIndex = 0
    private var toast = ""
    private var toastUntil = Date.distantPast
    private var tick = 0
    private var timer: Timer?

    private enum PageState { case none, creating, shown }

    static let clock = TextBox(
        id: 1, name: "clock", x: 8, y: 4, width: 420, height: 32, captureEvents: true)
    static let statusBox = TextBox(id: 2, name: "status", x: 496, y: 4, width: 80, height: 32)
    static let info = TextBox(id: 3, name: "info", x: 8, y: 252, width: 560, height: 32)
    static let infoKinds = ["weather", "help"]

    init() {
        link.log = { [weak self] in self?.log($0) }
        keepAlive.log = { [weak self] in self?.log($0) }
        weather.log = { [weak self] in self?.log($0) }
        link.onFrame = { [weak self] in self?.handle($0) }
        link.onArmReady = { [weak self] in self?.armReady($0) }
        link.onArmLost = { [weak self] in self?.armLost($0) }
        keepAlive.onLocation = { [weak self] location in self?.weather.update(for: location) }
        keepAlive.start()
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
        pageState = .none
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
                login(.left) {}
            }
            return
        }
        // Give the other arm a moment to connect too, then start.
        DispatchQueue.main.asyncAfter(deadline: .now() + (arm == .right ? 3 : 0.5)) { [weak self] in
            self?.startSession()
        }
    }

    private func armLost(_ arm: Arm) {
        loggedIn.remove(arm)
        if arm == .right {
            sessionReady = false
            pageState = .none
            status = "Right arm lost; reconnecting"
        }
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
                        self.pageState = .none
                        self.status = "Connected"
                        self.requestStatus()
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
        // Heartbeats every 5 s: the page's at 0, the device ones 2-3 s later.
        if tick % 5 == 0, pageState == .shown {
            send(.right, Service.evenHub, Messages.evenHubHeartbeat(nextMagic()), flag: Flag.app)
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
        let clock = full ? "\(time)   \(now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))" : time
        let statusText = full ? battery.map { "\($0)%" } ?? "--%" : " "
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
        let now = texts(now: Date())
        lines = [now[1] ?? "", now[2] ?? "", now[3] ?? ""]
        switch pageState {
        case .creating:
            return
        case .none:
            pageState = .creating
            var boxes = [Self.clock, Self.statusBox, Self.info]
            for i in boxes.indices { boxes[i].content = now[boxes[i].id] ?? " " }
            let payload = Messages.createPage(nextMagic(), boxes)
            request(.right, Service.evenHub, payload, flag: Flag.app, wait: 3) { [weak self] reply in
                guard let self else { return }
                if reply != nil {
                    self.pageState = .shown
                    self.shown = now
                    self.log("HUD page shown")
                } else {
                    self.pageState = .none  // try again on a later tick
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
            pageState = .none  // the glasses closed our page: build it again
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
            toast = "Phone link OK"
            toastUntil = Date().addingTimeInterval(3)
        default:
            break
        }
        render()
    }

    // MARK: - Incoming messages

    private func handle(_ frame: Frame) {
        let (command, magic) = Messages.header(frame.payload)
        if frame.service == Service.evenHub, command == 2,
            let event = Messages.parseInputEvent(frame.payload)
        {
            handleEvent(event)
            return
        }
        if frame.service == Service.settings, let status = Messages.parseStatus(frame.payload) {
            battery = status.battery
        }
        if let magic, let waiter = waiters.removeValue(forKey: "\(frame.service)-\(magic)") {
            waiter(frame.payload)
        }
    }

    // MARK: - Sending

    private func nextMagic() -> Int {
        magic = magic % 127 + 1  // 1...127 keeps it one byte on the wire
        return magic
    }

    private func send(_ arm: Arm, _ service: UInt8, _ payload: [UInt8], flag: UInt8 = Flag.plain) {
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
