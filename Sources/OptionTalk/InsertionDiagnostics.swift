import Foundation

/// A request trace accepts only metadata states, never editor or clipboard contents.
@MainActor final class InsertionRequest {
    enum DeliveryState: String { case verified, unconfirmed, notDelivered, protected, stale }
    enum Route: String { case direct, paste, none }
    enum ValueState: String { case verified, unchanged, different, unavailable }
    enum ClipboardState: String { case borrowed, restored, newerCopy, restoreFailed, posted, rejected }
    private let context: [String: String]
    private let sink: @MainActor (String, [String: String]) -> Void

    init(id: UUID = UUID(), bundleID: String?,
         build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
         sink: @escaping @MainActor (String, [String: String]) -> Void = { PipelineDiagnostics.shared.record($0, fields: $1) }) {
        // Bundle identifiers are metadata, but reject separators that could forge a log entry.
        let validID = bundleID.flatMap { value -> String? in
            guard !value.isEmpty, value.count <= 200,
                  value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-").contains($0) }) else { return nil }
            return value
        }
        context = ["request": id.uuidString, "app": validID ?? "unknown",
                   "build": build.allSatisfy({ $0.isNumber }) ? build : "development"]
        self.sink = sink
    }

    private func record(_ event: String, _ fields: [String: String]) {
        sink(event, context.merging(fields) { _, new in new })
    }
    func ended(_ state: DeliveryState) { record("INSERT_COMPLETE", ["state": state.rawValue]) }
    func captured(_ success: Bool) { record("INSERT_CAPTURE", ["captured": String(success)]) }
    func route(_ route: Route, allowPaste: Bool, web: Bool) {
        record("INSERT_ROUTE", ["route": route.rawValue, "allowPaste": String(allowPaste), "web": String(web)])
    }
    func response(_ code: Int32) { record("INSERT_RESPONSE", ["route": "direct", "code": String(code)]) }
    func verification(_ state: ValueState, route: Route) {
        record("INSERT_VERIFY", ["route": route.rawValue, "state": state.rawValue])
    }
    func clipboard(_ state: ClipboardState) { record("INSERT_CLIPBOARD", ["state": state.rawValue]) }
    func recovery(_ outcome: ClipboardPaste.CopyOutcome) { record("INSERT_RECOVERY", ["outcome": outcome.rawValue]) }
}
