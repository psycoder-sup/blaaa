import AVFoundation
import Speech
import OptionTalkCore

struct TalkError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private enum SpeechInputError: LocalizedError {
    case noInput, noRecording

    var errorDescription: String? {
        L10n.text(self == .noInput ? "speech.noInput" : "speech.noAudio")
    }
}

enum LocalModule {
    case speech(SpeechTranscriber), dictation(DictationTranscriber)
    var module: any SpeechModule {
        switch self { case .speech(let t): return t; case .dictation(let t): return t }
    }
    var name: String {
        switch self { case .speech: return L10n.text("speech.transcriber"); case .dictation: return L10n.text("speech.dictationTranscriber") }
    }
    static func select(_ identifier: String) async throws -> LocalModule {
        let requested = Locale(identifier: identifier)
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) {
            return .speech(SpeechTranscriber(locale: locale, preset: .progressiveTranscription))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: requested) {
            return .dictation(DictationTranscriber(locale: locale, preset: .progressiveShortDictation))
        }
        throw TalkError(L10n.text("speech.unsupportedLocale", identifier))
    }
}

enum AudioMeter {
    static let maximumLevel = 24

    static func displayLevel(_ level: Int) -> CGFloat {
        pow(CGFloat(level) / CGFloat(maximumLevel), 0.75)
    }

    static func level(of buffer: AVAudioPCMBuffer) -> Int {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let channels = Int(buffer.format.channelCount)
        let sampleStride = buffer.stride
        func meanSquare(sample: (Int, Int) -> Double) -> Double {
            var loudest = 0.0
            for channel in 0..<channels {
                var sum = 0.0
                for frame in 0..<frames {
                    let value = sample(channel, frame * sampleStride)
                    sum += value * value
                }
                loudest = max(loudest, sum / Double(frames))
            }
            return loudest
        }

        let power: Double
        if let samples = buffer.floatChannelData {
            power = meanSquare { Double(samples[$0][$1]) }
        } else if let samples = buffer.int16ChannelData {
            power = meanSquare { Double(samples[$0][$1]) / 32768 }
        } else if let samples = buffer.int32ChannelData {
            power = meanSquare { Double(samples[$0][$1]) / 2147483648 }
        } else {
            return 0
        }
        guard power.isFinite, power > 0 else { return 0 }
        // Quantize the visual meter between -60 and -8 dBFS.
        let normalized = (10 * log10(power) + 60) / 52
        return Int((min(max(normalized, 0), 1) * Double(maximumLevel)).rounded())
    }
}

/// Converter and continuation are used only on the audio queue. No microphone buffer escapes its tap lifetime.
final class AudioBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "OptionTalk.audio")
    private let converter: AnalyzerInputConverter
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    private var stopped = false
    private var sawBuffer = false
    private var acceptedInput = false
    private var meterLevel = 0
    private let spectrum = SpectrumMeter()
    private let firstInput = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    init(format: AVAudioFormat, continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation) {
        converter = AnalyzerInputConverter(analyzerFormat: format); self.continuation = continuation
    }
    func feed(_ buffer: AVAudioPCMBuffer) {
        // Synchronous serial access keeps AVAudioEngine's reusable buffer valid during conversion.
        queue.sync {
            guard !stopped, buffer.frameLength > 0 else { return }
            if !sawBuffer {
                sawBuffer = true
                let frames = buffer.frameLength
                Task { @MainActor in PipelineDiagnostics.shared.record("AUDIO_FIRST_BUFFER", fields: ["frames": String(frames)]) }
            }
            do {
                let inputs = try converter.convert(buffer, at: nil)
                meterLevel = AudioMeter.level(of: buffer)
                spectrum.feed(buffer)
                for input in inputs { continuation.yield(input) }
                if !inputs.isEmpty && !acceptedInput {
                    acceptedInput = true
                    firstInput.continuation.yield(())
                    firstInput.continuation.finish()
                }
            } catch {
                stopped = true
                firstInput.continuation.finish()
                continuation.finish(throwing: error)
            }
        }
    }
    var hasInput: Bool { queue.sync { acceptedInput } }
    var inputLevel: Int { queue.sync { meterLevel } }
    var inputBands: BandSnapshot { spectrum.snapshot }

    func waitForFirstInput(timeout: Duration) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [firstInput] in
                var iterator = firstInput.stream.makeAsyncIterator()
                let received: Void? = await iterator.next()
                try Task.checkCancellation()
                guard received != nil else { throw TalkError(L10n.text("speech.inputClosed")) }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SpeechInputError.noInput
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    func end() {
        queue.sync {
            guard !stopped else { return }; stopped = true
            firstInput.continuation.finish()
            do { for input in try converter.flush() { continuation.yield(input) }; continuation.finish() }
            catch { continuation.finish(throwing: error) }
        }
    }
}

