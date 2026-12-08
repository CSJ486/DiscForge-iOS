import Foundation
import UIKit
import UserNotifications

/// iOS replacement for the Android notification channels + foreground service helper.
enum DiscNotificationHelper {
    static let progressNotificationId = "discforge.progress"
    private static let completionPrefix = "discforge.completion."

    /// Asks for notification permission (once); returns whether alerts may be shown.
    @discardableResult
    static func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    static func hasNotificationPermission() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    static func postProgressNotification(title: String, detail: String, percent: Int) async {
        guard await hasNotificationPermission() else { return }
        let clamped = min(max(percent, 0), 100)
        let content = UNMutableNotificationContent()
        content.title = title
        let line = detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "CD processing in background"
            : detail
        content.body = "\(line) • \(clamped)%"
        content.sound = nil
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: progressNotificationId, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    static func cancelProgressNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [progressNotificationId])
        center.removeDeliveredNotifications(withIdentifiers: [progressNotificationId])
    }

    static func postCompletionNotification(
        taskKey: String,
        title: String,
        body: String,
        isSuccess: Bool,
        playDefaultSound: Bool
    ) async {
        guard await hasNotificationPermission() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = playDefaultSound ? .default : nil
        content.interruptionLevel = playDefaultSound ? .active : .passive
        let request = UNNotificationRequest(
            identifier: completionPrefix + taskKey,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Keeps the app running for a while after it moves to the background while a disc job is active.
@MainActor
enum DiscProcessingService {
    private static var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    static func startOrUpdate(title: String, detail: String, percent: Int, showNotification: Bool = true) {
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "DiscForge disc processing") {
                // Time is up: release the assertion so the system does not terminate the app.
                DiscProcessingService.endBackgroundTask()
            }
        }
        if showNotification {
            Task {
                await DiscNotificationHelper.postProgressNotification(title: title, detail: detail, percent: percent)
            }
        }
    }

    static func stop() {
        endBackgroundTask()
        DiscNotificationHelper.cancelProgressNotification()
    }

    private static func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
