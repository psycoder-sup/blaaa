import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@main struct BlaaaCompanionApp: App {
    var body: some Scene {
        WindowGroup { CompanionView() }
    }
}

private struct CompanionView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @ScaledMetric(relativeTo: .body) private var statusHeight: CGFloat = 74
    @StateObject private var model = DictationModel()
    @State private var code = ""
    @State private var remember = false
    @State private var language = Locale.preferredLanguages.first ?? "en-US"

    private var languages: [String] {
        let preferred = Locale.preferredLanguages.first ?? "en-US"
        return [preferred] + ["ko-KR", "en-US"].filter { $0 != preferred }
    }

    var body: some View {
        NavigationStack {
            home
                .navigationTitle("Blaaa")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            settings
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .disabled(model.phase != .idle)
                    }
                }
        }
        .overlay {
            if scenePhase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setForeground(phase == .active, enteringBackground: phase == .background)
        }
        .onChange(of: model.connection) { _, connection in
            if connection == .connected {
                code = ""
                remember = false
            }
        }
        .onChange(of: model.feedback) { _, feedback in
            if scenePhase == .active, !feedback.isEmpty {
                UIAccessibility.post(notification: .announcement, argument: feedback)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                model.cancelRecording()
            }
        }
    }

    private var home: some View {
        GeometryReader { geometry in
            ScrollView {
                recordingControls
                    .frame(maxWidth: 420)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onDisappear { model.cancelRecording() }
    }

    private var recordingControls: some View {
        VStack(spacing: 18) {
            recordingControl
                .frame(width: 180, height: 180)

            VStack(spacing: 6) {
                Text(holdTitle)
                    .font(.title2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(recordingStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: statusHeight, alignment: .top)

            Label(connectionTitle, systemImage: model.connection == .connected ? "checkmark.circle" : "desktopcomputer")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    private var recordingControl: some View {
        let requestPermission: (() -> Void)? = model.hasPermissions ? nil : { model.enablePermissions() }
        let enabled = !model.requestingPermissions && (model.phase == .idle || model.phase == .recording)
        return HoldControl(
            title: holdTitle,
            phase: model.phase,
            enabled: enabled,
            requestPermission: requestPermission,
            onPress: { startRecording(from: $0) },
            onLift: { model.lift() },
            onCancel: { model.cancelRecording() }
        )
        .disabled(!enabled)
    }

    private var settings: some View {
        Form {
            Section("Mac connection") {
                Label(connectionTitle, systemImage: "desktopcomputer")
                connectionControls
                if !model.connectionNotice.isEmpty {
                    Text(model.connectionNotice)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Dictation") {
                Picker("Dictation language", selection: $language) {
                    ForEach(languages, id: \.self) { identifier in
                        Text(Locale.current.localizedString(forIdentifier: identifier) ?? identifier).tag(identifier)
                    }
                }
                if !model.hasPermissions {
                    Button(permissionTitle, action: model.enablePermissions)
                        .disabled(model.requestingPermissions)
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            if !model.transcript.isEmpty {
                Section("Last transcript") {
                    Text(model.transcript)
                    Button("Copy", systemImage: "doc.on.doc", action: copyTranscript)
                    if model.feedback == "Copied." {
                        Text(model.feedback).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var connectionControls: some View {
        if let mac = model.rememberedMac {
            Label("Remembered Mac · \(mac)", systemImage: "desktopcomputer")
            Button("Forget Device", role: .destructive, action: model.forgetDevice)
                .disabled(model.phase != .idle)
        } else if model.rememberStorageUnavailable {
            Button("Forget Device", role: .destructive, action: model.forgetDevice)
                .disabled(model.phase != .idle || model.connection == .forgetting)
        }

        switch model.connection {
        case .connected, .searching, .authenticating, .remembering:
            Button("Disconnect", action: model.disconnect)
                .buttonStyle(.bordered)
        case .forgetting:
            EmptyView()
        case .off, .unavailable:
            if model.rememberedMac != nil {
                Button("Reconnect", action: model.reconnect)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.phase != .idle)
            } else {
                pairingControls
            }
        }
    }

    private var pairingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(PairingEnrollment.current.usesLocalPIN
                 ? "Turn on the receiver in the Mac test window and enter its four-digit code."
                 : "Turn on the iPhone receiver in Blaaa, then enter the pairing code.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            SecureField(PairingEnrollment.current.usesLocalPIN ? "Four-digit test code" : "Mac pairing code", text: $code)
                .keyboardType(PairingEnrollment.current.usesLocalPIN ? .numberPad : .default)
                .textContentType(nil)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Mac pairing code")
                .onChange(of: code) { _, input in
                    if PairingEnrollment.current.usesLocalPIN {
                        code = String(decoding: input.utf8.filter { (48...57).contains($0) }.prefix(4), as: UTF8.self)
                    }
                }
            if !model.rememberStorageUnavailable {
                Toggle("Remember This Mac", isOn: $remember)
            }
            Button("Connect") {
                guard let pairing = PairingEnrollment.current.parse(code) else { return }
                model.connect(pairing, remember: remember)
            }
            .buttonStyle(.borderedProminent)
            .disabled(PairingEnrollment.current.parse(code) == nil)
            if !PairingEnrollment.current.available {
                Text("This test build is missing its local pairing configuration.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.phase != .idle)
    }

    private var connectionTitle: String {
        switch model.connection {
        case .off: "Mac disconnected"
        case .searching: "Looking for your Mac…"
        case .authenticating: "Verifying pairing…"
        case .remembering: "Saving this Mac…"
        case .connected: "Mac connected"
        case .unavailable:
            model.rememberedMac == nil
                ? "Mac unavailable · check the code and Local Network access"
                : "Mac unavailable · check the receiver and Local Network access"
        case .forgetting: "Removing device authorization…"
        }
    }

    private var holdTitle: String {
        switch model.phase {
        case .idle: model.hasPermissions ? (voiceOverEnabled ? "Start recording" : "Hold to talk") : permissionTitle
        case .recording: "Listening"
        case .finalizing: "Processing speech…"
        case .sending: "Waiting for Mac…"
        }
    }

    private var permissionTitle: String {
        model.requestingPermissions ? "Waiting for permission…" : "Enable microphone and speech"
    }

    private var recordingStatus: String {
        switch model.phase {
        case .idle:
            if !model.feedback.isEmpty { return model.feedback }
            return model.hasPermissions
                ? (voiceOverEnabled ? "Double-tap to start or finish." : "Hold while speaking. Lift to finish.")
                : "Blaaa needs access to both to record."
        case .recording:
            return voiceOverEnabled ? "Double-tap to finish." : "Lift to finish."
        case .finalizing:
            return "Finishing the transcript on this iPhone."
        case .sending:
            return "Waiting for the Mac to confirm insertion."
        }
    }

    private func startRecording(from view: UIView) {
        model.press(locale: Locale(identifier: language)) {
            if #available(iOS 17.5, *) {
                UIImpactFeedbackGenerator(style: .light, view: view).impactOccurred()
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    private func copyTranscript() {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: model.transcript]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        model.copyFeedback()
    }
}

private struct HoldControl: UIViewRepresentable {
    var title: String
    var phase: DictationModel.Phase
    var enabled: Bool
    var requestPermission: (() -> Void)?
    var onPress: (UIView) -> Void
    var onLift: () -> Void
    var onCancel: () -> Void

    func makeUIView(context: Context) -> HoldButton {
        let button = HoldButton(type: .system)
        button.isMultipleTouchEnabled = false
        button.addTarget(button, action: #selector(HoldButton.press), for: .touchDown)
        button.addTarget(button, action: #selector(HoldButton.liftInside), for: .touchUpInside)
        button.addTarget(button, action: #selector(HoldButton.lift), for: .touchUpOutside)
        button.addTarget(button, action: #selector(HoldButton.cancel), for: .touchCancel)
        button.accessibilityIdentifier = "record-control"
        return button
    }

    func updateUIView(_ button: HoldButton, context: Context) {
        button.control = self
        let recording = phase == .recording
        let image: String
        switch phase {
        case .idle: image = "mic.fill"
        case .recording: image = "waveform"
        case .finalizing: image = "ellipsis"
        case .sending: image = "arrow.up"
        }
        var configuration = UIButton.Configuration.filled()
        configuration.image = UIImage(systemName: image, withConfiguration: UIImage.SymbolConfiguration(pointSize: 56, weight: .medium))
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = recording ? .systemRed : .label
        configuration.baseForegroundColor = recording ? .white : .systemBackground
        button.configuration = configuration
        button.isEnabled = enabled
        button.accessibilityLabel = title
        button.accessibilityHint = enabled && requestPermission == nil
            ? (recording ? "Finishes recording." : "Starts recording. Activate again to finish.")
            : nil
    }

    final class HoldButton: UIButton {
        var control: HoldControl?

        @objc func press() {
            guard isEnabled, let control, control.enabled else { return }
            control.onPress(self)
        }

        @objc func liftInside() {
            guard isEnabled, let control, control.enabled else { return }
            if let requestPermission = control.requestPermission {
                requestPermission()
            } else {
                control.onLift()
            }
        }

        @objc func lift() {
            guard isEnabled, let control, control.enabled else { return }
            control.onLift()
        }
        @objc func cancel() { control?.onCancel() }

        override func accessibilityActivate() -> Bool {
            guard isEnabled, let control, control.enabled else { return false }
            if control.requestPermission != nil || control.phase == .recording {
                liftInside()
            } else {
                press()
            }
            return true
        }
    }
}