/// One analyzer and its original module. The preloaded instance can be claimed only once.
@MainActor final class PreparedSpeech {
    let name: String
    private var configuration: (LocalModule, SpeechAnalyzer, AVAudioFormat)?

    private init(module: LocalModule, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
        name = module.name
        configuration = (module, analyzer, format)
    }

    static func make(module: LocalModule, preload: Bool, isCurrent: () -> Bool = { true }) async throws -> PreparedSpeech {
        guard await AssetInventory.status(forModules: [module.module]) == .installed else {
            throw TalkError(L10n.text("speech.installModel"))
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module.module]) else {
            throw TalkError(L10n.text("speech.noFormat"))
        }
        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        let analyzer = SpeechAnalyzer(modules: [module.module], options: options)
        if preload && isCurrent() { try await analyzer.prepareToAnalyze(in: format) }
        try Task.checkCancellation()
        return PreparedSpeech(module: module, analyzer: analyzer, format: format)
    }

    func take() throws -> (LocalModule, SpeechAnalyzer, AVAudioFormat) {
        guard let configuration else { throw TalkError(L10n.text("speech.usedAnalyzer")) }
        self.configuration = nil
        return configuration
    }
}

/// Asset availability is independent of keeping an analyzer warm for the selected engine.
@MainActor struct AppleSpeechPreparation {
    let name: String
    let available: Bool
    let speech: PreparedSpeech?

    static func load(locale: String, download: Bool, preload: Bool, isCurrent: () -> Bool,
                     reportDownload: (Progress) -> Void = { _ in }) async throws -> AppleSpeechPreparation {
        let chosen = try await LocalModule.select(locale)
        switch await AssetInventory.status(forModules: [chosen.module]) {
        case .unsupported: throw TalkError(L10n.text("models.unsupported"))
        case .installed: break
        default:
            guard download else { return .init(name: chosen.name, available: false, speech: nil) }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [chosen.module]) {
                guard isCurrent() else { throw CancellationError() }
                reportDownload(request.progress)
                try await request.downloadAndInstall()
            }
        }
        guard await AssetInventory.status(forModules: [chosen.module]) == .installed else {
            throw TalkError(L10n.text("speech.installModel"))
        }
        // Asset lookup/download can suspend across an engine or locale switch.
        let speech = preload && isCurrent() ? try await PreparedSpeech.make(module: chosen, preload: true, isCurrent: isCurrent) : nil
        return .init(name: chosen.name, available: true, speech: speech)
    }
}

@MainActor protocol DictationSpeech {
    var inputLevel: Int { get }
    var inputBands: BandSnapshot { get }
    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws
    func endInput()
    func finish() async throws -> String
    func cancel()
}

@MainActor final class SpeechSession: DictationSpeech {
    private lazy var engine = AVAudioEngine()
    private(set) var analyzer: SpeechAnalyzer?
    private var bridge: AudioBridge?
    private var results: Task<Void, Error>?
    private var tapped = false
    private var receivedInput = false
    private var cancelled = false
    private(set) var transcript = Transcript()
    var inputLevel: Int { bridge?.inputLevel ?? 0 }
    var inputBands: BandSnapshot { bridge?.inputBands ?? .zero }

