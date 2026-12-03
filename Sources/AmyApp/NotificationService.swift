import AmyCore
import AppKit
import Foundation
import UserNotifications

/// Safely delivers native macOS notifications when running inside a bundled `.app`.
/// Unbundled runs (e.g. `swift test`) are no-ops so `UNUserNotificationCenter.current()` never crashes.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    var routeHandler: (@MainActor (URL) -> Void)?
    private var configured = false
    private var authorizationRequested = false

    static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
    }

    func configureIfSupported(enableNotifications: Bool) {
        guard Self.isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        if !configured {
            center.delegate = self
            configured = true
        }
        if enableNotifications && !authorizationRequested {
            authorizationRequested = true
            Task {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    func postNotification(
        title: String,
        body: String,
        link: String? = nil,
        urgent: Bool = false,
        enabled: Bool = true
    ) {
        guard enabled, Self.isBundledApp else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        configureIfSupported(enableNotifications: true)

        let content = UNMutableNotificationContent()
        content.title = trimmedTitle
        content.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        content.sound = .default
        content.interruptionLevel = urgent ? .timeSensitive : .active
        if let link = link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty {
            content.userInfo = ["link": link]
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let link = response.notification.request.content.userInfo["link"] as? String,
            let url = URL(string: link)
        else {
            return
        }
        await MainActor.run {
            if url.scheme?.lowercased() == "amy", let handler = NotificationService.shared.routeHandler {
                handler(url)
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
