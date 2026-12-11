import AppKit
import OptionTalkCore
import SwiftUI

struct OverlayView: View {
    @ObservedObject var model: AppModel
    let size: CGSize
    let resetPosition: () -> Void
    @State private var showPermissionDiagnostic = false

    private var chipState: (label: String, symbol: String, tint: Color) {
        if model.recording { return ("듣는 중", "waveform", .red) }
        if model.busy { return (model.text.isEmpty ? "처리 중" : "정리 중", "waveform", .teal) }
        if !model.text.isEmpty { return ("텍스트 보기", "text.bubble", model.error ? .orange : .teal) }
        if model.error || !model.permissions.missing(accessibilityLabel: model.accessibilityLabel).isEmpty {
            return ("확인 필요", "exclamationmark.circle.fill", .orange)
        }
        if model.preparingModel { return ("준비 중", "mic", .secondary) }
        if !model.modelReady { return ("모델 준비", "mic", .orange) }
        return ("Blaaa", "mic.fill", .teal)
    }

    var body: some View {
        if model.expanded { expandedPanel } else { chip }
    }

    private var chip: some View {
        let state = chipState
        return HStack(spacing: 0) {
            grip
            Button {
                model.expanded = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: state.symbol)
                        .foregroundStyle(state.tint)
                    Text(state.label)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 6)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Blaaa 펼치기")
            .accessibilityValue(state.label)
            .accessibilityHint("전체 상태, 녹음 버튼 및 설정을 엽니다.")
            .accessibilityIdentifier("OptionTalkExpand")
            .help("Blaaa 펼치기")
        }
        .padding(.leading, 5)
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.16)).allowsHitTesting(false) }
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HoldToTalkButton { model.holdButton($0) }
                .frame(height: 34)
                .help("누르고 있는 동안 녹음합니다. 놓는 순간의 입력 커서를 사용합니다.")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    status(model.status)
                    if !model.text.isEmpty { transcript }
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
            Toggle("키보드 입력 언어 따르기", isOn: $model.followKeyboard)
                .accessibilityIdentifier("OptionTalkFollowKeyboard")
            if model.followKeyboard {
                Text("두벌식은 한국어, ABC는 English로 인식합니다. 그 외 입력 소스에는 아래 선택을 사용합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker(model.followKeyboard ? "기본 인식 언어" : "인식 언어", selection: $model.manualLanguage) {
                ForEach(DictationLanguage.allCases, id: \.self) { language in
                    Text(language.label).tag(language)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("OptionTalkManualLanguage")
            Text(model.modelStatus)
                .font(.caption)
                .accessibilityIdentifier("OptionTalkLanguageModelStatus")
            Button(model.preparingModel ? "모델 준비 중…" : "모델 준비") {
                model.prepareModel()
            }
            .disabled(!model.canPrepareModel)
            .accessibilityIdentifier("OptionTalkPrepareLanguageModel")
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