    private func prepare(locale: String, preloaded: PreparedSpeech? = nil, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        PipelineDiagnostics.shared.record("SPEECH_PREPARE", fields: ["preloaded": String(preloaded != nil)])
        let prepared: PreparedSpeech
        if let preloaded { prepared = preloaded }
        else { prepared = try await PreparedSpeech.make(module: LocalModule.select(locale), preload: false) }
        try Task.checkCancellation(); guard !cancelled else { throw CancellationError() }
        let (module, analyzer, format) = try prepared.take()
        self.analyzer = analyzer
        results = Task { [weak self] in
            do {
            switch module {
            case .speech(let t):
                for try await result in t.results {
                    guard let self, !self.cancelled else { return }
                    self.transcript.accept(String(result.text.characters), isFinal: result.isFinal)
                    if result.isFinal { PipelineDiagnostics.shared.record("FINAL_RESULT", fields: ["characters": String(result.text.characters.count)]) }
                    update(self.transcript.display)
                }
            case .dictation(let t):
                for try await result in t.results {
                    guard let self, !self.cancelled else { return }
                    self.transcript.accept(String(result.text.characters), isFinal: result.isFinal)
                    if result.isFinal { PipelineDiagnostics.shared.record("FINAL_RESULT", fields: ["characters": String(result.text.characters.count)]) }
                    update(self.transcript.display)
                }
            }
            } catch {
                if let self, !self.cancelled { onFailure(L10n.text("speech.recognitionError", error.localizedDescription)) }
                throw error
            }
        }
        let (stream, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        let bridge = AudioBridge(format: format, continuation: continuation); self.bridge = bridge
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation(); guard !cancelled else { throw CancellationError() }
        PipelineDiagnostics.shared.record("ANALYZER_STARTED")
    }
    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        try await prepare(locale: locale, preloaded: preloaded, onFailure: onFailure, update: update)
        guard let bridge else { throw TalkError(L10n.text("speech.noBridge")) }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw TalkError(L10n.text("speech.noMic")) }
        try input.__installTap(onBus: 0, bufferSize: 1024, format: inputFormat, error: (), block: { buffer, _ in bridge.feed(buffer) })
        tapped = true
        engine.prepare(); try engine.start()
        PipelineDiagnostics.shared.record("MIC_ENGINE_STARTED", fields: ["sampleRate": String(inputFormat.sampleRate), "channels": String(inputFormat.channelCount)])
        do { try await bridge.waitForFirstInput(timeout: .seconds(3)) }
        catch {
            if !Task.isCancelled { PipelineDiagnostics.shared.record("MIC_INPUT_NOT_READY") }
            throw error
        }
        try Task.checkCancellation()
        PipelineDiagnostics.shared.record("AUDIO_INPUT_READY")
    }
    func runFixture(locale: String, preloaded: PreparedSpeech?, url: URL, firstInputDelay: Duration) async throws -> String {
        try await prepare(locale: locale, preloaded: preloaded, onFailure: { _ in }, update: { _ in })
        guard let bridge else { throw TalkError(L10n.text("speech.noBridge")) }
        async let ready: Void = bridge.waitForFirstInput(timeout: .seconds(3))
        try await Task.sleep(for: firstInputDelay)
        guard firstInputDelay == .zero || !bridge.hasInput else { throw TalkError("파일을 읽기 전에 입력이 준비됐습니다.") }
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { throw TalkError("파일 버퍼를 만들지 못했습니다.") }
        while file.framePosition < file.length {
            try Task.checkCancellation(); try file.read(into: buffer)
            bridge.feed(buffer); await Task.yield()
        }
        try await ready
        PipelineDiagnostics.shared.record("FIXTURE_INPUT_FINISHED", fields: ["frames": String(file.length)])
        return try await finish()
    }

    func checkEmptyInput(locale: String, quickRelease: Bool) async throws {
        try await prepare(locale: locale, onFailure: { _ in }, update: { _ in })
        guard let bridge else { throw TalkError(L10n.text("speech.noBridge")) }
        if !quickRelease {
            do {
                try await bridge.waitForFirstInput(timeout: .milliseconds(100))
                throw TalkError("빈 입력이 준비 상태로 처리됐습니다.")
            } catch SpeechInputError.noInput {
                PipelineDiagnostics.shared.record("FIXTURE_NO_BUFFER_TIMEOUT_PASS")
            }
            return
        }
        let waiting = Task { try await bridge.waitForFirstInput(timeout: .seconds(3)) }
        var machine = SessionMachine()
        guard machine.begin() != nil else { throw TalkError("검사 세션을 시작하지 못했습니다.") }
        try await Task.sleep(for: .milliseconds(20))
        guard machine.release() == nil, machine.phase == .idle else {
            throw TalkError("첫 입력 전 해제가 준비를 취소하지 못했습니다.")
        }
        let releaseTime = ContinuousClock.now
        waiting.cancel()
        do {
            try await waiting.value
            throw TalkError("해제된 빈 입력이 준비 상태로 처리됐습니다.")
        } catch is CancellationError {
            guard releaseTime.duration(to: .now) < .seconds(1) else { throw TalkError("첫 입력 전 해제 처리가 지연됐습니다.") }
            PipelineDiagnostics.shared.record("FIXTURE_EARLY_RELEASE_PASS")
        }
        do {
            _ = try await finish()
            throw TalkError("빈 입력 최종 처리가 시작됐습니다.")
        } catch SpeechInputError.noRecording {
            PipelineDiagnostics.shared.record("FIXTURE_EMPTY_FINALIZE_BLOCKED")
        }
    }
    private func stopAudio() {
        if tapped { engine.stop(); engine.inputNode.removeTap(onBus: 0); tapped = false }
        bridge?.end(); bridge = nil
    }
    func endInput() {
        if bridge?.hasInput == true { receivedInput = true }
        stopAudio()
    }
    func finish() async throws -> String {
        endInput()
        guard receivedInput else { throw SpeechInputError.noRecording }
        PipelineDiagnostics.shared.record("FINALIZE_BEGIN")
        guard let analyzer else { throw TalkError(L10n.text("speech.noSession")) }
        defer { self.analyzer = nil; results = nil }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await results?.value
        PipelineDiagnostics.shared.record("FINALIZE_DONE", fields: ["characters": String(transcript.finalized.count)])
        try Task.checkCancellation(); guard !cancelled else { throw CancellationError() }
        return transcript.finalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func cancel() {
        cancelled = true; stopAudio()
        results?.cancel(); results = nil
        let finishing = analyzer
        analyzer = nil
        if let finishing { Task { await finishing.cancelAndFinishNow() } }
    }
}

extension DictationSpeech { var inputBands: BandSnapshot { .zero } }
