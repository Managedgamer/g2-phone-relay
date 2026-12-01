// The WebSocket to the PC (g2/relay.py, port 8765), usually over Tailscale.
// It keeps trying to connect while a PC address is set; when a PC app runs with
// --relay it answers, and the session hands it the display. Messages are JSON;
// see g2/relay.py for the list.

import Foundation

final class PCLink: NSObject, ObservableObject, URLSessionWebSocketDelegate {
    @Published private(set) var state = "off"
    @Published private(set) var isOpen = false

    var onOpen: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?
    var log: (String) -> Void = { print($0) }

    static let port = 8765
    private var task: URLSessionWebSocketTask?
    private lazy var urlSession = URLSession(
        configuration: .default, delegate: self, delegateQueue: .main)
    private var retryDelay: TimeInterval = 2
    private var retryWork: DispatchWorkItem?
    private var pingTimer: Timer?
    private var deniedReason: String?

    var address: String {
        (UserDefaults.standard.string(forKey: "pcAddress") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func start() {
        retryWork?.cancel()
        retryDelay = 2
        deniedReason = nil
        if let task {
            self.task = nil
            task.cancel(with: .goingAway, reason: nil)
        }
        connect()
    }

    func send(_ object: [String: Any]) {
        guard isOpen, let task, let data = try? JSONSerialization.data(withJSONObject: object),
            let text = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(text)) { [weak self] error in
            if let error { DispatchQueue.main.async { self?.lost(task, error) } }
        }
    }

    // MARK: - Connecting

    private func connect() {
        guard !address.isEmpty else {
            state = "off (no PC address)"
            return
        }
        guard let url = URL(string: "ws://\(address):\(Self.port)/g2") else {
            state = "bad PC address"
            return
        }
        state = "looking for the PC at \(address)"
        let task = urlSession.webSocketTask(with: url)
        self.task = task
        task.resume()
        receive(on: task)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, task === self.task else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message,
                        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
                        let dict = object as? [String: Any]
                    {
                        self.onMessage?(dict)
                    }
                    self.receive(on: task)
                case .failure(let error):
                    self.lost(task, error)
                }
            }
        }
    }

    private func lost(_ task: URLSessionWebSocketTask, _ error: Error?) {
        guard task === self.task else { return }
        self.task = nil
        task.cancel(with: .goingAway, reason: nil)
        pingTimer?.invalidate()
        let wasOpen = isOpen
        isOpen = false
        if wasOpen {
            log("PC link lost: \(error?.localizedDescription ?? "closed")")
            onClose?()
            retryDelay = deniedReason == nil ? 2 : 30
        }
        if let deniedReason {
            state = "PC refused: \(deniedReason) (check the code); retrying in \(Int(retryDelay)) s"
        } else {
            state = "PC not answering; retrying in \(Int(retryDelay)) s"
        }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = Swift.min(retryDelay * 2, 30)
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard webSocketTask === task else { return }
        isOpen = true
        retryDelay = 2
        state = "connected to \(address)"
        log("PC link open")
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, let task = self.task else { return }
            task.sendPing { error in
                if let error { DispatchQueue.main.async { self.lost(task, error) } }
            }
        }
        onOpen?()
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        lost(webSocketTask, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let webSocket = task as? URLSessionWebSocketTask { lost(webSocket, error) }
    }

    func markDenied(_ why: String) {
        deniedReason = why
        log("PC refused the link: \(why)")
    }

    func markWelcome() {
        deniedReason = nil
        state = "PC in control (\(address))"
    }
}
