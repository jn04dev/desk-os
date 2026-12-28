import AppKit
import DeskCore
import Foundation
import Observation
import UserNotifications

/// Local macOS notification dispatcher, foreground presenter, and Dock bounce controller for
/// newly opened owner decisions and blocked Spaces.
/// Hard privacy invariant: never leaks private `local: true` text onto macOS notification banners.
@MainActor
@Observable
public final class MacNotificationManager: NSObject, DeskAlertNotifier, UNUserNotificationCenterDelegate {
    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @ObservationIgnored public var onOpenSpace: ((String) -> Void)?
    @ObservationIgnored private var hasRequestedAuthorizationThisLaunch = false
    @ObservationIgnored private let withdrawal = DeskAlertWithdrawal(prefix: "desk.mac.")

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public override init() {
        super.init()
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    public func refreshStatus() async {
        guard isBundledApp else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        guard isBundledApp else { return false }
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
        guard isBundledApp else { return false }
        await refreshStatus()
        guard authorizationStatus == .notDetermined, !hasRequestedAuthorizationThisLaunch else {
            return authorizationStatus == .authorized || authorizationStatus == .provisional
        }
        hasRequestedAuthorizationThisLaunch = true
        return await requestAuthorization()
    }

    public func notifyNewDecision(_ card: DecisionCard) {
        NSApp?.requestUserAttention(.informationalRequest)
        guard isBundledApp,
              authorizationStatus == .authorized || authorizationStatus == .provisional
        else { return }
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
            identifier: "desk.mac.decision.\(card.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    public func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) {
        // Bounce the Dock icon immediately when a Space blocks while working in another window.
        NSApp?.requestUserAttention(.criticalRequest)

        guard isBundledApp,
              authorizationStatus == .authorized || authorizationStatus == .provisional
        else { return }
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
            identifier = "desk.mac.blocked.\(space.spaceKey).\(prompt.id)"
        } else {
            identifier = "desk.mac.blocked.\(space.spaceKey)"
        }

        let req = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    public func withdrawAlerts(exceptOpen names: Set<String>) {
        guard isBundledApp else { return }
        withdrawal.keepOnly(names)
    }

    /// Whether a new alert would show up as a notification here.
    var canNotify: Bool { isBundledApp && (authorizationStatus == .authorized || authorizationStatus == .provisional) }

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
