import AppKit
import OptionTalkCore
import SwiftUI

struct OverlayView: View {
    @ObservedObject var model: AppModel
    let size: CGSize
    let compactLayout: OverlayPanel.Layout?
    let preview: OverlayPreview
    let voiceMeter: VoiceMeter?
    let signal: VoiceParticleStream?
    let showsClipboardNotice: Bool
    let updateChipState: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private let forceReduceMotion: Bool
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    @State private var completedFade: Date?

    init(model: AppModel, size: CGSize, compactLayout: OverlayPanel.Layout? = nil,
         preview: OverlayPreview = OverlayPreview(), voiceMeter: VoiceMeter? = nil, signal: VoiceParticleStream? = nil,
         showsClipboardNotice: Bool = false, updateChipState: @escaping (String) -> Void = { _ in },
         forceReduceMotion: Bool = false) {
        self.model = model
        self.size = size
        self.compactLayout = compactLayout
        self.preview = preview
        self.voiceMeter = voiceMeter
        self.signal = signal
        self.showsClipboardNotice = showsClipboardNotice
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
        panelContent.overlay {
            if !showsClipboardNotice, let layout = compactLayout {
                let activeMeter = model.recording && !reduceMotion ? voiceMeter : nil
                let activeSignal = model.showsLivePreview && layout.signalTarget != nil ? signal : nil
                VoiceMeterCanvas(meter: activeMeter, stream: activeSignal,
                                 barColor: model.recording ? recordingColors.dots : .primary,
                                 origin: CGPoint(x: layout.chip.midX - layout.frame.minX,
                                                 y: layout.frame.maxY - layout.chip.midY),
                                 absorptions: fadeEnd == nil ? [] : layout.absorptions, scroll: preview.transcript.scroll,
                                 previewBottom: layout.preview.map { layout.chip.midY - $0.minY },
                                 panelRect: layout.preview.map { CGRect(x: $0.minX - layout.frame.minX,
                                     y: layout.frame.maxY - $0.maxY, width: $0.width, height: $0.height) })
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
        guard model.showsLivePreview, !reduceMotion, let end = preview.transcript.presentationEnd,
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
        }
    }

    @ViewBuilder
    private var livePreview: some View {
        let label = RollingPreviewLines(preview: preview, animatesInk: fadeEnd != nil)
            .environment(\.colorScheme, .dark)
            .frame(width: preview.size?.width, height: preview.size?.height)
        label.background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var chipSurface: some View {
        chipContent.background(Color(white: 0.13), in: Capsule())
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
        Color.clear
            .frame(width: compactLayout?.chip.width, height: compactLayout?.chip.height)
            .accessibilityHidden(true)
    }

}
