import AppKit
import OptionTalkCore
import SwiftUI

extension OnboardingPermission {
    var title: String {
        switch self {
        case .microphone: return L10n.text("permissions.microphone")
        case .inputMonitoring: return L10n.text("permissions.inputMonitoring")
        case .accessibility: return L10n.text(L10n.accessibilityPermissionKey)
        }
    }

    var detail: String {
        switch self {
        case .microphone: return L10n.text("onboarding.microphone.detail")
        case .inputMonitoring: return L10n.text("onboarding.input.detail")
        case .accessibility: return L10n.text("onboarding.accessibility.detail")
        }
    }

    var symbol: String {
        switch self {
        case .microphone: return "mic"
        case .inputMonitoring: return "keyboard"
        case .accessibility: return "text.cursor"
        }
    }
}

extension OnboardingLanguage {
    var name: String { self == .korean ? "한국어" : "English" }
    var sample: String { self == .korean ? "오늘 회의 내용을 정리해 주세요." : "Please send me a recap of today’s meeting." }
}

extension OnboardingStep {
    var label: String {
        switch self {
        case .welcome: return L10n.text("onboarding.step.welcome")
        case .permissions: return L10n.text("onboarding.step.permissions")
        case .language: return L10n.text("onboarding.step.language")
        case .playground: return L10n.text("onboarding.step.playground")
        case .ready: return L10n.text("onboarding.step.ready")
        }
    }
}

enum OnboardingClock {
    private static let origin = ProcessInfo.processInfo.systemUptime
    static var now: Double { ProcessInfo.processInfo.systemUptime - origin }
}

struct OnboardingRenderOptions {
    var time: Double?
    var reduceMotion = false
    var entrance = 1.0
}

extension EnvironmentValues {
    @Entry var onboardingRender = OnboardingRenderOptions()
}

private struct OnboardingEntrance: ViewModifier, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(progress).offset(y: (1 - progress) * 11)
    }
}

