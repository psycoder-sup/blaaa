import AppKit
import OptionTalkCore
import SwiftUI

struct OverlayView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var dictionary: DictionaryStore
    let companionControls: CompanionControls
    let size: CGSize
    let compactLayout: OverlayPanel.Layout?
    let preview: OverlayPreview
    let signal: VoiceParticleStream?
    let showsClipboardNotice: Bool
    let resetPosition: () -> Void
    let updateChipState: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private let forceReduceMotion: Bool
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    @State private var showPermissionDiagnostic = false
    @State private var rawTranscriptID: UUID?
    @State private var meterLevel: CGFloat = 0
    @State private var completedFade: Date?
    private static let recordingGrowth: [CGFloat] = [3, 7, 11, 15, 11, 7, 3]

    init(model: AppModel, companionControls: CompanionControls, size: CGSize, compactLayout: OverlayPanel.Layout? = nil,
         preview: OverlayPreview = OverlayPreview(), signal: VoiceParticleStream? = nil,
         showsClipboardNotice: Bool = false, resetPosition: @escaping () -> Void, updateChipState: @escaping (String) -> Void = { _ in },
         forceReduceMotion: Bool = false) {
        self.model = model
        dictionary = model.dictionary
        self.companionControls = companionControls
        self.size = size
        self.compactLayout = compactLayout
        self.preview = preview
        self.signal = signal
        self.showsClipboardNotice = showsClipboardNotice
        self.resetPosition = resetPosition
        self.updateChipState = updateChipState
        self.forceReduceMotion = forceReduceMotion
    }

    private var recordingColors: (ring: Color, dots: Color) {
        if colorScheme == .dark {
            return (
                Color(red: 1, green: 100.0 / 255, blue: 110.0 / 255),
                Color(red: 1, green: 179.0 / 255, blue: 184.0 / 255)
            )
        }
        return (
            Color(red: 209.0 / 255, green: 41.0 / 255, blue: 68.0 / 255),
            Color(red: 173.0 / 255, green: 32.0 / 255, blue: 56.0 / 255)
        )
    }

    private var chipState: String {
        if case .preparing = model.machine.phase { return "마이크 준비 중" }
        if model.recording { return "듣는 중" }
        if model.busy { return model.text.isEmpty ? "처리 중" : "정리 중" }
        if !model.text.isEmpty { return "텍스트 보기" }
        if model.error || !model.permissions.missing(accessibilityLabel: model.accessibilityLabel).isEmpty {
            return "확인 필요"
        }
        if model.preparingModel { return "준비 중" }
        if !model.modelReady { return "모델 준비" }
        return "대기 중"
    }

    var body: some View {
        panelContent.overlayPreferenceValue(VoiceParticleTips.self) { anchors in
            if model.recording, !reduceMotion, let signal, let layout = compactLayout,
               let target = layout.signalTarget {
                GeometryReader { geometry in
                    let tips = (2...4).compactMap { index in
                        anchors[index].map {
                            let rect = geometry[$0]
                            return CGPoint(x: rect.midX, y: rect.minY)
                        }
                    }
                    VoiceParticleCanvas(stream: signal, tips: tips,
                                        target: CGPoint(x: target.x - layout.frame.minX,
                                                        y: layout.frame.maxY - target.y))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task(id: fadeEnd) {
            guard let end = fadeEnd else { return }
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            completedFade = end
        }
    }

    private var fadeEnd: Date? {
        guard model.showsLivePreview, !reduceMotion, let end = preview.transcript.fadeEnd,
              completedFade != end else { return nil }
        return end
    }

    @ViewBuilder
    private var panelContent: some View {
        if showsClipboardNotice {
            let shape = RoundedRectangle(cornerRadius: 14)
            Text("클립보드에 복사했어요. ⌘V로 붙여넣으세요.")
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .frame(width: size.width - 4, height: size.height - 4)
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.16)) }
                .frame(width: size.width, height: size.height)
                .accessibilityIdentifier("OptionTalkClipboardNotice")
        } else if let layout = compactLayout {
            ZStack(alignment: .topLeading) {
                if model.showsLivePreview, let preview = layout.preview {
                    livePreview
                        .position(x: preview.midX - layout.frame.minX, y: layout.frame.maxY - preview.midY)
                }
                meter
                    .position(x: layout.chip.midX - layout.frame.minX, y: layout.frame.maxY - layout.chip.midY)
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: chipState, initial: true) { _, state in updateChipState(state) }
        } else if model.expanded {
            expandedPanel
        }
    }

    @ViewBuilder
    private var livePreview: some View {
        let label = RollingPreviewLines(preview: preview, reduceMotion: reduceMotion, animatesInk: fadeEnd != nil)
            .frame(width: preview.size?.width, height: preview.size?.height)
        if reduceTransparency || contrast == .increased {
            label.background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        } else {
            label
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.76), in: RoundedRectangle(cornerRadius: 14))
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder
    private var chipSurface: some View {
        if reduceTransparency {
            chipContent
                .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
        } else {
            chipContent
                // Keep the foreground legible when the window behind the glass has the opposite appearance.
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.45), in: Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
        }
    }

    private var meter: some View {
        chipSurface
            .overlay {
                if model.recording {
                    Capsule(style: .circular)
                        .strokeBorder(recordingColors.ring, lineWidth: 1.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var chipContent: some View {
        let level = model.recording && !reduceMotion ? AudioMeter.displayLevel(model.inputLevel) : 0
        let dots = HStack(spacing: 0) {
            ForEach(Self.recordingGrowth.indices, id: \.self) { index in
                let height = 4 + meterLevel * Self.recordingGrowth[index]
                Capsule(style: .circular)
                    .frame(width: 4, height: height)
                    .anchorPreference(key: VoiceParticleTips.self, value: .bounds) { anchor in
                        model.recording && !reduceMotion && (2...4).contains(index) ? [index: anchor] : [:]
                    }
                    .frame(width: 8, height: 19)
            }
        }
        return dots
        .foregroundStyle(model.recording ? recordingColors.dots : Color.primary)
        .frame(width: compactLayout?.chip.width ?? min(size.width, CompactPanelLayout.chipSize.width),
               height: compactLayout?.chip.height ?? CompactPanelLayout.chipSize.height)
        .onChange(of: level, initial: true) { previous, current in
            let animation: Animation? = reduceMotion || !model.recording ? nil :
                .easeOut(duration: current > previous ? 0.045 : 0.18)
            withAnimation(animation) { meterLevel = current }
        }
        .accessibilityHidden(true)
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HoldToTalkButton { model.holdButton($0) }
                .frame(height: 34)
                .help("누르고 있는 동안 녹음합니다. 놓는 순간의 입력 커서를 사용합니다.")
            companionControls
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    status(model.status)
                    if let result = model.finalTranscript { transcript(result) }
                    Button {
                        model.openDictionary?(.browse)
                    } label: {
                        Label("사용자 사전", systemImage: "character.book.closed")
                    }
                    .disabled(model.busy)
                    .accessibilityIdentifier("BlaaaUserDictionaryPanel")
                    Divider()
                    settings
                }
                .padding(.trailing, 9)
                .padding(.vertical, 4)
            }
            .accessibilityLabel("Blaaa 상태 및 설정")
            Divider()
            HStack(spacing: 7) {
                grip
                Text("Blaaa").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 2)
                if model.busy {
                    Button("취소") { model.cancel() }.controlSize(.small)
                } else {
                    Text(model.shortcut.badge)
                        .font(.system(.caption, design: .monospaced))
                        .accessibilityLabel(model.shortcut.label)
                }
                Button {
                    model.expanded = false
                } label: {
                    Label("패널 접기", systemImage: "chevron.down")
                        .labelStyle(.iconOnly)
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("패널 접기")
                .accessibilityIdentifier("OptionTalkCollapse")
            }
        }
        .padding(10)
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
    }

    private var grip: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 27, height: 28)
            .background(.quaternary, in: Capsule())
            .overlay { PanelDragRegion() }
            .help("이 영역을 끌어 패널 이동")
            .accessibilityHidden(true)
    }

    private func status(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: model.error ? "exclamationmark.circle.fill" : model.recording ? "waveform" : "circle.fill")
                .font(.system(size: model.error || model.recording ? 12 : 7))
                .foregroundStyle(model.error ? Color.orange : model.recording ? Color.red : Color.teal)
                .frame(width: 13, height: 15)
                .accessibilityHidden(true)
            Text(message).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.error ? "오류. \(message)" : message)
    }

    private func transcript(_ result: FinalTranscript) -> some View {
        let showingRaw = rawTranscriptID == result.id
        return VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(showingRaw ? AttributedString(result.raw) : Self.highlighted(result))
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 74)
            .accessibilityLabel("인식한 텍스트")
            if !result.corrections.isEmpty {
                HStack {
                    Text("사전 적용 \(result.corrections.count)곳").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(showingRaw ? "수정본 보기" : "원문 보기") { rawTranscriptID = showingRaw ? nil : result.id }
                }
                .controlSize(.small)
                if !model.busy {
                    Menu("적용 항목 편집") {
                        ForEach(affectedEntries(result), id: \.id) { item in
                            Button(item.spelling) { model.openDictionary?(.edit(item.id)) }
                        }
                    }
                    .controlSize(.small)
                    .disabled(affectedEntries(result).isEmpty)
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
                .controlSize(.small)
            }
        }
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

    private func affectedEntries(_ result: FinalTranscript) -> [DictionaryEntry] {
        let ids = Set(result.corrections.map(\.entryID))
        return dictionary.entries.filter { ids.contains($0.id) }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("누르고 말하기", selection: $model.shortcut) {
                Text("왼쪽 Option").tag(OptionSide.left)
                Text("오른쪽 Option").tag(OptionSide.right)
            }
            .pickerStyle(.segmented)
            .disabled(model.busy)
            Toggle("Cohere Nano 사용", isOn: $model.useNano)
                .disabled(model.busy)
            Text(model.nanoStatus).font(.caption)
            Picker("Apple 인식 언어", selection: $model.locale) {
                Text("한국어").tag("ko-KR")
                Text("English").tag("en-US")
            }
            .pickerStyle(.segmented)
            .disabled(model.busy || model.preparingModel)
            Text(model.modelStatus).font(.caption)
            Button(model.preparingModel ? "모델 준비 중…" : "모델 준비") {
                Task { await model.checkModel(download: true) }
            }
            .disabled(model.preparingModel || model.busy)
            Text("음성 인식은 기기에서만 실행됩니다. 모델 다운로드에는 인터넷이 필요합니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 7) {
                permission("마이크", model.microphone, action: model.requestMicrophone)
                permission(model.accessibilityLabel, model.accessibility, action: model.requestAccessibility)
                permission("입력 모니터링", model.inputMonitoring, action: model.requestInput)
            }
            Toggle("웹 입력 호환 · 클립보드 붙여넣기 허용", isOn: $model.allowPaste)
                .font(.caption)
                .disabled(model.busy)
            Text("켜면 웹 입력란에 처음부터 붙여넣습니다. 다른 입력란은 직접 입력을 지원하지 않을 때 사용합니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("키 감시 다시 연결") { model.reconnect() }
                Button("전용 테스트 필드") { model.showTestField?() }
            }
            DisclosureGroup("권한 진단", isExpanded: $showPermissionDiagnostic) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.keyReceipt)
                    Text(model.permissionDiagnostic)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    if !model.sessionEvents.isEmpty { Text(model.sessionEvents.joined(separator: "\n")) }
                    Text("설정이 켜져 있는데 결과가 false이면 이 경로의 앱을 다시 등록해 주세요. 이전 빌드의 서명이 남았을 수 있습니다.")
                        .foregroundStyle(.secondary)
                    Button("지금 권한 확인") { model.reconnect() }
                    Button("키 처리 자체 검사 · 녹음 없음") { model.checkShortcut() }.disabled(model.busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)
            HStack {
                Button("패널 위치 초기화", action: resetPosition)
                Spacer()
                Button("종료") { NSApp.terminate(nil) }
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func permission(_ name: String, _ granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Color.teal : Color.secondary)
                .accessibilityHidden(true)
            Text(name).font(.caption).accessibilityLabel("\(name), \(granted ? "허용됨" : "허용 필요")")
            Spacer()
            if !granted {
                Button("허용", action: action).accessibilityLabel("\(name) 허용")
            }
        }
    }
}
