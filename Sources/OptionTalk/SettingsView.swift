import AppKit
import OptionTalkCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var dictionaryEditor: DictionaryEditor
    let companion: CompanionControls
    let updates: AppUpdater?
    let hold: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var searchFocused: Bool
    @State private var showDiagnostics = false
    @State private var rawTranscriptID: UUID?

    private var dark: Bool { colorScheme == .dark }
    private var detailBackground: Color { dark ? Color(white: 0.085) : Color(white: 0.978) }
    private var sidebarBackground: Color { dark ? Color(white: 0.112) : Color(white: 0.938) }
    private var groupBackground: Color { dark ? Color(white: 0.116) : .white }
    private var separator: Color { .primary.opacity(contrast == .increased ? 0.23 : 0.085) }
    private var searching: Bool { navigation.isSearching }
    private var results: [SettingsSearchResult] {
        SettingsSearchResult.find(navigation.query, hasTranscript: model.finalTranscript != nil,
                                  hasCorrections: !(model.finalTranscript?.corrections.isEmpty ?? true),
                                  hasOnboarding: model.replayOnboarding != nil)
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                sidebar
                    .frame(width: min(geometry.size.width * 0.29, 300))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(sidebarBackground)
                Rectangle().fill(separator).frame(width: 1)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(detailBackground)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .font(.system(size: 13))
        .tint(.accentColor)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            search
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(SettingsSection.allCases, id: \.self) { section in
                        let selected = section == navigation.destination.section && !searching
                        Button {
                            select(.init(section: section))
                        } label: {
                            HStack(spacing: 10) {
                                categoryIcon(section)
                                Text(section.title)
                                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7)
                            .frame(minHeight: 36)
                            .background(selected ? Color.primary.opacity(0.08) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("BlaaaSettingsSection.\(section.rawValue)")
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 59)
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L10n.text("settings.search.placeholder"), text: $navigation.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityIdentifier("BlaaaSettingsSearch")
                .onSubmit { if let result = results.first { select(result.destination) } }
                .onExitCommand { if !navigation.query.isEmpty { navigation.query = "" } else { searchFocused = false } }
            if !navigation.query.isEmpty {
                Button {
                    navigation.query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("settings.search.clear"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 31)
        .background(.primary.opacity(dark ? 0.1 : 0.053), in: Capsule())
        .overlay {
            Capsule().strokeBorder(searchFocused ? Color.accentColor : separator, lineWidth: searchFocused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .background {
            Button(L10n.text("settings.search.action")) { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(searching ? L10n.text("settings.search.results") : navigation.destination.section.title)
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 8)
                        .id("top")
                    if searching {
                        searchResults
                    } else {
                        page(navigation.destination.section)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
                .frame(maxWidth: 800)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: navigation.destination) { _, destination in
                searchFocused = false
                if let group = destination.group {
                    proxy.scrollTo(group, anchor: .top)
                } else {
                    proxy.scrollTo("top", anchor: .top)
                }
            }
            .onChange(of: searching) { _, active in
                if active { proxy.scrollTo("top", anchor: .top) }
            }
            .onChange(of: dictionaryEditor.draft?.id) { _, id in
                if id != nil && navigation.showsDictionary { proxy.scrollTo("top", anchor: .top) }
            }
            .onChange(of: dictionaryEditor.message) { _, message in
                if message != nil && navigation.showsDictionary {
                    proxy.scrollTo(DictionarySettingsView.messageAnchor, anchor: .center)
                }
            }
        }
        .padding(.top, 46)
    }

    private func select(_ destination: SettingsDestination) {
        searchFocused = false
        if destination.group == .diagnosticDetails { showDiagnostics = true }
        navigation.open(destination)
    }

    private func categoryIcon(_ section: SettingsSection) -> some View {
        Image(systemName: section.symbol)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 23, height: 23)
            .background(.primary.opacity(dark ? 0.12 : 0.075), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var searchResults: some View {
        if results.isEmpty {
            Text(L10n.text("settings.search.empty"))
                .foregroundStyle(.secondary)
        } else {
            group {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                    if index > 0 { divider }
                    Button {
                        select(result.destination)
                    } label: {
                        HStack(spacing: 10) {
                            categoryIcon(result.destination.section)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.title).fontWeight(.medium)
                                if result.destination.group != nil {
                                    Text(result.destination.section.title).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("BlaaaSettingsResult.\(result.id)")
                }
            }
        }
    }

    @ViewBuilder private func page(_ section: SettingsSection) -> some View {
        switch section {
        case .dictation: dictation
        case .models: models
        case .dictionary: dictionarySettings
        case .permissions: permissions
        case .companion: companionSettings
        case .updates:
            if let updates {
                group { UpdateSettingsView(updater: updates, dictationInProgress: model.busy).padding(14) }
            }
        }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(groupBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(separator.opacity(dark ? 0.45 : 0.75))
                    .allowsHitTesting(false)
            }
    }

    private var divider: some View {
        Rectangle().fill(separator).frame(height: 1).padding(.horizontal, 14).accessibilityHidden(true)
    }

    private func row<Control: View>(_ title: String, caption: String? = nil,
                                   @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                if let caption, !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 46)
    }

    private var dictation: some View {
        VStack(alignment: .leading, spacing: 16) {
            group {
                row(L10n.text("settings.shortcut"), caption: L10n.text("settings.shortcut.detail")) {
                    Picker(L10n.text("settings.shortcut"), selection: $model.shortcut) {
                        Text(L10n.text("shortcut.left")).tag(OptionSide.left)
                        Text(L10n.text("shortcut.right")).tag(OptionSide.right)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.busy)
                    .accessibilityIdentifier("BlaaaSettingsShortcut")
                }
                .id(SettingsGroup.shortcut)
                divider
                row(L10n.text("settings.webPaste"), caption: L10n.text("settings.webPaste.detail")) {
                    Toggle(L10n.text("settings.webPaste"), isOn: $model.allowPaste)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .disabled(model.busy)
                        .accessibilityIdentifier("BlaaaSettingsAllowPaste")
                }
                .id(SettingsGroup.insertion)
            }
            Text(L10n.text("settings.recording")).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                .padding(.leading, 2)
            group {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: model.error ? "exclamationmark.circle.fill" : "waveform")
                        .foregroundStyle(model.error ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                    Text(model.status)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if model.busy {
                        Button(L10n.text("action.cancel")) { model.cancel() }
                            .accessibilityIdentifier("BlaaaSettingsCancel")
                    }
                    HoldToTalkButton(action: hold)
                        .frame(width: 146, height: 29)
                        .help(L10n.text("recording.help"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                if let result = model.finalTranscript {
                    divider
                    transcript(result).padding(14)
                }
            }
            .id(SettingsGroup.session)
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("models.detail"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            group {
                row(L10n.text("models.useNano"), caption: model.nanoStatus) {
                    Toggle(L10n.text("models.useNano"), isOn: $model.useNano)
                        .toggleStyle(.switch).labelsHidden().disabled(model.busy)
                        .accessibilityIdentifier("BlaaaSettingsUseNano")
                }
            }
            group {
                row(L10n.text("models.nanoLanguage"), caption: L10n.text("models.nanoLanguage.detail")) {
                    Picker(L10n.text("models.nanoLanguage"), selection: $model.nanoRecognitionLanguage) {
                        ForEach(NanoRecognitionLanguage.allCases, id: \.self) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .labelsHidden()
                    .disabled(model.busy)
                    .accessibilityIdentifier("BlaaaSettingsNanoLanguage")
                }
            }
            .id(SettingsGroup.nano)
            group {
                row(L10n.text("models.appleLanguage")) {
                    Picker(L10n.text("models.appleLanguage"), selection: $model.locale) {
                        Text("한국어").tag("ko-KR")
                        Text("English").tag("en-US")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden().fixedSize()
                    .disabled(model.busy || model.preparingModel)
                    .accessibilityIdentifier("BlaaaSettingsLocale")
                }
                divider
                row(L10n.text("models.appleModel"), caption: model.modelStatus) {
                    Button(model.preparingModel ? L10n.text("models.preparing") : L10n.text("models.prepare")) {
                        Task { await model.checkModel(download: true) }
                    }
                    .disabled(model.preparingModel || model.busy)
                    .accessibilityIdentifier("BlaaaSettingsPrepareModel")
                }
            }
            .id(SettingsGroup.apple)
        }
    }

    private var dictionarySettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("dictionary.settings.detail")).foregroundStyle(.secondary)
            group {
                DictionarySettingsView(editor: dictionaryEditor, model: model, store: model.dictionary,
                                       capture: model.pronunciation)
                    .padding(14)
            }
            Text(L10n.text("dictionary.scope")).font(.caption).foregroundStyle(.secondary)
        }
        .id(SettingsGroup.dictionary)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            group {
                permission(L10n.text("permissions.microphone"), granted: model.microphone, action: model.requestMicrophone)
                divider
                permission(model.accessibilityLabel, granted: model.accessibility, action: model.requestAccessibility)
                divider
                permission(L10n.text("permissions.inputMonitoring"), granted: model.inputMonitoring, action: model.requestInput)
            }
            .id(SettingsGroup.permissions)

            if let replay = model.replayOnboarding {
                group {
                    row(L10n.text("onboarding.replay")) {
                        Button(L10n.text("action.open"), action: replay)
                            .disabled(model.busy || model.pronunciation.isActive)
                            .accessibilityLabel(L10n.text("onboarding.replay"))
                            .accessibilityIdentifier("BlaaaReplayOnboarding")
                    }
                }
                .id(SettingsGroup.onboarding)
            }

            group {
                row(L10n.text("permissions.keyMonitoring")) { Button(L10n.text("permissions.reconnect")) { model.reconnect() } }
                divider
                row(L10n.text("testField.title")) { Button(L10n.text("action.open")) { model.showTestField?() } }
                divider
                DisclosureGroup(L10n.text("permissions.diagnostics"), isExpanded: $showDiagnostics) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.keyReceipt)
                        Text(model.permissionDiagnostic)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        if !model.sessionEvents.isEmpty { Text(model.sessionEvents.joined(separator: "\n")) }
                        if !model.accessibility || !model.inputMonitoring {
                            Text(L10n.text("permissions.reregister"))
                                .foregroundStyle(.secondary)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { diagnosticButtons }
                            VStack(alignment: .leading) { diagnosticButtons }
                        }
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                }
                .padding(14)
                .id(SettingsGroup.diagnosticDetails)
            }
            .id(SettingsGroup.diagnostics)
        }
    }

    @ViewBuilder private var diagnosticButtons: some View {
        Button(L10n.text("permissions.checkNow")) { model.reconnect() }
        Button(L10n.text("permissions.keyTest")) { model.checkShortcut() }.disabled(model.busy)
    }

    private func permission(_ name: String, granted: Bool, action: @escaping () -> Void) -> some View {
        row(name, caption: granted ? nil : L10n.text("permissions.required")) {
            if granted {
                Label(L10n.text("permissions.granted"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Button(L10n.text("permissions.allow"), action: action).accessibilityLabel(L10n.text("permissions.allowNamed", name))
            }
        }
    }

    private var companionSettings: some View {
        group {
            CompanionSettingsRows(controls: companion, separator: separator)
        }
        .id(SettingsGroup.companion)
    }

    private func transcript(_ result: FinalTranscript) -> some View {
        let showingRaw = rawTranscriptID == result.id
        return VStack(alignment: .leading, spacing: 9) {
            Text(L10n.text("transcript.last")).fontWeight(.medium).accessibilityAddTraits(.isHeader)
            ScrollView {
                transcriptText(result, showingRaw: showingRaw)
            }
            .frame(height: 76)
            .accessibilityLabel(L10n.text("transcript.accessibility"))
            if !result.corrections.isEmpty {
                HStack {
                    Text(L10n.text("transcript.correctionCount", Int64(result.corrections.count)))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(showingRaw ? L10n.text("transcript.showCorrected") : L10n.text("transcript.showOriginal")) {
                        rawTranscriptID = showingRaw ? nil : result.id
                    }
                }
                if !model.busy {
                    let ids = Set(result.corrections.map(\.entryID))
                    let entries = model.dictionary.entries.filter { ids.contains($0.id) }
                    Menu(L10n.text("transcript.editMatches")) {
                        ForEach(entries, id: \.id) { item in
                            Button(item.spelling) { model.openDictionary?(.edit(item.id)) }
                        }
                    }
                    .fixedSize()
                    .disabled(entries.isEmpty)
                }
            }
            if !model.busy {
                HStack {
                    Button(L10n.text("transcript.copy")) {
                        model.copyFinalTranscript()
                    }
                    if model.clipboardRestoreAvailable {
                        Button(L10n.text("recovery.restore")) { model.restoreClipboard() }
                    }
                    Button(L10n.text("transcript.addEntry")) { model.openDictionary?(.selectAlias(result.id)) }
                }
            }
        }
    }

    private func transcriptText(_ result: FinalTranscript, showingRaw: Bool) -> some View {
        Text(showingRaw ? AttributedString(result.raw) : Self.highlighted(result))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func highlighted(_ result: FinalTranscript) -> AttributedString {
        var text = AttributedString(result.corrected)
        for correction in result.corrections {
            if let range = Range(correction.correctedRange, in: result.corrected),
               let span = Range(range, in: text) {
                text[span].backgroundColor = .accentColor.opacity(0.17)
            }
        }
        return text
    }
}

struct SettingsHistoryButtons: View {
    @ObservedObject var navigation: SettingsNavigation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: Color { colorScheme == .dark ? Color(white: 0.94) : Color(white: 0.15) }

    var body: some View {
        HStack(spacing: 0) {
            button("navigation.back", symbol: "chevron.left", id: "Back",
                   enabled: navigation.canGoBack, action: navigation.back)
            Rectangle().fill(ink.opacity(contrast == .increased ? 0.32 : 0.16))
                .frame(width: 1, height: 14).accessibilityHidden(true)
            button("navigation.forward", symbol: "chevron.right", id: "Forward",
                   enabled: navigation.canGoForward, action: navigation.forward)
        }
    }

    private func button(_ key: String, symbol: String, id: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        let title = L10n.text(key)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ink.opacity(enabled ? 1 : 0.48))
                .frame(width: 29, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("BlaaaSettings\(id)")
    }
}
