import Foundation

/// Carries out what `VoiceHandoff` decides: one call, several connections (JND-168).
///
/// `sessionGeneration` names the call and stays the same throughout. A connection is named by its pump, and
/// an attempt by its token, so nothing from a replaced connection or an abandoned attempt reaches the call.
extension VoiceSessionController {
    /// The network changed, or came or went. A call on it is checked, and moved to a new connection if the
    /// old one is dead. The microphone and speaker stay open meanwhile.
    public func networkPathDidChange(isUsable: Bool) {
        perform(handoff.pathChanged(isUsable: isUsable, now: monotonicClock()))
    }

    func perform(_ effects: [VoiceHandoff.Effect]) {
        for effect in effects {
            guard isOpen else { return }
            switch effect {
            case .holdUplink:
                pump?.setUplinkHeld(true)
            case .releaseUplink:
                pump?.setUplinkHeld(false)
            case .sendProbe(let id):
                sendCommand(.ping(id: id))
            case .dropLink:
                dropLink()
            case .attempt(let token):
                beginReconnectAttempt(token: token)
            case .abandonAttempt:
                attemptTask?.cancel()
                attemptTask = nil
                closeLink()
            case .startTimer(let seconds):
                startHandoffTimer(seconds)
            case .stopTimer:
                handoffTimer?.cancel()
                handoffTimer = nil
            case .resumed:
                finishReconnect()
            case .end(let end):
                endCall(message: message(for: end))
            }
        }
    }

    /// While reconnecting, only `ready` and refusals that no retry can fix reach the call. The rest is the
    /// new session starting up, and an engine that fails to start is tried again.
    func acceptsWhileReconnecting(_ event: VoiceServerEvent) -> Bool {
        guard handoff.phase == .attempting else { return true }
        switch event {
        case .ready:
            return true
        case .error(let code, let message):
            let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["local_space_blocked", "stale_agy_binary"].contains(normalizedCode) { return true }
            reconnectFailure = friendlyMessage(message, errorCode: code)
            return false
        default:
            return false
        }
    }

    /// Hangs up and says why.
    func endCall(message: String) {
        hangUp()
        errorMessage = message
    }

    // MARK: - Private

    private func startHandoffTimer(_ seconds: TimeInterval) {
        handoffTimer?.cancel()
        let sleep = handoffSleep
        handoffTimer = Task { [weak self] in
            try? await sleep(seconds)
            guard !Task.isCancelled, let self else { return }
            self.perform(self.handoff.timerFired(now: self.monotonicClock()))
        }
    }

    private func beginReconnectAttempt(token: Int) {
        // Never go back to a Space that became private while the call was away.
        if let key = targetSpaceKey, privateSpaceKeys.contains(key) {
            endCall(message: VoiceControllerError.localSpaceBlocked.localizedDescription)
            return
        }
        attemptTask = Task { [weak self] in
            await self?.runReconnectAttempt(token: token)
        }
    }

    private func runReconnectAttempt(token: Int) async {
        do {
            let resp = try await api.startVoiceSession(
                mode: mode,
                spaceKey: targetSpaceKey,
                paneId: targetPaneId,
                speakReplies: speakReplies,
                capabilities: (voiceDTXEnabled ? [DeskProtocolConstants.voiceDTXCapability] : [])
                    + [DeskProtocolConstants.voiceCompletionsCapability],
                resumeSessionId: handoff.resumeSessionId,
                voiceName: callVoiceName,
                speakingRate: callSpeakingRate
            )
            guard handoff.isCurrent(token: token) else { return }
            guard resp.ok, let ticket = resp.ticket, !ticket.isEmpty else {
                let message = friendlyMessage(resp.error, errorCode: resp.errorCode, response: resp)
                // Busy may be this call's own old session, still hanging up on the Mac.
                guard resp.ok || resp.busy == true || resp.errorCode == "voice_unavailable" else {
                    endCall(message: message)
                    return
                }
                reconnectFailure = message
                perform(handoff.attemptFailed(token: token, now: monotonicClock()))
                return
            }
            handoff.sessionIssued(token: token, sessionId: resp.sessionId)
            activeSessionId = resp.sessionId

            let request = try await makeVoiceSocketRequest(ticket: ticket)
            guard handoff.isCurrent(token: token) else { return }
            let newPump = openLink(wsFactory.makeTask(with: request))
            newPump.startSendLoop()
            newPump.startReceiveLoop()
        } catch {
            guard handoff.isCurrent(token: token) else { return }
            switch error as? DeskAPIError {
            case .notPaired, .unauthorized, .forbidden, .incompatibleProtocol, .biometricRequired:
                endCall(message: friendlyMessage(error.localizedDescription))
            default:
                perform(handoff.attemptFailed(token: token, now: monotonicClock()))
            }
        }
    }

    private func message(for end: VoiceHandoff.End) -> String {
        switch end {
        case .closed(code: DeskCloseCode.deviceRevoked):
            return "Live Voice ended: This device is no longer paired with Desk. Pair it again in Settings."
        case .closed(code: DeskCloseCode.localUnlockExpired):
            return "Live Voice ended: Private Spaces were locked. Start Live Voice again to continue."
        case .closed:
            return Self.disconnectedMessage
        case .timedOut:
            return reconnectFailure
                ?? "Live Voice disconnected: Desk could not be reached after your network changed. Start Live Voice again when you are back online."
        }
    }

    private func friendlyMessage(
        _ raw: String?,
        errorCode: String? = nil,
        response: VoiceSessionResponse? = nil
    ) -> String {
        let presentation = friendlyVoiceError(
            from: raw,
            errorCode: errorCode,
            foundAgent: response?.foundAgent,
            spaceLabel: response?.spaceLabel ?? targetLabel
        )
        return "\(presentation.title): \(presentation.message)"
    }
}
