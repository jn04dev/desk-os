import DeskCore
import Foundation
import Observation
import UserNotifications

/// Local iOS notification dispatcher & foreground presenter for open owner decisions and blocked Spaces.
/// Hard privacy invariant: never leaks private `local: true` text onto iPhone Lock Screen or Notification banners.
@MainActor
@Observable
public final class DeskNotificationManager: NSObject, DeskAlertNotifier, UNUserNotificationCenterDelegate {
    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @ObservationIgnored public var onOpenSpace: ((String) -> Void)?
    @ObservationIgnored private var hasRequestedAuthorizationThisLaunch = false

    public override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    public func refreshStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshStatus()
            return granted
        } catch {
            return false
        }
    }

    /// Prompts for notification permission once per launch when status is still `.notDetermined`.
    @discardableResult
    public func requestAuthorizationIfNotDetermined() async -> Bool {
        await refreshStatus()
        guard authorizationStatus == .notDetermined, !hasRequestedAuthorizationThisLaunch else {
            return authorizationStatus == .authorized || authorizationStatus == .provisional
        }
        hasRequestedAuthorizationThisLaunch = true
        return await requestAuthorization()
    }

    public func notifyNewDecision(_ card: DecisionCard) {
        let content = UNMutableNotificationContent()
        content.title = card.local ? "Decision Needed • Private Space" : "Decision Needed • \(card.space)"
        content.body = card.local
            ? CrossSpaceBlockerEvaluator.privateNotificationBody
            : String(card.question.prefix(140))
        content.sound = .default
        content.userInfo = [
            "spaceKey": card.spaceKey,
            "decisionId": card.id,
            "alertKind": "decision",
        ]

        let req = UNNotificationRequest(
            identifier: "desk.decision.\(card.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    public func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) {
        let isPrivate = space.isPrivateLocal || (prompt?.local == true)
        let content = UNMutableNotificationContent()
        content.title = isPrivate
            ? CrossSpaceBlockerEvaluator.privateNotificationTitle
            : CrossSpaceBlockerEvaluator.notificationTitle(for: space)
        content.body = CrossSpaceBlockerEvaluator.notificationBody(
            for: space,
            prompt: isPrivate ? nil : prompt
        )
        content.sound = .default
        content.userInfo = [
            "spaceKey": space.spaceKey,
            "alertKind": "blocked",
        ]

        let identifier: String
        if !isPrivate, let prompt {
            identifier = "desk.blocked.\(space.spaceKey).\(prompt.id)"
        } else {
            identifier = "desk.blocked.\(space.spaceKey)"
        }

        let req = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let spaceKey = response.notification.request.content.userInfo["spaceKey"] as? String
        guard let spaceKey, !spaceKey.isEmpty else { return }
        await MainActor.run {
            self.onOpenSpace?(spaceKey)
        }
    }
}
