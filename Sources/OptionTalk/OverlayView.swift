import AppKit
import OptionTalkCore
import SwiftUI

struct OverlayView: View {
    @ObservedObject var model: AppModel
    let width: CGFloat
    let heightLimit: CGFloat
    @State private var showPermissionDiagnostic = false

    static func compactHeight(hasTranscript: Bool) -> CGFloat { hasTranscript ? 219 : 114 }

    private var compactStatus: String {
        if model.busy || model.error { return model.status }
        if !model.permissions.missing(accessibilityLabel: model.accessibilityLabel).isEmpty {
            return "설정에서 필요한 권한을 허용해 주세요."
        }
        if !model.modelReady { return model.modelStatus }
        return model.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            HoldToTalkButton { model.holdButton($0) }
                .frame(height: 30)
                .help("현재 입력 커서를 유지하며 누르는 동안 녹음합니다.")
            if model.expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        status(model.status)
                        if !model.text.isEmpty { transcript }
                        Divider()
                        settings
                    }
                    .padding(.trailing, 10)
                    .padding(.vertical, 4)
                }
                .accessibilityLabel("OptionTalk 설정")
            } else {
                status(compactStatus)
                    .lineLimit(2)
                    .frame(height: 30, alignment: .topLeading)
                    .help(compactStatus)
                if !model.text.isEmpty { transcript }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(width: width, height: min(heightLimit, model.expanded
            ? heightLimit : Self.compactHeight(hasTranscript: !model.text.isEmpty)), alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
    }

    private var header: some View {
        HStack(spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("OptionTalk").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .overlay { PanelDragRegion() }
            .help("이 영역을 끌어 패널 이동")
            if model.busy {
                Button("취소") { model.cancel() }.controlSize(.small)
            } else {
                Text(model.shortcut.badge)
                    .font(.system(.caption, design: .monospaced))
                    .accessibilityLabel(model.shortcut.label)
            }
            Button {
                model.expanded.toggle()
            } label: {
                Label(model.expanded ? "설정 닫기" : "설정", systemImage: model.expanded ? "chevron.up" : "gearshape")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(model.expanded ? "설정 닫기" : "권한 및 언어 설정")
            .accessibilityIdentifier("OptionTalkSettings")
        }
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

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(model.text)
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 74)
            .accessibilityLabel("인식한 텍스트")
            if !model.busy {
                Button("텍스트 복사") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                }
                .controlSize(.small)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("누르고 말하기", selection: $model.shortcut) {
                Text("왼쪽 Option").tag(OptionSide.left)
                Text("오른쪽 Option").tag(OptionSide.right)
            }
            .pickerStyle(.segmented)
            .disabled(model.busy)
            Picker("인식 언어", selection: $model.locale) {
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
                Button("설정 닫기") { model.expanded = false }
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
