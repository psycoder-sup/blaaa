import AppKit
import Combine
import SwiftUI

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let historyItem = NSToolbarItem.Identifier("BlaaaSettingsHistory")
    let window: NSWindow
    let navigation = SettingsNavigation()
    let dictionaryEditor = DictionaryEditor()
    private let model: AppModel
    private var subscriptions = Set<AnyCancellable>()

    init(model: AppModel, companion: CompanionControls, updates: AppUpdater? = nil, hold: @escaping (Bool) -> Void) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 822, height: 690),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = L10n.text("settings.title")
        window.setAccessibilityIdentifier("BlaaaSettingsWindow")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let toolbar = NSToolbar(identifier: "BlaaaSettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unified
        window.toolbar = toolbar
        let host = NSHostingView(rootView: SettingsView(model: model, navigation: navigation,
                                                      dictionaryEditor: dictionaryEditor,
                                                      companion: companion, updates: updates, hold: hold))
        host.sizingOptions = []
        let content = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        window.contentView = content
        window.contentMinSize = NSSize(width: 640, height: 450)

        navigation.$destination.combineLatest(navigation.$query)
            .map { $0.section == .dictionary && !SettingsNavigation.isSearching($1) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak model] visible in
                if !visible { model?.pronunciation.cancel() }
            }
            .store(in: &subscriptions)
        model.$finalTranscript
            .sink { [weak dictionaryEditor] transcript in
                guard let id = dictionaryEditor?.draft?.transcriptID, id != transcript?.id else { return }
                dictionaryEditor?.draft?.pendingAlias = ""
            }
            .store(in: &subscriptions)
    }

    var isDictionaryKey: Bool {
        window.isKeyWindow && navigation.showsDictionary
    }

    func navigate(to section: SettingsSection?, dictionary route: DictionaryRoute?) {
        if let section { navigation.open(.init(section: section)) }
        if let route {
            dictionaryEditor.navigate(route, entries: model.dictionary.entries, transcriptID: model.finalTranscript?.id)
        }
    }

    func windowWillClose(_ notification: Notification) {
        model.pronunciation.cancel()
        dictionaryEditor.clear()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        model.pronunciation.cancel()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.historyItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.historyItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard identifier == Self.historyItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        let view = NSHostingView(rootView: SettingsHistoryButtons(navigation: navigation))
        view.frame.size = view.fittingSize
        item.view = view
        return item
    }
}

enum SettingsSection: String, CaseIterable {
    case dictation, models, dictionary, permissions, companion, updates

    var titleKey: String { "settings.\(rawValue)" }
    var title: String { L10n.text(titleKey) }

    var symbol: String {
        switch self {
        case .dictation: return "waveform"
        case .models: return "waveform.badge.magnifyingglass"
        case .dictionary: return "character.book.closed"
        case .permissions: return "hand.raised"
        case .companion: return "iphone"
        case .updates: return "arrow.trianglehead.clockwise.rotate.90"
        }
    }
}

enum SettingsGroup: String {
    case session, shortcut, insertion, nano, apple, dictionary, permissions, onboarding, diagnostics, diagnosticDetails, companion

    var section: SettingsSection {
        switch self {
        case .session, .shortcut, .insertion: return .dictation
        case .nano, .apple: return .models
        case .dictionary: return .dictionary
        case .permissions, .onboarding, .diagnostics, .diagnosticDetails: return .permissions
        case .companion: return .companion
        }
    }
}

struct SettingsDestination: Equatable {
    let section: SettingsSection
    var group: SettingsGroup?
}

struct SettingsSearchResult: Identifiable {
    let id: String
    let destination: SettingsDestination
    var title: String { L10n.text(id) }

    private var searchableText: String {
        [L10n.searchText(id), L10n.searchText(id + ".search"),
         L10n.searchText(destination.section.titleKey)].joined(separator: " ")
    }

    static func find(_ query: String, hasTranscript: Bool, hasCorrections: Bool, hasOnboarding: Bool = false) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return [] }
        let sections = SettingsSection.allCases.map {
            Self(id: $0.titleKey, destination: .init(section: $0))
        }
        var controls: [(String, SettingsGroup)] = [
            ("settings.recording", .session),
            ("settings.shortcut", .shortcut),
            ("settings.webPaste", .insertion),
            ("models.useNano", .nano),
            ("models.nanoLanguage", .nano),
            ("models.appleLanguage", .apple),
            ("models.prepare", .apple),
            ("permissions.microphone", .permissions),
            (L10n.accessibilityPermissionKey, .permissions),
            ("permissions.inputMonitoring", .permissions),
            ("permissions.keyMonitoring", .diagnostics),
            ("permissions.diagnostics", .diagnosticDetails),
            ("companion.receiver", .companion)
        ]
        if hasTranscript {
            controls.append(("transcript.last", .session))
        }
        if hasCorrections {
            controls.append(("transcript.corrections", .session))
        }
        if hasOnboarding {
            controls.append(("onboarding.replay", .onboarding))
        }
        let entries = sections + controls.map {
            Self(id: $0.0, destination: .init(section: $0.1.section, group: $0.1))
        }
        return entries.filter { entry in
            let searchable = entry.searchableText
            return terms.allSatisfy { term in
                searchable.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
    }
}

@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var destination = SettingsDestination(section: .dictation)
    @Published var query = ""
    private var backHistory: [SettingsDestination] = []
    private var forwardHistory: [SettingsDestination] = []

    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var isSearching: Bool { Self.isSearching(query) }
    var showsDictionary: Bool { destination.section == .dictionary && !isSearching }

    static func isSearching(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func open(_ next: SettingsDestination) {
        query = ""
        guard next != destination else { return }
        backHistory.append(destination)
        forwardHistory.removeAll()
        destination = next
    }

    func back() {
        guard let previous = backHistory.popLast() else { return }
        query = ""
        forwardHistory.append(destination)
        destination = previous
    }

    func forward() {
        guard let next = forwardHistory.popLast() else { return }
        query = ""
        backHistory.append(destination)
        destination = next
    }
}
