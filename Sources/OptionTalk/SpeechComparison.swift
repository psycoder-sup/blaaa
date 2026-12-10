#if DEBUG && OPTIONTALK_SPEECH_COMPARISON
import AppKit
import Speech
import SwiftUI

enum SpeechComparison {
    static let locale = "ko-KR"
    static let names = ["윤새별", "한가람", "누리봇", "별무리"]
    static let ordinaryWords = ["도서관", "우산", "사과", "편지"]
    static let defaultHints = names.joined(separator: ", ")
    static var fixtureURL: URL? { Bundle.main.url(forResource: "KoreanComparison", withExtension: "aiff") }

    enum Variant: String, CaseIterable, Identifiable {
        case speech = "SpeechTranscriber"
        case dictation = "DictationTranscriber · 힌트 끔"
        case hinted = "DictationTranscriber · 힌트 켬"
        var id: Self { self }

        func makeModule() async throws -> LocalModule {
            let requested = Locale(identifier: SpeechComparison.locale)
            switch self {
            case .speech:
                guard SpeechTranscriber.isAvailable else {
                    throw TalkError("이 기기에서 SpeechTranscriber를 지원하지 않습니다.")
                }
                guard let module = await LocalModule.speech(for: requested) else {
                    throw TalkError("SpeechTranscriber에서 \(SpeechComparison.locale)을 지원하지 않습니다.")
                }
                return module
            case .dictation, .hinted:
                guard let module = await LocalModule.dictation(for: requested) else {
                    throw TalkError("DictationTranscriber에서 \(SpeechComparison.locale)을 지원하지 않습니다.")
                }
                return module
            }
        }
    }

    static func context(for variant: Variant, hints: String) throws -> AnalysisContext? {
        guard variant == .hinted else { return nil }
        let phrases = hints.components(separatedBy: CharacterSet(charactersIn: ",").union(.newlines))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard (1...100).contains(phrases.count), phrases.allSatisfy({
            $0.count <= 40 && $0.split(whereSeparator: \.isWhitespace).count <= 2
        }) else {
            throw TalkError("쉼표로 구분한 짧은 힌트를 1~100개 입력하세요. 힌트마다 최대 두 단어, 40자입니다.")
        }
        let context = AnalysisContext()
        context.contextualStrings[.general] = phrases
        return context
    }

    static func ready(_ module: LocalModule, download: Bool) async throws {
        switch await AssetInventory.status(forModules: [module.module]) {
        case .installed:
            return
        case .unsupported:
            throw TalkError("\(module.name)의 \(locale) 모델을 이 기기에서 지원하지 않습니다.")
        case .supported, .downloading:
            guard download else {
                throw TalkError("\(module.name)의 \(locale) 모델이 설치되지 않았습니다. ‘모델 설치’를 먼저 실행하세요.")
            }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module.module]) {
                try await request.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [module.module]) == .installed else {
                throw TalkError("\(module.name)의 \(locale) 모델을 아직 사용할 수 없습니다.")
            }
        @unknown default:
            throw TalkError("\(module.name)의 \(locale) 모델 설치 상태를 확인하지 못했습니다.")
        }
    }

    @MainActor static func run(_ variant: Variant, hints: String, fixture url: URL) async throws -> String {
        let context = try context(for: variant, hints: hints)
        let module = try await variant.makeModule()
        try await ready(module, download: false)
        let prepared = try await PreparedSpeech.make(module: module, preload: true) { analyzer in
            if let context { try await analyzer.setContext(context) }
        }
        let session = SpeechSession()
        let result: (text: String, first: Duration?, final: Duration)
        do {
            result = try await session.measureFixture(prepared: prepared, url: url)
        } catch {
            session.cancel()
            throw error
        }
        return [
            variant.rawValue,
            "첫 결과 \(result.first.map(milliseconds) ?? "없음") · 최종 \(milliseconds(result.final))",
            result.text.isEmpty ? "전사 결과 없음" : result.text,
            "이름 및 고유명사 \(score(names, in: result.text))",
            "일반 단어 \(score(ordinaryWords, in: result.text))"
        ].joined(separator: "\n")
    }

    private static func milliseconds(_ duration: Duration) -> String {
        let parts = duration.components
        let value = Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        return String(format: "%.1f ms", value)
    }

    private static func score(_ references: [String], in transcript: String) -> String {
        let normalized = transcript.precomposedStringWithCanonicalMapping.filter { $0.isLetter || $0.isNumber }
        let matched = references.filter { normalized.contains($0) }
        let details = references.map { matched.contains($0) ? "\($0) ✓" : "\($0) ✗" }
        return "\(matched.count)/\(references.count) · \(details.joined(separator: ", "))"
    }
}

