import AVFoundation
import FluidAudio
import Foundation

enum NanoRecognitionLanguage: String, CaseIterable {
    case automatic, korean
    var language: CohereAsrConfig.Language? { self == .korean ? .korean : nil }
    var title: String { L10n.text(self == .korean ? "models.nanoKorean" : "models.nanoAutomatic") }
}

/// Predictions wait for the preceding request, including a cancelled Core ML preview.
actor NanoSpeechRuntime {
    static let sampleRate = 16_000

    static var modelDirectory: URL {
        let root: URL
        if let path = ProcessInfo.processInfo.environment["BLAAA_NANO_MODEL_DIR"], !path.isEmpty {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            root = URL.applicationSupportDirectory.appending(path: "Blaaa/Models/Cohere-Nano/q8", directoryHint: .isDirectory)
        }
        return resolveModelDirectory(root: root)
    }

    static func resolveModelDirectory(root: URL) -> URL {
        guard let generation = try? FileManager.default.destinationOfSymbolicLink(
            atPath: root.appending(path: "current").path
        ) else { return root }
        return URL(fileURLWithPath: generation, isDirectory: true, relativeTo: root).absoluteURL
    }

    static func loadInstalled() async throws -> NanoSpeechRuntime? {
        let directory = modelDirectory
        guard FileManager.default.fileExists(atPath: directory.appending(path: "vocab.json").path) else { return nil }
        return try await NanoSpeechRuntime(directory: directory)
    }

    private let pipeline = CoherePipeline()
    private let models: CoherePipeline.LoadedModels
    private var prediction: Task<String, Error>?
    private var predictionID: UUID?

    init(directory: URL) async throws {
        models = try await CoherePipeline.loadModels(
            encoderDir: directory, decoderDir: directory, vocabDir: directory,
            model: .transcribe2Nano, wordTimestamps: false
        )
    }

    func decode(_ samples: [Float], final: Bool, recognitionLanguage: NanoRecognitionLanguage = .automatic) async throws -> String {
        try Task.checkCancellation()
        let preceding = prediction
        let id = UUID()
        predictionID = id
        let work = Task { [pipeline, models] in
            _ = await preceding?.result
            try Task.checkCancellation()

            let result = try await pipeline.transcribeLong(
                audio: samples, models: models, language: recognitionLanguage.language, transcriptMode: .verbatim,
                chunking: .pauseAligned(maxSeconds: 20, searchSeconds: 4), skipSilentWindows: true
            )
            try Task.checkCancellation()
            if final && result.cappedWindows > 0 {
                throw TalkError(L10n.text("nano.tooLong"))
            }
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        prediction = work
        defer {
            if predictionID == id { prediction = nil; predictionID = nil }
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

/// The tap supplies a reusable buffer. Convert synchronously and yield owned samples.
final class NanoAudioInput: @unchecked Sendable {
    let stream: AsyncThrowingStream<[Float], Error>
    private let continuation: AsyncThrowingStream<[Float], Error>.Continuation
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let converted: AVAudioPCMBuffer
    private var ended = false
    private var meterLevel = 0
    private let spectrum = SpectrumMeter()

    var inputLevel: Int { lock.withLock { meterLevel } }
    var inputBands: BandSnapshot { spectrum.snapshot }

    init(format: AVAudioFormat) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let output = AVAudioFormat(standardFormatWithSampleRate: Double(NanoSpeechRuntime.sampleRate), channels: 1),
              let converter = AVAudioConverter(from: format, to: output),
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4096) else {
            throw TalkError(L10n.text("nano.noConversion"))
        }
        self.converter = converter
        self.converted = converted
        (stream, continuation) = AsyncThrowingStream.makeStream()
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !ended, buffer.frameLength > 0 else { return }
            meterLevel = AudioMeter.level(of: buffer)
            spectrum.feed(buffer)
            convert(buffer)
        }
    }

    func end() {
        lock.withLock {
            guard !ended else { return }
            convert(nil)
            ended = true
            continuation.finish()
        }
    }

    private func convert(_ input: AVAudioPCMBuffer?) {
        var pending = input
        while true {
            var error: NSError?
            converted.frameLength = 0
            let status = converter.convert(to: converted, error: &error) { _, status in
                if let buffer = pending {
                    pending = nil
                    status.pointee = .haveData
                    return buffer
                }
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if status == .error {
                ended = true
                continuation.finish(throwing: error.map { $0 as Error } ?? TalkError(L10n.text("nano.conversionFailed")))
                return
            }
            if let channel = converted.floatChannelData?[0], converted.frameLength > 0 {
                continuation.yield(Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength))))
            }
            guard status == .haveData else { return }
        }
    }
}

@MainActor final class NanoSpeechSession: DictationSpeech {
    private enum Phase { case idle, listening, ended, cancelled }
    private static let firstPreview = 9_600
    private static let previewStride = 7_680
    private static let previewWindow = 10 * NanoSpeechRuntime.sampleRate
    private static let captureLimit = 121 * NanoSpeechRuntime.sampleRate

