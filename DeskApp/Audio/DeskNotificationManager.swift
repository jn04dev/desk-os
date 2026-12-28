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
    @ObservationIgnored private let withdrawal = DeskAlertWithdrawal(prefix: identifierPrefix)
    /// The identifiers of the alerts that wait for the person to leave the Mac.
    @ObservationIgnored private var waiting: Set<String> = []

    private nonisolated static let identifierPrefix = "desk."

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
        add(card, after: nil)
    }

    private func add(_ card: DecisionCard, after delay: TimeInterval?) {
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

        add(content, name: DeskAlertName.decision(card.id), after: delay)
    }

    public func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) {
        add(space, prompt: prompt, after: nil)
    }

    private func add(_ space: Space, prompt: PermissionPrompt?, after delay: TimeInterval?) {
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

        let name = DeskAlertName.blocked(spaceKey: space.spaceKey, promptId: isPrivate ? nil : prompt?.id)
        add(content, name: name, after: delay)
    }

    /// An alert takes the place of an earlier one with the same name, shown or waiting.
    private func add(_ content: UNNotificationContent, name: String, after delay: TimeInterval?) {
        let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0), repeats: false) }
        let request = UNNotificationRequest(identifier: Self.identifierPrefix + name, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - While somebody is at the Mac (JND-146)

    public var holdsAlertsWhileMacActive: Bool { true }

    public func scheduleAlerts(_ alerts: DeskAlertBatch, after delay: TimeInterval) {
        let next = Set(alerts.names.map { Self.identifierPrefix + $0 })
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Array(waiting.subtracting(next)))
        waiting = next
        for card in alerts.newDecisions { add(card, after: delay) }
        for blocked in alerts.newBlockers { add(blocked.space, prompt: blocked.prompt, after: delay) }
    }

    public func withdrawAlerts(exceptOpen names: Set<String>) { withdrawal.keepOnly(names) }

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
