import AppKit
import OptionTalkCore
import SwiftUI

enum DictionaryRoute {
    case browse, edit(UUID), selectAlias(UUID)
}

@MainActor final class DictionaryWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let editor = DictionaryEditor()
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Blaaa 사용자 사전"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 655, height: 440)
        window.delegate = self
        window.contentView = NSHostingView(rootView: DictionaryEditorView(editor: editor, model: model,
                                                                         store: model.dictionary, capture: model.pronunciation))
        window.center()
    }

    func navigate(_ route: DictionaryRoute) {
        switch route {
        case .browse: break
        case let .edit(id):
            if let entry = model.dictionary.entries.first(where: { $0.id == id }) {
                editor.open(.init(entry: entry))
            } else {
                editor.message = "이 항목은 이미 삭제되었습니다."
            }
        case let .selectAlias(id):
            if model.finalTranscript?.id == id { editor.open(.init(transcriptID: id)) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        model.pronunciation.cancel()
        editor.clear()
    }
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

    func open(_ next: Draft) {
        guard draft?.id != next.id else { return }
        guard draft == nil else { message = "현재 편집을 저장하거나 취소한 뒤 다른 항목을 열어 주세요."; return }
        draft = next
        message = nil
    }

    func clear() {
        draft = nil
        message = nil
    }
}

private struct DictionaryEditorView: View {
    @ObservedObject var editor: DictionaryEditor
    @ObservedObject var model: AppModel
    @ObservedObject var store: DictionaryStore
    @ObservedObject var capture: PronunciationCapture
    @State private var query = ""

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 226)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let draft = editor.draft {
                    let binding = Binding(get: { editor.draft ?? draft }, set: { updated in
                        if editor.draft?.id == updated.id { editor.draft = updated }
                    })
                    DictionaryForm(draft: binding, message: $editor.message, model: model, capture: capture) {
                        capture.cancel()
                        editor.clear()
                    }
                    .id(draft.id)
                } else {
                    ContentUnavailableView("편집할 항목을 선택하세요", systemImage: "character.book.closed",
                                           description: Text("새 항목에 원하는 표기와 인식될 발음을 등록할 수 있습니다."))
                }
                if let message = store.loadError ?? editor.message {
                    Text(message).font(.callout).foregroundStyle(.red).accessibilityLabel("오류. \(message)")
                }
                Text("이 Mac의 Nano와 Apple 온디바이스 받아쓰기에 적용됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebar: some View {
        let entries = store.entries.filter { entry in
            query.isEmpty || entry.spelling.localizedCaseInsensitiveContains(query) || entry.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            TextField("사전 검색", text: $query)
                .accessibilityLabel("사전 검색")
            Button { editor.open(.init()) } label: { Label("새 항목", systemImage: "plus") }
                .disabled(store.loadError != nil)
            if entries.isEmpty {
                Text(query.isEmpty ? "등록된 항목이 없습니다." : "검색 결과가 없습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { entry in
                            Button { editor.open(.init(entry: entry)) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.spelling).lineLimit(1)
                                    Text(entry.aliases.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(editor.draft?.id == entry.id ? Color.accentColor.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("\(entry.spelling), 발음 \(entry.aliases.joined(separator: ", "))")
                            .accessibilityAddTraits(editor.draft?.id == entry.id ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(.regularMaterial)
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
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.isExisting ? "항목 편집" : "새 사전 항목").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let id = draft.transcriptID {
                        if let transcript = model.finalTranscript, transcript.id == id {
                            Text("원문에서 발음으로 등록할 부분을 선택하세요.").font(.callout)
                            RawTranscriptSelection(text: transcript.raw) { draft.pendingAlias = $0 }
                                .frame(height: 76)
                                .border(Color.secondary.opacity(0.3))
                        } else {
                            Text("해당 원문이 지워졌습니다. 발음을 직접 입력할 수 있습니다.").font(.callout)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("원하는 표기").font(.callout).accessibilityHidden(true)
                        TextField("원하는 표기", text: $draft.spelling, prompt: Text("예: DemoKit"))
                            .focused($spellingFocused)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("발음").font(.callout).accessibilityHidden(true)
                        HStack {
                            TextField("발음", text: $draft.pendingAlias, prompt: Text("예: 데모킷"))
                                .onSubmit { addPending() }
                            Button("발음 추가", action: addPending)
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
                                        .accessibilityLabel("발음 \(alias) 제거")
                                    }
                                    .padding(5).background(.quaternary, in: Capsule())
                                }
                            }
                        }
                    }
                    recordingControls
                    if !draft.spelling.isEmpty, let alias = draft.pendingAlias.isEmpty ? draft.aliases.last : draft.pendingAlias {
                        Text("미리보기  \(alias) → \(draft.spelling)")
                            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(2)
            }
            Divider()
            HStack {
                if draft.isExisting {
                    Button("항목 삭제", role: .destructive) { confirmDeletion = true }
                        .disabled(capture.isActive)
                }
                Spacer()
                Button("취소") { if capture.isActive { capture.cancel() } else { dismiss() } }
                    .keyboardShortcut(.cancelAction)
                Button("저장", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(capture.isActive || hasProposal)
                    .buttonStyle(.borderedProminent)
            }
        }
        .onAppear { spellingFocused = draft.transcriptID == nil }
        .onChange(of: capture.state) { _, state in
            if case let .proposal(value) = state { proposal = value }
            else { proposal = "" }
        }
        .onChange(of: model.finalTranscript?.id) { _, current in
            if let id = draft.transcriptID, current != id { draft.pendingAlias = "" }
        }
        .alert("이 사전 항목을 삭제할까요?", isPresented: $confirmDeletion) {
            Button("삭제", role: .destructive) {
                do { try model.dictionary.remove(id: draft.id); dismiss() }
                catch { message = error.localizedDescription }
            }
            Button("취소", role: .cancel) {}
        } message: { Text(draft.spelling) }
    }

    private var hasProposal: Bool {
        if case .proposal = capture.state { return true }
        return false
    }

    @ViewBuilder private var recordingControls: some View {
        switch capture.state {
        case .idle, .failure:
            Button { model.startPronunciation() } label: { Label("발음 녹음", systemImage: "mic") }
                .disabled(model.busy)
                .help("Nano로 이 Mac에서 발음을 인식합니다.")
            if case let .failure(reason) = capture.state { Text(reason).font(.callout).foregroundStyle(.red) }
        case .preparing, .recording, .recognizing:
            HStack {
                if capture.state == .recording {
                    Text("발음 녹음 중").foregroundStyle(.red)
                    Button("녹음 끝내기") { capture.stop() }
                } else {
                    ProgressView().controlSize(.small)
                    Text(capture.state == .preparing ? "마이크 준비 중…" : "발음 인식 중…")
                }
                Button("녹음 취소") { capture.cancel() }
            }
        case .proposal:
            HStack {
                TextField("인식된 발음 확인", text: $proposal)
                Button("발음 확인 및 추가") {
                    do { try draft.addAlias(proposal); capture.cancel(); message = nil }
                    catch { message = error.localizedDescription }
                }
                Button("버리기") { capture.cancel() }
            }
        }
    }

    private func addPending() {
        do { try draft.addAlias(draft.pendingAlias); draft.pendingAlias = ""; message = nil }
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
        field.setAccessibilityLabel("받아쓰기 원문 선택")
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
