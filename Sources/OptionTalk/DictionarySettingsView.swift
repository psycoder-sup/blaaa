import AppKit
import OptionTalkCore
import SwiftUI

enum DictionaryRoute {
    case browse, edit(UUID), selectAlias(UUID)
}

@MainActor final class DictionaryEditor: ObservableObject {
    struct Draft: Identifiable {
        var id = UUID()
        var spelling = ""
        var aliases: [String] = []
        var pendingAlias = ""
        var transcriptID: UUID?
        var isExisting = false

        init(transcriptID: UUID? = nil) { self.transcriptID = transcriptID }
        init(entry: DictionaryEntry) {
            id = entry.id
            spelling = entry.spelling
            aliases = entry.aliases
            isExisting = true
        }

        mutating func addAlias(_ alias: String) throws {
            guard !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DictionaryStore.Validation.blankAlias }
            guard !aliases.contains(alias) else { throw DictionaryStore.Validation.duplicateAlias }
            guard alias.rangeOfCharacter(from: .newlines) == nil else { throw DictionaryStore.Validation.multiline }
            aliases.append(alias)
        }

        func entry() throws -> DictionaryEntry {
            var draft = self
            if !pendingAlias.isEmpty { try draft.addAlias(pendingAlias) }
            return .init(id: id, spelling: spelling, aliases: draft.aliases)
        }
    }

    @Published var draft: Draft?
    @Published var message: String?

    func navigate(_ route: DictionaryRoute, entries: [DictionaryEntry], transcriptID: UUID?) {
        switch route {
        case .browse:
            break
        case let .edit(id):
            guard let entry = entries.first(where: { $0.id == id }) else {
                message = L10n.text("dictionary.deleted")
                return
            }
            open(.init(entry: entry))
        case let .selectAlias(id):
            guard id == transcriptID, draft?.transcriptID != id else { return }
            open(.init(transcriptID: id))
        }
    }

    func open(_ next: Draft) {
        guard draft?.id != next.id else { return }
        guard draft == nil else { message = L10n.text("dictionary.pendingEdit"); return }
        draft = next
        message = nil
    }

    func clear() {
        draft = nil
        message = nil
    }
}

struct DictionarySettingsView: View {
    static let messageAnchor = "BlaaaDictionaryMessage"
    @ObservedObject var editor: DictionaryEditor
    @ObservedObject var model: AppModel
    @ObservedObject var store: DictionaryStore
    @ObservedObject var capture: PronunciationCapture
    @State private var query = ""

