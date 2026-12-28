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

    private var recordingRing: Color {
        if colorScheme == .dark {
            return Color(red: 1, green: 100.0 / 255, blue: 110.0 / 255)
        }
        return Color(red: 209.0 / 255, green: 41.0 / 255, blue: 68.0 / 255)
    }

    private var chipState: String {
        if case .preparing = model.machine.phase { return L10n.text("indicator.preparingMic") }
        if model.recording { return L10n.text("indicator.listening") }
        if model.busy { return model.text.isEmpty ? L10n.text("indicator.processing") : L10n.text("indicator.finishing") }
        if !model.text.isEmpty { return L10n.text("indicator.showText") }
        if model.error || !model.permissions.ready {
            return L10n.text("indicator.attention")
        }
        if model.preparingModel { return L10n.text("indicator.preparing") }
        if !model.modelReady { return L10n.text("models.prepare") }
        return L10n.text("indicator.idle")
    }

    var body: some View {
        if showsClipboardNotice || model.machine.phase.showsDictationIndicator {
            indicator
        } else {
            Color.clear.frame(width: size.width, height: size.height)
        }
    }

    private var indicator: some View {
        panelContent.overlay {
            if !showsClipboardNotice, let layout = compactLayout {
                let activeMeter = model.recording && !reduceMotion ? voiceMeter : nil
                let activeSignal = model.showsLivePreview && layout.showsSignal ? signal : nil
                VoiceMeterCanvas(meter: activeMeter, stream: activeSignal,
                                 origin: CGPoint(x: layout.chip.midX - layout.frame.minX,
                                                 y: layout.frame.maxY - layout.chip.midY),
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
            Text(L10n.text(model.status == AppModel.unconfirmedClipboardRecoveryStatus
                           ? "indicator.clipboardUnconfirmed" : "indicator.clipboard"))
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
                        .strokeBorder(recordingRing, lineWidth: 1.5)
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