private struct SpeechComparisonView: View {
    @State private var fixture: URL?
    @State private var variant = SpeechComparison.Variant.speech
    @State private var hints = SpeechComparison.defaultHints
    @State private var running = false
    @State private var output = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("번들 샘플 선택") {
                    fixture = SpeechComparison.fixtureURL
                    output = fixture == nil ? "번들에서 한국어 비교 오디오를 찾지 못했습니다." : ""
                }
                Text(fixture?.lastPathComponent ?? "선택된 오디오 파일 없음")
                    .foregroundStyle(.secondary)
            }
            Picker("모델", selection: $variant) {
                ForEach(SpeechComparison.Variant.allCases) { variant in
                    Text(variant.rawValue).tag(variant)
                }
            }
            .pickerStyle(.segmented)
            TextField("Dictation 힌트 (쉼표로 구분)", text: $hints)
            HStack {
                Button("선택 모델 실행") { run([variant]) }.disabled(fixture == nil)
                Button("세 가지 비교") { run(SpeechComparison.Variant.allCases) }.disabled(fixture == nil)
                Button("선택 모델 설치") { install() }
                if running { ProgressView().controlSize(.small) }
            }
            Text("한국어 합성 음성 · 첫 오디오 입력부터 측정 · 모델 준비 시간 제외")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(output).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(20)
        .disabled(running)
    }

    private func run(_ variants: [SpeechComparison.Variant]) {
        guard let fixture else { return }
        running = true
        output = ""
        let input = hints
        Task { @MainActor in
            defer { running = false }
            for variant in variants {
                let report: String
                do { report = try await SpeechComparison.run(variant, hints: input, fixture: fixture) }
                catch { report = "\(variant.rawValue)\n\(error.localizedDescription)" }
                if !output.isEmpty { output += "\n\n" }
                output += report
            }
        }
    }

    private func install() {
        running = true
        let selected = variant
        Task { @MainActor in
            defer { running = false }
            do {
                let module = try await selected.makeModule()
                try await SpeechComparison.ready(module, download: true)
                output = "\(selected.rawValue) · 모델 준비 완료"
            } catch {
                output = "\(selected.rawValue)\n\(error.localizedDescription)"
            }
        }
    }
}

@MainActor private final class SpeechComparisonDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--speech-comparison" {
            guard arguments.count == 1 || arguments == ["--speech-comparison", "--install-models"] else {
                print("Usage: OptionTalkDebug --speech-comparison [--install-models]")
                exit(2)
            }
            Task { await runCommandLine(download: arguments.count == 2) }
            return
        }
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "OptionTalk 음성 모델 비교"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SpeechComparisonView())
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func runCommandLine(download: Bool) async {
        guard let fixture = SpeechComparison.fixtureURL else {
            print("번들에서 한국어 비교 오디오를 찾지 못했습니다.")
            exit(1)
        }
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(SpeechComparison.locale)")
        print("첫 오디오 입력부터 측정 · 모델 준비 시간 제외\n")
        var failed = false
        for variant in SpeechComparison.Variant.allCases {
            do {
                if download {
                    let module = try await variant.makeModule()
                    try await SpeechComparison.ready(module, download: true)
                }
                print(try await SpeechComparison.run(variant, hints: SpeechComparison.defaultHints, fixture: fixture))
            } catch {
                print("\(variant.rawValue)\n\(error.localizedDescription)")
                failed = true
            }
            print()
        }
        exit(failed ? 1 : 0)
    }
}

@MainActor enum SpeechComparisonApp {
    static func run() {
        let app = NSApplication.shared
        let delegate = SpeechComparisonDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
#endif
