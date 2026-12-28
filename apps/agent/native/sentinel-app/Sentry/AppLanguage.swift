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
    alert.alertStyle = .critical
    alert.informativeText = message
    alert.addButton(withTitle: NSLocalizedString("Exit", comment: ""))
    alert.addButton(withTitle: NSLocalizedString("Later", comment: ""))
    if alert.runModal() == .alertFirstButtonReturn {
        onConfirmRestart()
    }
}

private func restartApplication() {
    let bundlePath = Bundle.main.bundlePath
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    if bundlePath.hasSuffix(".app") {
        helper.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \"$1\"", "_", bundlePath]
    } else if let execPath = Bundle.main.executablePath {
        helper.arguments = ["-c", "sleep 0.6; \"$1\" >/dev/null 2>&1 &", "_", execPath]
    } else {
        NSApp.terminate(nil)
        return
    }
    try? helper.run()
    NSApp.terminate(nil)
}

private extension Bundle {
    private static var onLanguageDispatchOnce: () -> Void = {
        object_setClass(Bundle.main, PrivateBundle.self)
    }

    static func setAppLanguage(_ language: String?) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            onLanguageDispatchOnce()
        }

        if let language {
            UserDefaults.standard.set([language], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }
}

private final class PrivateBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        guard let languages = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
              let languageCode = languages.first,
              let bundlePath = Bundle.main.path(forResource: languageCode, ofType: "lproj"),
              let bundle = Bundle(path: bundlePath)
        else {
            return super.localizedString(forKey: key, value: value, table: tableName)
        }
        return bundle.localizedString(forKey: key, value: value, table: tableName)
    }
}
