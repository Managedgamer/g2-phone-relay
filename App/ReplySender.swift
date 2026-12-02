// Replies to texts, said on the glasses and written out on the PC.
//
// iOS lets no app send a message by itself, so the phone posts a notification
// instead: title = who it's for, subtitle "G2 reply", body = the reply. The
// user's Shortcuts automation "When I receive a notification from G2 Relay"
// (filtered on that subtitle) finds the contact and sends it with Send Message.
// The notification is removed again a minute later.

import Foundation
import UserNotifications

final class ReplySender: NSObject, UNUserNotificationCenterDelegate {
    static let subtitle = "G2 reply"
    var log: ((String) -> Void)?

    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    /// Ask once for permission to post notifications (iOS shows its own prompt).
    func askPermission() {
        center.requestAuthorization(options: [.alert]) { [weak self] granted, _ in
            self?.log?(granted ? "Replies: notifications allowed" : "Replies: notifications are off")
        }
    }

    /// Hand a reply to the Shortcut. Calls back with (ok, why not).
    func post(to: String, text: String, done: @escaping (Bool, String) -> Void) {
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            guard settings.authorizationStatus == .authorized else {
                DispatchQueue.main.async {
                    done(false, "notifications are off for G2 Relay (Settings > Notifications)")
                }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = to
            content.subtitle = Self.subtitle
            content.body = text
            let id = "g2-reply-\(UUID().uuidString)"
            self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) {
                error in
                DispatchQueue.main.async {
                    if let error {
                        done(false, error.localizedDescription)
                    } else {
                        self.log?("Reply for \(to) handed to the Shortcut")
                        done(true, "")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                            self.center.removeDeliveredNotifications(withIdentifiers: [id])
                        }
                    }
                }
            }
        }
    }

    // Show it even while the app is open, so the automation always sees it.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
