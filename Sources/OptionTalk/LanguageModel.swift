import OptionTalkCore
import Speech

enum LanguageModelState {
    case needsDownload
    case unsupported
    case failed(String)
    case ready(PreparedSpeech?)
}

@MainActor enum LanguageModel {
    static func prepare(_ language: DictationLanguage, download: Bool) async -> LanguageModelState {
        do {
            let module = try await LocalModule.select(language.rawValue)
            switch await AssetInventory.status(forModules: [module.module]) {
            case .unsupported: return .unsupported
            case .installed: break
            default:
                guard download else { return .needsDownload }
                try Task.checkCancellation()
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module.module]) {
                    try Task.checkCancellation()
                    try await request.downloadAndInstall()
                }
            }
            try Task.checkCancellation()
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_BEGIN", fields: ["locale": language.rawValue])
            let prepared = try await PreparedSpeech.make(module: module, preload: true)
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_READY", fields: ["locale": language.rawValue])
            return .ready(prepared)
        } catch is UnsupportedSpeechLocale {
            return .unsupported
        } catch is SpeechAssetsMissing {
            return .needsDownload
        } catch {
            if !Task.isCancelled {
                PipelineDiagnostics.shared.record("MODEL_PRELOAD_FAILED", fields: ["locale": language.rawValue])
            }
            return .failed(error.localizedDescription)
        }
    }
}
