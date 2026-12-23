import AppKit
import SwiftUI

@MainActor final class SettingsWindow {
    let window: NSWindow
    private let navigation = SettingsNavigation()

    init(model: AppModel, companion: CompanionControls, hold: @escaping (Bool) -> Void) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 822, height: 690),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Blaaa 설정"
        window.setAccessibilityIdentifier("BlaaaSettingsWindow")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        let host = NSHostingView(rootView: SettingsView(model: model, navigation: navigation,
                                                      companion: companion, hold: hold))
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
    case dictation, models, dictionary, permissions, companion

    var title: String {
        switch self {
        case .dictation: return "받아쓰기"
        case .models: return "음성 모델"
        case .dictionary: return "사용자 사전"
        case .permissions: return "권한 및 진단"
        case .companion: return "iPhone Companion"
        }
    }

    var symbol: String {
        switch self {
        case .dictation: return "waveform"
        case .models: return "waveform.badge.magnifyingglass"
        case .dictionary: return "character.book.closed"
        case .permissions: return "hand.raised"
        case .companion: return "iphone"
        }
    }

    var searchTerms: String {
        switch self {
        case .dictation: return "dictation recording"
        case .models: return "voice speech models recognition"
        case .dictionary: return "user dictionary vocabulary"
        case .permissions: return "permissions diagnostics privacy"
        case .companion: return "아이폰 기기 연결"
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
    let title: String
    let keywords: String
    let destination: SettingsDestination
    var id: String { title }

    static func find(_ query: String, hasTranscript: Bool, hasCorrections: Bool) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return [] }
        let sections = SettingsSection.allCases.map {
            Self(title: $0.title, keywords: $0.searchTerms, destination: .init(section: $0))
        }
        var controls: [(String, String, SettingsGroup)] = [
            ("녹음 및 상태", "hold to talk microphone cancel 여기를 누른 채 말하기 취소 상태", .session),
            ("누르고 말하기", "keyboard shortcut hotkey 단축키 왼쪽 오른쪽 Option ⌥", .shortcut),
            ("웹 입력 호환", "browser paste clipboard 클립보드 붙여넣기 입력", .insertion),
            ("Cohere Nano 사용", "engine local transcribe 모델", .nano),
            ("Apple 인식 언어", "language 한국어 English locale", .apple),
            ("모델 준비", "download install preload 다운로드 설치", .apple),
            ("마이크", "microphone audio privacy permission access 권한", .permissions),
            ("손쉬운 사용", "Accessibility Device Control and Data Access 접근성 권한", .permissions),
            ("입력 모니터링", "input monitoring keys 권한", .permissions),
            ("키 감시", "reconnect key event 키 감시 다시 연결 전용 테스트 필드 test field", .diagnostics),
            ("권한 진단", "check 권한 확인 키 처리 자체 검사", .diagnosticDetails),
            ("iPhone 수신기", "receiver pair pairing code forget device Local Network 기기 연결 코드", .companion)
        ]
        if hasTranscript {
            controls.append(("마지막 전사", "last transcript copy text 텍스트 복사 사전에 추가", .session))
        }
        if hasCorrections {
            controls.append(("사전 적용 내역", "raw original corrected 원문 수정본 적용 항목 편집", .session))
        }
        let entries = sections + controls.map {
            Self(title: $0.0, keywords: $0.1, destination: .init(section: $0.2.section, group: $0.2))
        }
        return entries.filter { entry in
            let searchable = "\(entry.title) \(entry.keywords) \(entry.destination.section.title)"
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
