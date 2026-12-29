import AppKit
import Foundation

enum Language: String, CaseIterable, Identifiable, Codable {
    case system = "Follow System"
    case simplifiedChinese = "Simplified Chinese"
    case english = "English"

    var id: String { rawValue }

    var localized: String {
        NSLocalizedString(rawValue, comment: "")
    }

    var interfaceTag: String {
        switch self {
        case .system: "auto"
        case .simplifiedChinese: "zh-Hans"
        case .english: "en"
        }
    }

    init?(interfaceTag: String) {
        switch interfaceTag {
        case "auto": self = .system
        case "zh-Hans": self = .simplifiedChinese
        case "en": self = .english
        default: return nil
        }
    }

    func apply() {
        let languageCode: String?
        switch self {
        case .system:
            languageCode = nil
        case .simplifiedChinese:
            languageCode = "zh-Hans"
        case .english:
            languageCode = "en"
        }

        Bundle.setAppLanguage(languageCode)

        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            presentRestartAlert(
                message: NSLocalizedString(
                    "The language has been changed. The app will restart for the changes to take effect.",
                    comment: ""
                ),
                onConfirmRestart: restartApplication
            )
        }
    }
}

protocol KeyValueDataStoring {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

struct UserDefaultsDataStore: KeyValueDataStoring {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    func set(_ data: Data?, forKey key: String) {
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

struct AppLanguageStore {
    static let shared = AppLanguageStore()
    static let storageKey = "selectedLanguage"

    private let storage: any KeyValueDataStoring
    private let key: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        storage: any KeyValueDataStoring = UserDefaultsDataStore(),
        key: String = AppLanguageStore.storageKey
    ) {
        self.storage = storage
        self.key = key
    }

    var currentLanguage: Language {
        guard let data = storage.data(forKey: key),
              let decoded = try? decoder.decode(Language.self, from: data)
        else {
            return .system
        }
        return decoded
    }

    func save(_ language: Language) {
        guard let data = try? encoder.encode(language) else { return }
        storage.set(data, forKey: key)
    }
}

private func presentRestartAlert(message: String, onConfirmRestart: () -> Void) {
    let alert = NSAlert()
    alert.messageText = NSLocalizedString("Need Restart", comment: "")
    alert.alertStyle = .informational
    alert.informativeText = message
    alert.addButton(withTitle: NSLocalizedString("Restart Now", comment: ""))
    alert.addButton(withTitle: NSLocalizedString("Later", comment: ""))
    if alert.runModal() == .alertFirstButtonReturn {
        onConfirmRestart()
    }
}

private func restartApplication() {
    let bundlePath = Bundle.main.bundlePath
    let currentPid = String(getpid())
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    // 轮询等待旧进程完全退出并释放单实例锁后再拉起新实例，避免固定 sleep 0.6 与 IPC 优雅关闭竞态导致新进程自退。
    if bundlePath.hasSuffix(".app") {
        helper.arguments = [
            "-c",
            "pid=$1; app=$2; i=0; while kill -0 \"$pid\" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; /usr/bin/open -n \"$app\"",
            "_",
            currentPid,
            bundlePath,
        ]
    } else if let execPath = Bundle.main.executablePath {
        helper.arguments = [
            "-c",
            "pid=$1; bin=$2; i=0; while kill -0 \"$pid\" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; \"$bin\" >/dev/null 2>&1 &",
            "_",
            currentPid,
            execPath,
        ]
    } else {
        NSApp.terminate(nil)
        return
    }
    try? helper.run()
    NSApp.terminate(nil)
}

/// 线程安全地缓存当前语言对应的 `.lproj` Bundle，仅在 `setAppLanguage` 切换语言时失效，
/// 避免每次 `NSLocalizedString` / `String(localized:)` 重复读取 UserDefaults 并做磁盘 path + Bundle(path:) 查找。
final class LanguageBundleResolver: @unchecked Sendable {
    static let shared = LanguageBundleResolver()

    private let lock = NSLock()
    private var isResolved = false
    private var cachedBundle: Bundle?
    private var generation: UInt64 = 0
    private var resolveCount = 0

    var resolveCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return resolveCount
    }

    func resolvedBundle(
        for hostBundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> Bundle? {
        lock.lock()
        if isResolved {
            let bundle = cachedBundle
            lock.unlock()
            return bundle
        }
        let startGeneration = generation
        lock.unlock()

        let resolved = Self.resolveUncached(in: hostBundle, defaults: defaults)

        lock.lock()
        resolveCount += 1
        if generation == startGeneration {
            cachedBundle = resolved
            isResolved = true
        }
        let result = isResolved ? cachedBundle : resolved
        lock.unlock()
        return result
    }

    func setLanguage(_ language: String?, defaults: UserDefaults = .standard) {
        lock.lock()
        if let language {
            defaults.set([language], forKey: "AppleLanguages")
        } else {
            defaults.removeObject(forKey: "AppleLanguages")
        }
        cachedBundle = nil
        isResolved = false
        generation &+= 1
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        cachedBundle = nil
        isResolved = false
        generation &+= 1
        lock.unlock()
    }

    private static func resolveUncached(in hostBundle: Bundle, defaults: UserDefaults) -> Bundle? {
        guard let languages = defaults.array(forKey: "AppleLanguages") as? [String],
              let languageCode = languages.first,
              let bundlePath = hostBundle.path(forResource: languageCode, ofType: "lproj"),
              let bundle = Bundle(path: bundlePath)
        else {
            return nil
        }
        return bundle
    }
}

extension Bundle {
    private static var onLanguageDispatchOnce: () -> Void = {
        object_setClass(Bundle.main, PrivateBundle.self)
    }

    static func setAppLanguage(_ language: String?) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            onLanguageDispatchOnce()
        }

        LanguageBundleResolver.shared.setLanguage(language, defaults: .standard)
        UserDefaults.standard.synchronize()
    }
}

final class PrivateBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        guard let bundle = LanguageBundleResolver.shared.resolvedBundle(for: self) else {
            return super.localizedString(forKey: key, value: value, table: tableName)
        }
        return bundle.localizedString(forKey: key, value: value, table: tableName)
    }
}