    let recognitionLanguage: NanoRecognitionLanguage
    private let runtime: NanoSpeechRuntime
    private let fixture: (url: URL, speed: Double)?
    private let previewsEnabled: Bool
    private lazy var engine = AVAudioEngine()
    private var phase = Phase.idle
    private var input: NanoAudioInput?
    private var tapped = false
    private var samples: [Float] = []
    private var lastPreviewSample = 0
    private var lastPreviewText = ""
    private var reader: Task<Void, Error>?
    private var preview: Task<Void, Never>?
    private var fixturePlayer: Task<Void, Never>?

    var inputLevel: Int { input?.inputLevel ?? 0 }
    var inputBands: BandSnapshot { input?.inputBands ?? .zero }

    init(runtime: NanoSpeechRuntime, fixture: (url: URL, speed: Double)? = nil, previewsEnabled: Bool = true, recognitionLanguage: NanoRecognitionLanguage = .automatic) {
        self.recognitionLanguage = recognitionLanguage
        self.runtime = runtime
        self.fixture = fixture
        self.previewsEnabled = previewsEnabled
    }

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        try Task.checkCancellation()
        guard phase == .idle else { throw CancellationError() }

        if let fixture {
            let file = try AVAudioFile(forReading: fixture.url)
            let source = try NanoAudioInput(format: file.processingFormat)
            listen(to: source, onFailure: onFailure, update: update)
            fixturePlayer = Task {
                do {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else {
                        throw TalkError("Fixture audio buffer could not be allocated.")
                    }
                    let start = ContinuousClock.now
                    while file.framePosition < file.length {
                        try file.read(into: buffer)
                        let seconds = Double(file.framePosition) / file.processingFormat.sampleRate / fixture.speed
                        try await Task.sleep(until: start + .seconds(seconds), clock: .continuous)
                        source.feed(buffer)
                    }
                } catch is CancellationError {
                } catch {
                    onFailure(error.localizedDescription)
                }
            }
            return
        }

        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        let source = try NanoAudioInput(format: format)
        try node.__installTap(onBus: 0, bufferSize: 1024, format: format, error: (), block: { buffer, _ in source.feed(buffer) })
        tapped = true
        listen(to: source, onFailure: onFailure, update: update)
        engine.prepare()
        try engine.start()
        try await waitForInput()
    }

    private func waitForInput() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while samples.isEmpty {
            guard ContinuousClock.now < deadline else { throw TalkError(L10n.text("nano.noInput")) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func listen(to source: NanoAudioInput, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) {
        input = source
        phase = .listening
        reader = Task { [weak self] in
            do {
                for try await chunk in source.stream {
                    guard let self, !Task.isCancelled else { return }
                    guard samples.count + chunk.count <= Self.captureLimit else {
                        throw TalkError(L10n.text("nano.recordingLimit"))
                    }
                    samples.append(contentsOf: chunk)
                    schedulePreview(update: update, onFailure: onFailure)
                }
            } catch {
                if self?.phase == .listening { onFailure(error.localizedDescription) }
                throw error
            }
        }
    }

    private func schedulePreview(update: @escaping (String) -> Void, onFailure: @escaping (String) -> Void) {
        guard previewsEnabled, phase == .listening, preview == nil,
              samples.count >= max(Self.firstPreview, lastPreviewSample + Self.previewStride) else { return }
        let window = Array(samples.suffix(Self.previewWindow))
        let rolled = window.count < samples.count
        lastPreviewSample = samples.count
        preview = Task { [weak self, runtime, recognitionLanguage] in
            defer { self?.preview = nil }
            do {
                let decoded = try await runtime.decode(window, final: false, recognitionLanguage: recognitionLanguage)
                guard let self, phase == .listening, !Task.isCancelled, !decoded.isEmpty else { return }
                let value = rolled ? "… " + decoded : decoded
                if value != lastPreviewText {
                    lastPreviewText = value
                    update(value)
                }
            } catch {
                if let self, phase == .listening, !Task.isCancelled { onFailure(error.localizedDescription) }
            }
        }
    }

    func endInput() {
        guard phase == .listening else { return }
        phase = .ended
        preview?.cancel()
        stopCapture()
    }

    func finish() async throws -> String {
        guard phase == .ended else { throw CancellationError() }
        try await reader?.value
        try Task.checkCancellation()
        guard phase == .ended else { throw CancellationError() }
        return try await runtime.decode(samples, final: true, recognitionLanguage: recognitionLanguage)
    }

    func cancel() {
        phase = .cancelled
        preview?.cancel()
        reader?.cancel()
        stopCapture()
        samples = []
    }

    private func stopCapture() {
        fixturePlayer?.cancel()
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            tapped = false
        }
        input?.end()
        input = nil
    }
}
