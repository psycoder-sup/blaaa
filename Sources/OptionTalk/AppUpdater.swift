import AppKit
import Combine
import Sparkle
import SwiftUI

enum UpdateText {
    static func string(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: "Updates")
    }
}

@MainActor final class AppUpdater: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var canCheck = false
    @Published private(set) var checksAutomatically = false

    private let isBusy: () -> Bool
    private var updater: SPUUpdater?
    private var termination: Task<Void, Never>?

    init(isBusy: @escaping () -> Bool) {
        self.isBusy = isBusy
    }

    func start() {
        guard updater == nil,
              let url = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              !url.isEmpty,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let driver = DictationSafeUpdateDriver(hostBundle: .main, delegate: nil)
        driver.isBusy = isBusy
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        do {
            try updater.start()
        } catch {
            return
        }
        self.updater = updater
        available = true
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checksAutomatically)
    }

    func check() {
        guard !isBusy(), let updater, canCheck else { return }
        updater.checkForUpdates()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater?.automaticallyChecksForUpdates = enabled
    }

    func deferTerminationIfNeeded() -> Bool {
        guard updater?.sessionInProgress == true, isBusy() else { return false }
        if termination == nil {
            termination = Task {
                while isBusy() { try? await Task.sleep(for: .milliseconds(100)) }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return true
    }
}

@MainActor private final class DictationSafeUpdateDriver: SPUStandardUserDriver {
    var isBusy: () -> Bool = { false }
    private var presentations: [() -> Void] = []
    private var wait: Task<Void, Never>?

    private func presentWhenIdle(_ presentation: @escaping () -> Void) {
        guard isBusy() || wait != nil else { presentation(); return }
        presentations.append(presentation)
        guard wait == nil else { return }
        wait = Task { [weak self] in
            while let self {
                guard !Task.isCancelled else { return }
                if !isBusy() {
                    let ready = presentations
                    presentations.removeAll()
                    wait = nil
                    for presentation in ready { presentation() }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
        }
    }

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        presentWhenIdle { super.showUpdateFound(with: item, state: state, reply: reply) }
    }

    override func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        presentWhenIdle { super.showUpdateReleaseNotes(with: downloadData) }
    }

    override func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        presentWhenIdle { super.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        presentWhenIdle { super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        presentWhenIdle { super.showUpdaterError(error, acknowledgement: acknowledgement) }
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        presentWhenIdle { super.showReady(toInstallAndRelaunch: reply) }
    }

    override func dismissUpdateInstallation() {
        wait?.cancel()
        wait = nil
        presentations.removeAll()
        super.dismissUpdateInstallation()
    }
}

struct UpdateSettingsView: View {
    @ObservedObject var updater: AppUpdater
    let dictationInProgress: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if updater.available {
                Toggle(UpdateText.string("Automatically check for updates"), isOn: Binding(
                    get: { updater.checksAutomatically },
                    set: updater.setAutomaticChecks
                ))
                Button(UpdateText.string("Check for Updates…"), action: updater.check)
                    .disabled(!updater.canCheck || dictationInProgress)
            } else {
                Text(UpdateText.string("Updates are unavailable in this build."))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
