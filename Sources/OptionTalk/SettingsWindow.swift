import AppKit
import SwiftUI

@MainActor final class SettingsWindow {
    let window: NSWindow
    let navigation = SettingsNavigation()

    init(model: AppModel, companion: CompanionControls, updates: AppUpdater? = nil, hold: @escaping (Bool) -> Void) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 822, height: 690),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = L10n.text("settings.title")
        window.setAccessibilityIdentifier("BlaaaSettingsWindow")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        let host = NSHostingView(rootView: SettingsView(model: model, navigation: navigation,
                                                      companion: companion, updates: updates, hold: hold))
        host.sizingOptions = []
        let content = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        window.contentView = content
        window.contentMinSize = NSSize(width: 640, height: 450)
        window.center()
    }

    func present(_ section: SettingsSection? = nil) {
        if let section { navigation.open(.init(section: section)) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: section == nil)
        window.makeKeyAndOrderFront(nil)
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
    case session, shortcut, insertion, nano, apple, dictionary, permissions, diagnostics, diagnosticDetails, companion

    var section: SettingsSection {
        switch self {
        case .session, .shortcut, .insertion: return .dictation
        case .nano, .apple: return .models
        case .dictionary: return .dictionary
        case .permissions, .diagnostics, .diagnosticDetails: return .permissions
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

    static func find(_ query: String, hasTranscript: Bool, hasCorrections: Bool) -> [Self] {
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
