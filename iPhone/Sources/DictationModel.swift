import Combine
import Foundation

@MainActor final class DictationModel: ObservableObject {
    enum Phase: Equatable { case idle, recording, finalizing, sending }
    struct Release {
        let id: UInt64
        var accepted: Bool?
        var sentFinal = false
    }

    @Published private(set) var connection = PhoneLink.Status.off
    @Published private(set) var rememberedMac: String?
    @Published private(set) var rememberStorageUnavailable = false
    @Published private(set) var connectionNotice = ""
    @Published private(set) var phase = Phase.idle
    @Published private(set) var feedback = ""
    @Published private(set) var transcript = ""
    @Published private(set) var hasPermissions = PhoneSpeech.hasPermission
    @Published private(set) var requestingPermissions = false

    private let link = PhoneLink()
    private var speech: PhoneSpeech?
    private var session: UUID?
    private var release: Release?
    private var deadline: Task<Void, Never>?
    private var foreground = false

    init() {
        link.onStatus = { [weak self] status in
            guard let self else { return }
            self.connection = status
            guard status != .connected else { return }
            self.release = nil
            if self.phase == .sending { self.finish("Mac insertion couldn’t be confirmed. Check the Mac field before pasting.") }
            if self.phase == .finalizing, self.transcriptIsCurrent { self.deliverWhenReady() }
        }
        link.onRememberedChange = { [weak self] in
            guard let self else { return }
            self.rememberedMac = self.link.remembered?.macName
            self.rememberStorageUnavailable = self.link.storageUnavailable
        }
        link.onNotice = { [weak self] in self?.connectionNotice = $0 }
        link.onMessage = { [weak self] in self?.receive($0) }
    }

    func setForeground(_ active: Bool, enteringBackground: Bool) {
        foreground = active
        if active {
            let granted = PhoneSpeech.hasPermission
            if granted && !hasPermissions { feedback = "" }
            hasPermissions = granted
        }
        defer { link.setForeground(active, enteringBackground: enteringBackground) }
        guard !active else { return }
        if phase == .sending {
            finish("Mac insertion couldn’t be confirmed. Check the Mac field before pasting.")
        } else if phase != .idle {
            cancel(reason: "Dictation cancelled when Blaaa left the foreground.")
        }
    }

    func connect(_ code: PairingCode, remember: Bool) {
        guard foreground, phase == .idle else { return }
        connectionNotice = ""
        link.connect(using: code, remember: remember)
    }

    func reconnect() {
        guard foreground, phase == .idle else { return }
        connectionNotice = ""
        link.reconnect()
    }

    func disconnect() { link.disconnect() }

    func forgetDevice() { link.forget() }

    func enablePermissions() {
        guard foreground, !requestingPermissions else { return }
        requestingPermissions = true
        Task {
            hasPermissions = await PhoneSpeech.requestPermission()
            requestingPermissions = false
            feedback = hasPermissions ? "" : "In Settings, choose Open iOS Settings and allow microphone and speech recognition."
        }
    }

    func press(locale: Locale, onStarted: () -> Void) {
        guard foreground, phase == .idle, hasPermissions else { return }
        let id = UUID()
        let speech = PhoneSpeech()
        do {
            try speech.start(locale: locale) { [weak self] event in self?.handleSpeech(event, session: id) }
            self.speech = speech
            session = id
            phase = .recording
            feedback = ""
            onStarted()
            armDeadline(.seconds(45)) { $0.cancel(reason: "Recording reached the 45-second limit. Hold again to retry.") }
        } catch {
            speech.cancel()
            feedback = "On-device speech or the microphone is unavailable for this language."
        }
    }

    func lift() {
        guard phase == .recording, let speech else { return }
        speech.endAudio {
            if let id = link.markRelease() { release = Release(id: id) }
        }
        phase = .finalizing
        armDeadline(.seconds(9)) {
            if $0.transcriptIsCurrent {
                $0.cancel(reason: "The Mac didn’t confirm a safe caret. Copy the transcript in Settings.")
            } else {
                $0.cancel(reason: "Speech recognition timed out. Hold again to retry.")
            }
        }
    }

    func cancelRecording() {
        if phase == .recording { cancel(reason: "Recording cancelled.") }
    }

    func copyFeedback() {
        feedback = "Copied."
    }

    private var transcriptIsCurrent = false

    private func handleSpeech(_ event: PhoneSpeech.Event, session id: UUID) {
        guard foreground, session == id else { return }
        guard phase == .finalizing else {
            if phase == .recording { cancel(reason: "Speech recognition ended early. Hold again to retry.") }
            return
        }
        guard case .final(let text) = event, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cancel(reason: "No final transcript. Hold again to retry.")
            return
        }
        speech?.cancel()
        speech = nil
        session = nil
        transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
        transcriptIsCurrent = true
        deliverWhenReady()
    }

    private func receive(_ message: CompanionMessage) {
        switch message {
        case .released(let id, let accepted):
            guard phase == .finalizing, release?.id == id, release?.accepted == nil else { return }
            release?.accepted = accepted
            if transcriptIsCurrent { deliverWhenReady() }
        case .receipt(let id, let result):
            guard phase == .sending, release?.id == id else { return }
            switch result {
            case .inserted: finish("Inserted on Mac.")
            case .copiedToMacClipboard: finish("Copied to Mac clipboard.")
            case .unsafe: finish("The Mac caret changed or became unavailable. Copy the transcript in Settings.")
            case .unconfirmed: finish("Mac insertion couldn’t be confirmed. Check the Mac field before pasting.")
            }
        default:
            break
        }
    }

    private func deliverWhenReady() {
        guard let release else { finish("No Mac available at release. Copy the transcript in Settings."); return }
        guard CompanionProtocol.canInsert(transcript) else {
            cancel(reason: "This transcript can’t be inserted directly. Copy the transcript in Settings.")
            return
        }
        guard let accepted = release.accepted else { return }
        guard accepted else {
            finish("The Mac didn’t find an available text caret. Copy the transcript in Settings.")
            return
        }
        guard link.send(.final(release.id, transcript)) else {
            finish("Mac disconnected. Copy the transcript in Settings.")
            return
        }
        self.release?.sentFinal = true
        phase = .sending
        armDeadline(.seconds(5)) { $0.finish("Mac insertion couldn’t be confirmed. Check the Mac field before pasting.") }
    }

    private func armDeadline(_ duration: Duration, action: @escaping (DictationModel) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: duration)
            if !Task.isCancelled, let self { action(self) }
        }
    }

    private func cancel(reason: String) {
        if let release, !release.sentFinal { link.send(.cancel(release.id)) }
        finish(reason)
    }

    private func finish(_ message: String) {
        deadline?.cancel()
        deadline = nil
        speech?.cancel()
        speech = nil
        session = nil
        release = nil
        transcriptIsCurrent = false
        phase = .idle
        feedback = message
    }
}