struct OnboardingView: View {
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject var model: AppModel
    let appIcon: NSImage
    let appURL: URL?
    let revealApp: () -> Void
    let showLoginItems: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.onboardingRender) private var render
    @AccessibilityFocusState private var headingFocused: Bool

    private var dark: Bool { scheme == .dark }
    private var reduceMotion: Bool { render.reduceMotion || systemReduceMotion }
    private var canvas: Color {
        dark ? Color(red: 0.092, green: 0.085, blue: 0.121) : Color(red: 0.984, green: 0.980, blue: 0.992)
    }
    private var cardColor: Color { dark ? .white.opacity(0.048) : .white.opacity(0.72) }
    private var line: Color { .primary.opacity(contrast == .increased ? 0.25 : 0.10) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                let compact = viewport.size.height < 490
                ScrollView {
                    VStack(spacing: flow.step == .permissions ? 8 : 7) {
                        artwork(compact: compact)
                        page
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 24)
                    .padding(.top, compact ? 20 : 24)
                    .padding(.bottom, compact ? 12 : 18)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                    .modifier(OnboardingEntrance(progress: reduceMotion ? 1 : render.entrance))
                }
                .defaultScrollAnchor(.top)
                .id(flow.step)
                .transition(reduceMotion ? .identity : .modifier(active: OnboardingEntrance(progress: 0),
                                                               identity: OnboardingEntrance(progress: 1)))
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(canvas)
        .font(.system(size: 13))
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.27), value: flow.step)
        .onChange(of: flow.step) {
            Task { @MainActor in
                await Task.yield()
                headingFocused = true
            }
        }
    }

    private func artwork(compact: Bool) -> some View {
        let height: CGFloat = switch flow.step {
        case .welcome: compact ? 160 : 245
        case .permissions: compact ? 62 : 92
        default: compact ? 160 : 204
        }
        return Group {
            if let time = render.time {
                hero(at: time)
            } else if flow.isWindowPresented {
                if reduceMotion {
                    hero(at: 0)
                } else if let pausedAt = flow.artworkPausedAt {
                    hero(at: pausedAt)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 24)) { _ in
                        hero(at: OnboardingClock.now)
                    }
                }
            }
        }
        .frame(maxWidth: height * 2)
        .frame(height: height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func hero(at time: Double) -> some View {
        let levels: [Double] = switch flow.step {
        case .welcome:
            flow.welcomeDemo.levels(at: time, reduceMotion: reduceMotion)
        case .playground where model.recording:
            model.inputBands.levels.map { min(1, max(0, $0)) }
        default:
            Array(repeating: 0, count: 7)
        }
        let pressed = flow.step == .welcome ? flow.welcomeDemo.isHeld : flow.step == .playground && model.recording
        return OnboardingArtwork(stage: flow.step.rawValue, time: reduceMotion ? 0 : time, levels: levels, pressed: pressed)
            .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    @ViewBuilder private var page: some View {
        switch flow.step {
        case .welcome: welcome
        case .permissions: permissions
        case .language: language
        case .playground: practice
        case .ready: ready
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: flow.step == .welcome || flow.step == .ready ? 39 : 31, weight: .semibold))
                .tracking(-0.9)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            heading(L10n.text("onboarding.welcome.title"), L10n.text("onboarding.welcome.detail"))
            VStack(spacing: 10) {
                HStack(spacing: 9) {
                    Button {
                        flow.toggleWelcomeDemo(at: render.time ?? OnboardingClock.now)
                    } label: {
                        Text(model.shortcut.badge)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(flow.welcomeDemo.isHeld ? BlaaaDots.tint(scheme) : Color.primary)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 36)
                    }
                    .controlSize(.regular)
                    .accessibilityLabel(L10n.text(flow.welcomeDemo.isHeld ? "onboarding.welcome.demoRelease" : "onboarding.welcome.demoPress"))
                    Text(flow.welcomeDemo.isHeld ? L10n.text("onboarding.welcome.demoRelease")
                         : L10n.text("onboarding.welcome.tryShortcut", model.shortcut.localizedLabel))
                        .foregroundStyle(.secondary)
                }
                Group {
                    if flow.welcomeDemo == .released {
                        Text(flow.language.sample)
                            .font(.system(size: 18, weight: .medium))
                            .accessibilityIdentifier("BlaaaWelcomeDemoResult")
                    } else {
                        Text(L10n.text("onboarding.welcome.silentPreview")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(minHeight: 24)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: flow.welcomeDemo == .released)
            }
        }
    }

    private var permissions: some View {
        VStack(spacing: 13) {
            heading(L10n.text("onboarding.permissions.title"), L10n.text("onboarding.permissions.detail"))
                .padding(.bottom, 4)
            VStack(spacing: 0) {
                ForEach(OnboardingPermission.allCases, id: \.self) { permission in
                    permissionRow(permission)
                    if permission != .accessibility { Divider().padding(.horizontal, 13) }
                }
            }
            .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(line) }

            if let permission = flow.nextPermission {
                permissionHelp(permission)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func permissionRow(_ permission: OnboardingPermission) -> some View {
        let granted: Bool = switch permission {
        case .microphone: flow.permissions.microphone
        case .inputMonitoring: flow.permissions.inputMonitoring
        case .accessibility: flow.permissions.accessibility
        }
        return HStack(spacing: 12) {
            Image(systemName: permission.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 27)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(permission.title).fontWeight(.semibold)
                Text(permission.detail).foregroundStyle(.secondary).font(.caption)
            }
            Spacer(minLength: 0)
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .accessibilityLabel(L10n.text("permissions.granted"))
            } else if permission == flow.nextPermission {
                Text(L10n.text("onboarding.permissions.next")).font(.caption.bold()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func permissionHelp(_ permission: OnboardingPermission) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if permission == .microphone && flow.microphone == .denied {
                Text(L10n.text("onboarding.microphone.denied"))
                    .foregroundStyle(.secondary)
            }
            if permission != .microphone && !flow.manual {
                HStack(spacing: 9) {
                    OnboardingAppIcon(image: appIcon, url: appURL, size: 36)
                    Text(L10n.text("onboarding.permissions.guide"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if flow.manual {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("onboarding.permissions.path", permission.title)).fontWeight(.semibold)
                    Text(L10n.text(permission == .microphone ? "onboarding.microphone.manual" : "onboarding.permissions.manual"))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("onboarding.permissions.restart")).foregroundStyle(.secondary)
                }
                if permission != .microphone && appURL != nil {
                    Button(L10n.text("onboarding.permissions.reveal"), action: revealApp)
                }
            }
            if flow.rechecked {
                Label(L10n.text("onboarding.permissions.waiting"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var language: some View {
        VStack(spacing: 19) {
            heading(L10n.text("onboarding.language.title"), L10n.text("onboarding.language.detail"))
            VStack(alignment: .leading, spacing: 12) {
                Picker(L10n.text("models.appleLanguage"), selection: Binding(get: { flow.language }, set: flow.chooseLanguage)) {
                    ForEach(OnboardingLanguage.allCases, id: \.self) { language in
                        Text(language.name).tag(language)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(L10n.text("models.appleLanguage"))
                .disabled(flow.modelState.working)
                Divider()
                switch flow.modelState {
                case .unchecked, .checking:
                    ProgressView(L10n.text("onboarding.language.checking")).controlSize(.small)
                case .downloading:
                    if let progress = flow.download { ModelDownloadView(progress: progress) }
                    else { ProgressView(L10n.text("onboarding.language.downloading")).controlSize(.small) }
                case .ready:
                    Label(L10n.text("onboarding.language.ready"), systemImage: "checkmark.circle.fill")
                case .notInstalled:
                    Label(L10n.text("onboarding.language.required"), systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                case .failed:
                    Label(L10n.text("onboarding.language.failed"), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(line) }
            .frame(maxWidth: 380)
        }
    }

    private var practice: some View {
        VStack(spacing: 12) {
            heading(L10n.text("onboarding.practice.title"), L10n.text("onboarding.practice.detail", model.shortcut.localizedLabel))
            VStack(spacing: 6) {
                if let result = model.practiceResult {
                    Label(L10n.text("onboarding.result"), systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                    Text(result)
                        .font(.system(size: 19, weight: .medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .accessibilityIdentifier("BlaaaOnboardingTrialResult")
                } else {
                    Text(flow.language.sample)
                        .font(.system(size: 19, weight: .medium))
                        .multilineTextAlignment(.center)
                    Text(L10n.text("onboarding.practice.sample")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .frame(maxWidth: 450, minHeight: 66)
            .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(line) }
            if model.busy || model.error {
                Label(model.status, systemImage: model.error ? "exclamationmark.circle" : "waveform")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("BlaaaOnboardingTrialStatus")
            }
            if flow.modelState.working {
                ProgressView(L10n.text("onboarding.language.checking")).controlSize(.small)
            } else if !model.keys.connected && model.permissions.ready {
                VStack(spacing: 6) {
                    Text(L10n.text("onboarding.practice.reconnect.detail")).foregroundStyle(.secondary)
                    Button(L10n.text("permissions.reconnect")) { model.reconnect() }
                }
            }
            Text(L10n.text("onboarding.practice.private")).foregroundStyle(.secondary).font(.caption)
        }
        .multilineTextAlignment(.center)
    }

    private var ready: some View {
        VStack(spacing: 15) {
            heading(L10n.text("onboarding.ready.title"), L10n.text("onboarding.ready.detail", model.shortcut.localizedLabel))
            VStack(alignment: .leading, spacing: 12) {
                Label(L10n.text("onboarding.ready.mail"), systemImage: "envelope")
                Label(L10n.text("onboarding.ready.notes"), systemImage: "note.text")
                Label(L10n.text("onboarding.ready.menu"), systemImage: "waveform")
            }
            .padding(.vertical, 3)
            if flow.modelState.working {
                ProgressView(L10n.text("onboarding.language.checking")).controlSize(.small)
            }
            switch flow.login {
            case .enabled:
                Label(L10n.text("onboarding.login.enabled"), systemImage: "checkmark.circle.fill")
            case .approval:
                VStack(spacing: 6) {
                    Text(L10n.text("onboarding.login.approval"))
                    Button(L10n.text("onboarding.login.open"), action: showLoginItems)
                }
            case .off, .failed:
                VStack(spacing: 6) {
                    Button(L10n.text("onboarding.login.enable"), action: flow.startAtLogin)
                    if flow.login == .failed {
                        Text(L10n.text("onboarding.login.failed")).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if flow.step != .welcome {
                Button(L10n.text("onboarding.back"), action: flow.back)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            }
            Spacer()
            switch flow.step {
            case .welcome:
                primary("onboarding.start", action: flow.next)
            case .permissions:
                if let permission = flow.nextPermission {
                    if flow.manual {
                        Button(L10n.text("onboarding.permissions.check"), action: flow.checkAgain)
                    } else if permission != .microphone {
                        Button(L10n.text("onboarding.permissions.manualButton"), action: flow.showManual)
                    }
                    primary(permission == .microphone && flow.microphone == .undetermined
                            ? "onboarding.microphone.allow" : "onboarding.permissions.open") { flow.allow(permission) }
                        .disabled(flow.requestingMicrophone)
                } else { primary("onboarding.continue", action: flow.next) }
            case .language:
                if flow.modelState == .notInstalled {
                    primary("onboarding.language.download") { flow.prepare(download: true) }
                } else if flow.modelState == .failed {
                    primary("onboarding.retry") { flow.prepare(download: true) }
                } else {
                    primary("onboarding.continue", action: flow.next).disabled(!flow.canAdvance)
                }
            case .playground:
                if model.practiceResult != nil || model.error {
                    Button(L10n.text("onboarding.retry"), action: model.resetPractice).disabled(model.busy)
                }
                primary("onboarding.continue", action: flow.next).disabled(!flow.canAdvance)
            case .ready:
                primary("onboarding.finish", action: flow.next).disabled(!flow.canAdvance)
            }
        }
        .overlay { progressMarks.allowsHitTesting(false) }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(.horizontal, 26)
        .padding(.vertical, 13)
        .frame(minHeight: 62)
        .overlay(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
    }

    private var progressMarks: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { step in
                let selected = flow.step == step
                Capsule()
                    .fill(selected ? BlaaaDots.tint(scheme) : Color.primary.opacity(0.24))
                    .frame(width: selected ? 17 : 5, height: 5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("onboarding.progress", Int64(flow.step.rawValue + 1),
                                     Int64(OnboardingStep.allCases.count), flow.step.label))
    }

    private func primary(_ key: String, action: @escaping () -> Void) -> some View {
        Button(L10n.text(key), action: action)
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("BlaaaOnboardingContinue")
    }
}

private struct ModelDownloadView: View {
    @StateObject private var progress: DownloadProgress

    init(progress: Progress) { _progress = StateObject(wrappedValue: DownloadProgress(progress)) }

    var body: some View {
        if progress.fraction > 0 {
            ProgressView(value: progress.fraction) {
                Text(L10n.text("onboarding.language.downloading"))
            } currentValueLabel: {
                Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
            }
        } else {
            ProgressView(L10n.text("onboarding.language.downloading")).controlSize(.small)
        }
    }
}

private final class DownloadProgress: ObservableObject {
    @Published var fraction: Double
    private var observation: NSKeyValueObservation?

    init(_ progress: Progress) {
        fraction = progress.fractionCompleted
        observation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] _, change in
            guard let fraction = change.newValue else { return }
            DispatchQueue.main.async { self?.fraction = fraction }
        }
    }
}

struct BlaaaDots: View {
    let size: CGFloat
    let spacing: CGFloat
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.onboardingRender) private var render
    @Environment(\.colorScheme) private var scheme

    private var reduceMotion: Bool { systemReduceMotion || render.reduceMotion }

    static func tint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 0.45, blue: 0.56) : Color(red: 0.74, green: 0.19, blue: 0.32)
    }

    var body: some View {
        Group {
            if reduceMotion { dots(at: 0) }
            else if let time = render.time { dots(at: time) }
            else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                    dots(at: OnboardingClock.now)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func dots(at time: Double) -> some View {
        HStack(spacing: spacing) {
            ForEach(0..<7) { index in
                let phase = (time * 0.68 + Double(6 - index) * 0.1).truncatingRemainder(dividingBy: 1)
                Circle()
                    .fill(Self.tint(scheme))
                    .frame(width: size, height: size)
                    .opacity(reduceMotion ? 1 : sin(phase * .pi) * 0.85 + 0.15)
                    .offset(y: reduceMotion ? 0 : 10 - phase * 22)
            }
        }
    }
}