    private var entries: [DictionaryEntry] {
        store.entries.filter { entry in
            query.isEmpty || entry.spelling.localizedCaseInsensitiveContains(query) ||
                entry.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(L10n.text("dictionary.search"), text: $query)
                    .accessibilityIdentifier("BlaaaDictionarySearch")
                Button { editor.open(.init()) } label: { Label(L10n.text("dictionary.new"), systemImage: "plus") }
                    .disabled(store.loadError != nil)
                    .accessibilityIdentifier("BlaaaDictionaryNewEntry")
            }
            Divider()

            if let draft = editor.draft {
                let binding = Binding(get: { editor.draft ?? draft }, set: { updated in
                    if editor.draft?.id == updated.id { editor.draft = updated }
                })
                DictionaryForm(draft: binding, message: $editor.message, model: model, capture: capture) {
                    capture.cancel()
                    editor.clear()
                }
                .id(draft.id)
                Divider()
            } else if let message = store.loadError ?? editor.message {
                Text(message).font(.callout).foregroundStyle(.red)
                    .accessibilityLabel(L10n.text("dictionary.errorAX", message))
                    .id(Self.messageAnchor)
            }
            if entries.isEmpty {
                Text(L10n.text(query.isEmpty ? "dictionary.empty" : "dictionary.noResults"))
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        let selected = editor.draft?.id == entry.id
                        Button { editor.open(.init(entry: entry)) } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.spelling).fontWeight(.medium).lineLimit(1)
                                    Text(entry.aliases.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(L10n.text("dictionary.entryAX", entry.spelling, entry.aliases.joined(separator: ", ")))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .accessibilityIdentifier("BlaaaDictionarySettings")
    }
}

private struct DictionaryForm: View {
    @Binding var draft: DictionaryEditor.Draft
    @Binding var message: String?
    @ObservedObject var model: AppModel
    @ObservedObject var capture: PronunciationCapture
    let dismiss: () -> Void
    @State private var proposal = ""
    @State private var confirmDeletion = false
    @FocusState private var spellingFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.text(draft.isExisting ? "dictionary.edit" : "dictionary.newTitle"))
                .font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let id = draft.transcriptID {
                if let transcript = model.finalTranscript, transcript.id == id {
                    Text(L10n.text("dictionary.selectAlias")).font(.callout)
                    RawTranscriptSelection(text: transcript.raw) { draft.pendingAlias = $0 }
                        .frame(height: 76)
                        .border(Color.secondary.opacity(0.3))
                } else {
                    Text(L10n.text("dictionary.originalUnavailable")).font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("dictionary.spelling")).font(.callout).accessibilityHidden(true)
                TextField(L10n.text("dictionary.spelling"), text: $draft.spelling, prompt: Text(L10n.text("dictionary.spellingExample")))
                    .focused($spellingFocused)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("dictionary.pronunciation")).font(.callout).accessibilityHidden(true)
                HStack {
                    TextField(L10n.text("dictionary.pronunciation"), text: $draft.pendingAlias, prompt: Text(L10n.text("dictionary.aliasExample")))
                        .onSubmit { addPending() }
                    Button(L10n.text("dictionary.addAlias"), action: addPending)
                }
            }
            if !draft.aliases.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.aliases, id: \.self) { alias in
                            HStack(spacing: 4) {
                                Text(alias)
                                Button { draft.aliases.removeAll { $0 == alias } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L10n.text("dictionary.removeAliasAX", alias))
                            }
                            .padding(5).background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            recordingControls.disabled(confirmDeletion)
            if !draft.spelling.isEmpty, let alias = draft.pendingAlias.isEmpty ? draft.aliases.last : draft.pendingAlias {
                Text(L10n.text("dictionary.preview", alias, draft.spelling))
                    .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.red)
                    .accessibilityLabel(L10n.text("dictionary.errorAX", message))
                    .id(DictionarySettingsView.messageAnchor)
            }
            Divider()
            if confirmDeletion {
                Text(L10n.text("dictionary.confirmDelete"))
                HStack {
                    Spacer()
                    Button(L10n.text("action.cancel")) { confirmDeletion = false }
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.text("action.delete"), role: .destructive, action: delete)
                        .disabled(capture.isActive)
                }
            } else {
                HStack {
                    if draft.isExisting {
                        Button(L10n.text("dictionary.deleteEntry"), role: .destructive) { confirmDeletion = true }
                            .disabled(capture.isActive)
                    }
                    Spacer()
                    Button(L10n.text("action.cancel")) { if capture.isActive { capture.cancel() } else { dismiss() } }
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.text("action.save"), action: save)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(capture.isActive || hasProposal)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .onAppear { spellingFocused = draft.transcriptID == nil }
        .onChange(of: capture.state) { _, state in
            if case let .proposal(value) = state { proposal = value }
            else { proposal = "" }
        }
    }

    private var hasProposal: Bool {
        if case .proposal = capture.state { return true }
        return false
    }

    @ViewBuilder private var recordingControls: some View {
        switch capture.state {
        case .idle, .failure:
            Button { model.startPronunciation() } label: { Label(L10n.text("dictionary.record"), systemImage: "mic") }
                .disabled(model.busy)
                .help(L10n.text("dictionary.recordHelp"))
            if case let .failure(reason) = capture.state { Text(reason).font(.callout).foregroundStyle(.red) }
        case .preparing, .recording, .recognizing:
            HStack {
                if capture.state == .recording {
                    Text(L10n.text("dictionary.recording")).foregroundStyle(.red)
                    Button(L10n.text("dictionary.stop")) { capture.stop() }
                } else {
                    ProgressView().controlSize(.small)
                    Text(capture.state == .preparing ? L10n.text("dictation.preparingMic") : L10n.text("dictionary.recognizing"))
                }
                Button(L10n.text("dictionary.cancelRecording")) { capture.cancel() }
            }
        case .proposal:
            VStack(alignment: .leading, spacing: 6) {
                TextField(L10n.text("dictionary.review"), text: $proposal)
                HStack {
                    Button(L10n.text("dictionary.confirmAlias")) {
                        do { try draft.addAlias(proposal); capture.cancel(); message = nil }
                        catch { message = error.localizedDescription }
                    }
                    Button(L10n.text("action.discard")) { capture.cancel() }
                }
            }
        }
    }

    private func addPending() {
        do { try draft.addAlias(draft.pendingAlias); draft.pendingAlias = ""; message = nil }
        catch { message = error.localizedDescription }
    }

    private func delete() {
        confirmDeletion = false
        do { try model.dictionary.remove(id: draft.id); dismiss() }
        catch { message = error.localizedDescription }
    }

    private func save() {
        do { try model.dictionary.save(draft.entry()); dismiss() }
        catch { message = error.localizedDescription }
    }
}

struct RawTranscriptSelection: NSViewRepresentable {
    let text: String
    let onSelect: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.autohidesScrollers = true
        guard let field = scroll.documentView as? NSTextView else { return scroll }
        field.isEditable = false
        field.isSelectable = true
        field.textContainerInset = NSSize(width: 5, height: 5)
        field.font = .systemFont(ofSize: 13)
        field.setAccessibilityLabel(L10n.text("dictionary.selectOriginalAX"))
        field.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSelect = onSelect
        if let field = scroll.documentView as? NSTextView, field.string != text { field.string = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelect: (String) -> Void
        init(onSelect: @escaping (String) -> Void) { self.onSelect = onSelect }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let field = notification.object as? NSTextView,
                  let alias = Self.alias(in: field.string, range: field.selectedRange()) else { return }
            onSelect(alias)
        }

        static func alias(in text: String, range: NSRange) -> String? {
            let utf16 = text.utf16
            guard range.location >= 0, range.location <= utf16.count,
                  range.length > 0, range.length <= utf16.count - range.location else { return nil }
            let start = utf16.index(utf16.startIndex, offsetBy: range.location)
            let end = utf16.index(start, offsetBy: range.length)
            let selected = utf16[start..<end]
            let alias = String(decoding: selected, as: UTF16.self)
            return alias.utf16.elementsEqual(selected) ? alias : nil
        }
    }
}
