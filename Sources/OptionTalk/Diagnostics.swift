import Foundation

/// Records event/phase metadata only. Never accepts transcript or audio payloads.
@MainActor final class PipelineDiagnostics {
    static let shared = PipelineDiagnostics()
    let url = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("diagnostics/events.log")
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    func record(_ event: String, fields: [String: String] = [:]) {
        let line = ([formatter.string(from: Date()), event] + fields.keys.sorted().map { "\($0)=\(fields[$0]!)" }).joined(separator: " ") + "\n"
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber, size.intValue > 131072 {
            let previous = url.appendingPathExtension("previous")
            try? fm.removeItem(at: previous); try? fm.moveItem(at: url, to: previous)
        }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }; _ = try? file.seekToEnd(); try? file.write(contentsOf: Data(line.utf8))
        }
    }
}
