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
