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
    @StateObject private var model = DictationModel()
    @State private var code = ""
    @State private var remember = false
    @State private var language = Locale.preferredLanguages.first ?? "en-US"

    private var languages: [String] {
        let preferred = Locale.preferredLanguages.first ?? "en-US"
        return [preferred] + ["ko-KR", "en-US"].filter { $0 != preferred }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Blaaa").font(.system(.largeTitle, design: .rounded, weight: .bold))
                    Label(connectionTitle, systemImage: model.connection == .connected ? "checkmark.circle.fill" : "desktopcomputer")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(model.connection == .connected ? Color.green : Color.secondary)
                }

                connectionControls
                if !model.connectionNotice.isEmpty {
                    Text(model.connectionNotice)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("Dictation language")
                    Spacer()
                    Picker("Dictation language", selection: $language) {
                        ForEach(languages, id: \.self) { identifier in
                            Text(Locale.current.localizedString(forIdentifier: identifier) ?? identifier).tag(identifier)
                        }
                    }
                    .labelsHidden()
                }
                .disabled(model.phase != .idle)

                if !model.hasPermissions {
                    Button(model.requestingPermissions ? "Waiting for permission…" : "Enable microphone and speech") {
                        model.enablePermissions()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.requestingPermissions)
                }

                HoldControl(
                    title: holdTitle,
                    enabled: model.hasPermissions && (model.phase == .idle || model.phase == .recording),
                    recording: model.phase == .recording,
                    onPress: { model.press(locale: Locale(identifier: language)) },
                    onLift: model.lift,
                    onCancel: model.cancelRecording
                )
                .frame(height: 112)
                Text(model.feedback.isEmpty ? "Hold while speaking. Lift to finish." : model.feedback)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                transcriptCard
            }
            .frame(maxWidth: 510)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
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

    @ViewBuilder private var transcriptCard: some View {
        if !model.transcript.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Last transcript").font(.headline)
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc", action: copyTranscript)
                        .buttonStyle(.bordered)
                        .disabled(model.phase != .idle)
                }
                Text(model.transcript)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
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
        case .idle: "Hold to talk"
        case .recording: "Listening · lift to finish"
        case .finalizing: "Finalizing…"
        case .sending: "Waiting for Mac…"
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
    var enabled: Bool
    var recording: Bool
    var onPress: () -> Void
    var onLift: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.isMultipleTouchEnabled = false
        button.addTarget(context.coordinator, action: #selector(Coordinator.press), for: .touchDown)
        button.addTarget(context.coordinator, action: #selector(Coordinator.lift), for: [.touchUpInside, .touchUpOutside])
        button.addTarget(context.coordinator, action: #selector(Coordinator.cancel), for: .touchCancel)
        button.accessibilityHint = "Keep your finger down to record. Lift your finger to finish."
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.control = self
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.image = UIImage(systemName: recording ? "waveform" : "mic.fill")
        configuration.imagePadding = 10
        configuration.titleAlignment = .center
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = recording ? .systemRed : (enabled ? .label : .tertiarySystemFill)
        configuration.baseForegroundColor = recording ? .white : (enabled ? .systemBackground : .secondaryLabel)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .headline)
            return outgoing
        }
        button.configuration = configuration
        button.isEnabled = enabled
        button.accessibilityLabel = title
    }

    @MainActor final class Coordinator: NSObject {
        var control: HoldControl
        init(_ control: HoldControl) { self.control = control }
        @objc func press() { control.onPress() }
        @objc func lift() { control.onLift() }
        @objc func cancel() { control.onCancel() }
    }
}
