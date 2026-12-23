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
    private lazy var deferral = UpdateDeferral(isBusy: isBusy)

    init(isBusy: @escaping () -> Bool) {
        self.isBusy = isBusy
    }

    func start() {
        guard updater == nil,
              let url = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              !url.isEmpty,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let driver = DictationSafeUpdateDriver(hostBundle: .main, deferral: deferral)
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
        deferral.deferTerminationIfNeeded(updating: updater?.sessionInProgress == true) { allow in
            NSApp.reply(toApplicationShouldTerminate: allow)
        }
    }
}

@MainActor private final class DictationSafeUpdateDriver: SPUStandardUserDriver {
    private let deferral: UpdateDeferral

    init(hostBundle: Bundle, deferral: UpdateDeferral) {
        self.deferral = deferral
        super.init(hostBundle: hostBundle, delegate: nil)
    }

    private func installationReply(_ reply: @escaping (SPUUserUpdateChoice) -> Void) -> (SPUUserUpdateChoice) -> Void {
        { [deferral] choice in
            if choice == .install {
                deferral.present { reply(choice) }
            } else {
                reply(choice)
            }
        }
    }

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        deferral.present { super.showUpdateFound(with: item, state: state, reply: self.installationReply(reply)) }
    }

    override func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        deferral.present { super.showUpdateReleaseNotes(with: downloadData) }
    }

    override func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        deferral.present { super.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        deferral.present { super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        deferral.discardUpdate()
        deferral.present { super.showUpdaterError(error, acknowledgement: acknowledgement) }
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        deferral.present { super.showReady(toInstallAndRelaunch: self.installationReply(reply)) }
    }

    override func dismissUpdateInstallation() {
        deferral.discardUpdate()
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
