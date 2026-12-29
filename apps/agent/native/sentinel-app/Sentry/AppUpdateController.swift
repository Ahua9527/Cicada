import AppKit
import CicadaUI
import Combine
import Foundation
import Sparkle

struct AppUpdateConfiguration: Equatable {
    let feedURL: URL
    let publicEDKey: String

    static func resolve(infoDictionary: [String: Any]?) -> AppUpdateConfiguration? {
        guard let rawFeed = (infoDictionary?["SUFeedURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawFeed.isEmpty,
            let feedURL = URL(string: rawFeed),
            let scheme = feedURL.scheme?.lowercased(),
            scheme == "https",
            let host = feedURL.host,
            !host.isEmpty,
            let rawKey = (infoDictionary?["SUPublicEDKey"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawKey.isEmpty,
            let keyData = Data(base64Encoded: rawKey),
            keyData.count == 32
        else {
            return nil
        }
        return AppUpdateConfiguration(feedURL: feedURL, publicEDKey: rawKey)
    }

    static func formattedAppVersion(infoDictionary: [String: Any]?) -> String {
        let shortVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildVersion = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (shortVersion.isEmpty, buildVersion.isEmpty) {
        case (false, false):
            return "v\(shortVersion) (\(buildVersion))"
        case (false, true):
            return "v\(shortVersion)"
        case (true, false):
            return "build \(buildVersion)"
        case (true, true):
            return ""
        }
    }
}

@MainActor
final class AppUpdateController: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = AppUpdateController()

    @Published private(set) var canCheckForUpdates = false

    private var updaterController: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []
    private var isSyncingFromUpdater = false

    private override init() {
        super.init()
    }

    /// 供 UI 绑定的懒加载 Store（自动桥接 Sparkle）。
    lazy var uiStore: AppUpdateStore = {
        let version = AppUpdateConfiguration.formattedAppVersion(infoDictionary: Bundle.main.infoDictionary)
        let store = AppUpdateStore(
            currentVersion: version,
            canCheckForUpdates: canCheckForUpdates,
            automaticallyChecksForUpdates: updaterController?.updater.automaticallyChecksForUpdates ?? true,
            onCheckForUpdates: { [weak self] in
                Task { @MainActor in
                    self?.checkForUpdates()
                }
            },
            onAutomaticChecksChange: { [weak self] enabled in
                Task { @MainActor in
                    guard let self, !self.isSyncingFromUpdater else { return }
                    self.updaterController?.updater.automaticallyChecksForUpdates = enabled
                }
            }
        )
        return store
    }()

    func startIfConfigured() {
        guard updaterController == nil else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard let config = AppUpdateConfiguration.resolve(infoDictionary: Bundle.main.infoDictionary) else {
            print("[*] Sparkle updater skipped: SUFeedURL or SUPublicEDKey not configured")
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        updaterController = controller

        let updater = controller.updater
        isSyncingFromUpdater = true
        canCheckForUpdates = updater.canCheckForUpdates
        uiStore.canCheckForUpdates = updater.canCheckForUpdates
        uiStore.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        isSyncingFromUpdater = false

        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canCheck in
                guard let self else { return }
                self.canCheckForUpdates = canCheck
                self.uiStore.canCheckForUpdates = canCheck
            }
            .store(in: &cancellables)

        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] autoChecks in
                guard let self else { return }
                self.isSyncingFromUpdater = true
                self.uiStore.automaticallyChecksForUpdates = autoChecks
                self.isSyncingFromUpdater = false
            }
            .store(in: &cancellables)

        print("[*] Sparkle updater started (feed: \(config.feedURL.absoluteString))")
    }

    func checkForUpdates() {
        guard let updaterController else { return }
        NSApp.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    // MARK: - SPUStandardUserDriverDelegate

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard handleShowingUpdate else { return }
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
