// Mac notifications, and the macOS permissions Slate uses. Nothing here touches files.
import AppKit
import UserNotifications

enum Access { case unknown, notAsked, on, off }

final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    @Published var access: Access = .unknown
    var clicked: (_ cardPath: String?) -> Void = { _ in }
    // Without an app bundle (tests, scripts) macOS raises an exception here, so there is simply no center then.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    /// At launch: macOS shows its "Allow notifications" question once, the first time.
    func start() {
        center?.delegate = self
        refresh { if $0 == .notAsked { self.ask() } }
    }

    func refresh(_ then: @escaping (Access) -> Void = { _ in }) {
        center?.getNotificationSettings { s in
            let a: Access
            switch s.authorizationStatus { case .notDetermined: a = .notAsked; case .denied: a = .off; default: a = .on }
            DispatchQueue.main.async { self.access = a; then(a) }
        }
    }

    func ask() { center?.requestAuthorization(options: [.alert, .sound]) { _, _ in self.refresh() } }

    /// `problem` notifications also show while Slate is in front. The others don't: the result is already on screen.
    func send(id: String, title: String, body: String, problem: Bool = false, cardPath: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        c.userInfo = ["problem": problem, "card": cardPath ?? ""]
        center?.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
    func remove(id: String) { center?.removeDeliveredNotifications(withIdentifiers: [id]) }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done(n.request.content.userInfo["problem"] as? Bool == true ? [.banner, .list, .sound] : [])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let card = r.notification.request.content.userInfo["card"] as? String ?? ""
        DispatchQueue.main.async { self.clicked(card.isEmpty ? nil : card); done() }
    }
}

/// The pages of System Settings where a "no" can be turned back into a "yes".
enum SettingsPage {
    static func notifications() { open("com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")") }
    static func files() { open("com.apple.preference.security?Privacy_FilesAndFolders") }
    static func automation() { open("com.apple.preference.security?Privacy_Automation") }
    private static func open(_ s: String) { if let u = URL(string: "x-apple.systempreferences:" + s) { NSWorkspace.shared.open(u) } }
}
