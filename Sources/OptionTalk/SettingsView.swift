import AppKit
import OptionTalkCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var navigation: SettingsNavigation
    let companion: CompanionControls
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
    private var searching: Bool { !navigation.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var results: [SettingsSearchResult] {
        SettingsSearchResult.find(navigation.query, hasTranscript: model.finalTranscript != nil,
                                  hasCorrections: !(model.finalTranscript?.corrections.isEmpty ?? true))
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
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.9)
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
        .padding(.top, 51)
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("설정 검색…", text: $navigation.query)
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
                .accessibilityLabel("검색어 지우기")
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
            Button("설정 검색") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 0) {
                    historyButton("뒤로", symbol: "chevron.left", id: "Back",
                                  enabled: navigation.canGoBack, action: navigation.back)
                    Rectangle().fill(separator).frame(width: 1, height: 14)
                    historyButton("앞으로", symbol: "chevron.right", id: "Forward",
                                  enabled: navigation.canGoForward, action: navigation.forward)
                }
                .background(.primary.opacity(dark ? 0.075 : 0.055), in: Capsule())
                .overlay { Capsule().strokeBorder(separator).allowsHitTesting(false) }
                Spacer()
            }
            .padding(.leading, 16)
            .frame(height: 32)
            .padding(.bottom, 14)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(searching ? "검색 결과" : navigation.destination.section.title)
                            .font(.system(size: 22, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                            .id("top")
                        if searching {
                            searchResults
                        } else {
                            page(navigation.destination.section)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 22)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: navigation.destination) { _, destination in
                    if let group = destination.group {
                        proxy.scrollTo(group, anchor: .top)
                    } else {
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
                .onChange(of: searching) { _, active in
                    if active { proxy.scrollTo("top", anchor: .top) }
                }
            }
        }
    }

    private func historyButton(_ title: String, symbol: String, id: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            searchFocused = false
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.52))
                .frame(width: 29, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("BlaaaSettings\(id)")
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
            Text("일치하는 설정이 없습니다.")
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
                    .accessibilityIdentifier("BlaaaSettingsResult.\(result.title)")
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
                row("누르고 말하기", caption: "길게 누르는 동안 녹음하고 놓는 순간의 커서에 입력합니다.") {
                    Picker("누르고 말하기", selection: $model.shortcut) {
                        Text("왼쪽 Option").tag(OptionSide.left)
                        Text("오른쪽 Option").tag(OptionSide.right)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.busy)
                    .accessibilityIdentifier("BlaaaSettingsShortcut")
                }
                .id(SettingsGroup.shortcut)
                divider
                row("웹 입력 호환", caption: "웹 입력란에는 클립보드로 붙여넣습니다. 다른 입력란에서는 직접 입력을 지원하지 않을 때 사용합니다.") {
                    Toggle("웹 입력 호환", isOn: $model.allowPaste)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .disabled(model.busy)
                        .accessibilityIdentifier("BlaaaSettingsAllowPaste")
                }
                .id(SettingsGroup.insertion)
            }
            Text("녹음 및 상태").font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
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
                        Button("취소") { model.cancel() }
                            .accessibilityIdentifier("BlaaaSettingsCancel")
                    }
                    HoldToTalkButton(action: hold)
                        .frame(width: 146, height: 29)
                        .help("누르고 있는 동안 녹음합니다. 놓는 순간의 입력 커서를 사용합니다.")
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
            Text("음성 인식은 기기에서 실행됩니다. 모델 다운로드에는 인터넷이 필요합니다.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            group {
                row("Cohere Nano 사용", caption: model.nanoStatus) {
                    Toggle("Cohere Nano 사용", isOn: $model.useNano)
                        .toggleStyle(.switch).labelsHidden().disabled(model.busy)
                        .accessibilityIdentifier("BlaaaSettingsUseNano")
                }
            }
            .id(SettingsGroup.nano)
            group {
                row("Apple 인식 언어") {
                    Picker("Apple 인식 언어", selection: $model.locale) {
                        Text("한국어").tag("ko-KR")
                        Text("English").tag("en-US")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden().fixedSize()
                    .disabled(model.busy || model.preparingModel)
                    .accessibilityIdentifier("BlaaaSettingsLocale")
                }
                divider
                row("Apple 모델", caption: model.modelStatus) {
                    Button(model.preparingModel ? "모델 준비 중…" : "모델 준비") {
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
        group {
            row("사용자 사전", caption: "받아쓰기에 사용할 표기와 발음을 관리합니다.") {
                Button("사전 열기") { model.openDictionary?(.browse) }
                    .disabled(model.busy)
                    .accessibilityIdentifier("BlaaaUserDictionarySettings")
            }
        }
        .id(SettingsGroup.dictionary)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            group {
                permission("마이크", granted: model.microphone, action: model.requestMicrophone)
                divider
                permission(model.accessibilityLabel, granted: model.accessibility, action: model.requestAccessibility)
                divider
                permission("입력 모니터링", granted: model.inputMonitoring, action: model.requestInput)
            }
            .id(SettingsGroup.permissions)

            group {
                row("키 감시") { Button("다시 연결") { model.reconnect() } }
                divider
                row("전용 테스트 필드") { Button("열기") { model.showTestField?() } }
                divider
                DisclosureGroup("권한 진단", isExpanded: $showDiagnostics) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.keyReceipt)
                        Text(model.permissionDiagnostic)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        if !model.sessionEvents.isEmpty { Text(model.sessionEvents.joined(separator: "\n")) }
                        if !model.accessibility || !model.inputMonitoring {
                            Text("설정에서 권한이 켜져 있는데 검사 결과가 false이면 이 경로의 앱을 다시 등록해 주세요.")
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("지금 권한 확인") { model.reconnect() }
                            Button("키 처리 자체 검사 · 녹음 없음") { model.checkShortcut() }.disabled(model.busy)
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

    private func permission(_ name: String, granted: Bool, action: @escaping () -> Void) -> some View {
        row(name, caption: granted ? nil : "허용 필요") {
            if granted {
                Label("허용됨", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Button("허용", action: action).accessibilityLabel("\(name) 허용")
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
            Text("마지막 전사").fontWeight(.medium).accessibilityAddTraits(.isHeader)
            ScrollView {
                transcriptText(result, showingRaw: showingRaw)
            }
            .frame(height: 76)
            .accessibilityLabel("인식한 텍스트")
            if !result.corrections.isEmpty {
                HStack {
                    Text("사전 적용 \(result.corrections.count)곳")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(showingRaw ? "수정본 보기" : "원문 보기") {
                        rawTranscriptID = showingRaw ? nil : result.id
                    }
                }
                if !model.busy {
                    let ids = Set(result.corrections.map(\.entryID))
                    let entries = model.dictionary.entries.filter { ids.contains($0.id) }
                    Menu("적용 항목 편집") {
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
                    Button("텍스트 복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.corrected, forType: .string)
                    }
                    Button("사전에 추가") { model.openDictionary?(.selectAlias(result.id)) }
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
