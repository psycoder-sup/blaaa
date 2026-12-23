import SwiftUI

struct CompanionControls: View {
    @ObservedObject var receiver: CompanionReceiver
    let toggle: () -> Void
    let showCode: () -> Void
    let forget: () -> Void

    init(receiver: CompanionReceiver, toggle: @escaping () -> Void, showCode: @escaping () -> Void,
         forget: @escaping () -> Void = {}) {
        self.receiver = receiver
        self.toggle = toggle
        self.showCode = showCode
        self.forget = forget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label("iPhone Companion", systemImage: "iphone")
                    .font(.subheadline.weight(.semibold))
                Text(receiver.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("BlaaaCompanionStatus")
            }
            HStack(spacing: 6) {
                Button(receiver.enabled ? "Turn receiver off" : "Turn receiver on", action: toggle)
                    .accessibilityIdentifier("BlaaaCompanionToggle")
                if receiver.enabled {
                    Button("Show pairing code", action: showCode)
                        .accessibilityIdentifier("BlaaaCompanionShowCode")
                }
            }
            .controlSize(.small)
            if !receiver.rememberStatus.isEmpty || receiver.canForget {
                HStack(spacing: 6) {
                    Text(receiver.rememberStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if receiver.canForget {
                        Button("Forget Device", role: .destructive, action: forget)
                            .accessibilityIdentifier("BlaaaCompanionForget")
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }
}

struct CompanionSettingsRows: View {
    @ObservedObject private var receiver: CompanionReceiver
    let controls: CompanionControls
    let separator: Color

    init(controls: CompanionControls, separator: Color) {
        receiver = controls.receiver
        self.controls = controls
        self.separator = separator
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("iPhone 수신기").fontWeight(.medium)
                    Text(receiver.status).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("BlaaaCompanionStatus")
                }
                Spacer(minLength: 8)
                Button(receiver.enabled ? "Turn receiver off" : "Turn receiver on", action: controls.toggle)
                    .accessibilityIdentifier("BlaaaCompanionToggle")
            }
            .padding(14)

            if receiver.pairingCode != nil {
                divider
                HStack {
                    Text("페어링 코드").fontWeight(.medium)
                    Spacer()
                    Button("Show pairing code", action: controls.showCode)
                        .accessibilityIdentifier("BlaaaCompanionShowCode")
                }
                .padding(14)
            }
            if !receiver.rememberStatus.isEmpty || receiver.canForget {
                divider
                HStack(spacing: 12) {
                    Text(receiver.rememberStatus).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if receiver.canForget {
                        Button("Forget Device", role: .destructive, action: controls.forget)
                            .accessibilityIdentifier("BlaaaCompanionForget")
                    }
                }
                .padding(14)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(separator).frame(height: 1).padding(.horizontal, 14).accessibilityHidden(true)
    }
}
