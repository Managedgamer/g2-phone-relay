// Notices incoming calls (phone, FaceTime, WhatsApp... anything using CallKit).
// iOS tells any app that a call is ringing, answered or over, but never who is
// calling, so the banner can only say "Incoming call". It works while the app is
// running, which the location keep-alive takes care of.

import CallKit
import Foundation

final class CallWatcher: NSObject, CXCallObserverDelegate {
    var onRinging: (() -> Void)?
    var onOver: (() -> Void)?  // answered or ended: the banner can go

    private let observer = CXCallObserver()
    private var ringing: Set<UUID> = []

    override init() {
        super.init()
        observer.setDelegate(self, queue: .main)
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        if call.hasEnded || call.hasConnected {
            if ringing.remove(call.uuid) != nil { onOver?() }
            return
        }
        if !call.isOutgoing, !ringing.contains(call.uuid) {
            ringing.insert(call.uuid)
            onRinging?()
        }
    }
}
