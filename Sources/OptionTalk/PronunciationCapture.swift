import AVFoundation
import Combine
import Foundation

@MainActor final class PronunciationCapture: ObservableObject {
    enum State: Equatable {
        case idle, preparing, recording, recognizing, proposal(String), failure(String)
    }

    @Published private(set) var state = State.idle
    private var attempt: UUID?
    private var speech: DictationSpeech?
    private var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    var isActive: Bool { attempt != nil }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(
        locale: String,
        makeSpeech: () throws -> DictationSpeech,
        permission: @escaping () async -> Bool = { await PronunciationCapture.requestPermission() }
    ) {
        guard !isActive else { return }
        do {
            let session = try makeSpeech()
            let id = UUID()
            attempt = id
            speech = session
            state = .preparing
            work = Task { [weak self] in
                guard let self else { return }
                let allowed = await permission()
                guard attempt == id else { return }
                guard allowed else {
                    complete(.failure(L10n.text("dictionary.error.micPermission")), id: id)
                    return
                }
                setLimit(id: id, seconds: 8, message: L10n.text("dictionary.error.micTimeout"))
                do {
                    try await session.start(locale: locale, preloaded: nil, onFailure: { [weak self] message in
                        self?.complete(.failure(message), id: id)
                    }, update: { _ in })
                    guard attempt == id else { return }
                    state = .recording
                    setLimit(id: id, seconds: 15, message: L10n.text("dictionary.error.recordTimeout"))
                } catch {
                    complete(.failure(error.localizedDescription), id: id)
                }
            }
        } catch {
            state = .failure(error.localizedDescription)
        }
    }

    func stop() {
        guard state == .recording, let id = attempt, let speech else { return }
        speech.endInput()
        state = .recognizing
        setLimit(id: id, seconds: 15, message: L10n.text("dictionary.error.recognitionTimeout"))
        work = Task { [weak self] in
            do {
                let alias = try await speech.finish()
                self?.complete(alias.isEmpty ? .failure(L10n.text("dictionary.error.noPronunciation")) : .proposal(alias), id: id)
            } catch {
                self?.complete(.failure(error.localizedDescription), id: id)
            }
        }
    }

    func cancel() {
        if let attempt { complete(.idle, id: attempt) }
        else { state = .idle }
    }

    private func complete(_ result: State, id: UUID) {
        guard attempt == id else { return }
        attempt = nil
        limit?.cancel()
        limit = nil
        work?.cancel()
        work = nil
        speech?.cancel()
        speech = nil
        state = result
    }

    private func setLimit(id: UUID, seconds: Int, message: String) {
        limit?.cancel()
        limit = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            self?.complete(.failure(message), id: id)
        }
    }
}
