import AVFoundation
import Speech

@MainActor final class PhoneSpeech {
    enum SpeechError: Error { case unavailable, noInput }
    enum Event { case final(String), failed }

    private let engine = AVAudioEngine()
    private let audio = AVAudioSession.sharedInstance()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var hasTap = false
    private var audioActive = false
    private var restoreHapticsSetting = false

    static var hasPermission: Bool {
        AVAudioApplication.shared.recordPermission == .granted &&
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    static func requestPermission() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func start(locale: Locale, onEvent: @escaping @MainActor (Event) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw SpeechError.unavailable }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        self.request = request

        try audio.setCategory(.record, mode: .measurement)
        try audio.setActive(true)
        audioActive = true
        if !audio.allowHapticsAndSystemSoundsDuringRecording {
            restoreHapticsSetting = (try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)) != nil
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw SpeechError.noInput }
        task = recognizer.recognitionTask(with: request) { result, error in
            let event: Event
            if let result, result.isFinal {
                event = .final(result.bestTranscription.formattedString)
            } else if error != nil {
                event = .failed
            } else {
                return
            }
            Task { @MainActor in onEvent(event) }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        hasTap = true
        engine.prepare()
        try engine.start()
    }

    func endAudio(afterStopping: () -> Void) {
        stopEngine()
        afterStopping()
        request?.endAudio()
        deactivateAudio()
    }

    func cancel() {
        stopEngine()
        deactivateAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }

    private func stopEngine() {
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
    }

    private func deactivateAudio() {
        if audioActive {
            if restoreHapticsSetting {
                try? audio.setAllowHapticsAndSystemSoundsDuringRecording(false)
                restoreHapticsSetting = false
            }
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
    }
}
