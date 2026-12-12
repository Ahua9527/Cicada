import CicadaUI
import Foundation
import SwiftUI
import XCTest

@MainActor
final class CicadaUIPublicAPITests: XCTestCase {
    func testHostFacingAPICanBeUsedWithoutTestableImport() async {
        let alarmDelegate = HostAlarmDelegate()
        let appModel = AppModel()
        appModel.alarm.delegate = alarmDelegate
        appModel.alarm.activate(reason: "test alarm")

        XCTAssertTrue(appModel.alarm.isActive)
        XCTAssertEqual(appModel.alarm.reason, "test alarm")

        let startPolling: () -> Void = appModel.startPolling
        let stopPolling: () -> Void = appModel.stopPolling
        _ = startPolling
        _ = stopPolling

        _ = AlarmOverlayContent(reason: appModel.alarm.reason) {}

        var recordedLanguages: [String] = []
        let languageStore = InterfaceLanguageStore(interfaceLanguage: "auto") { newValue in
            recordedLanguages.append(newValue)
        }
        languageStore.interfaceLanguage = "zh-Hans"
        languageStore.interfaceLanguage = "en"
        XCTAssertEqual(recordedLanguages, ["zh-Hans", "en"])
        _ = EmptyView()
            .environment(\.interfaceLanguageStore, languageStore)
        XCTAssertEqual(SettingsTab.allCases, [.connection, .protection, .alerts, .recording])

        let requestCameraPermission: (() async -> CameraAuthorizationStatus)? = { .authorized }
        _ = EmptyView()
            .environment(\.requestCameraPermission, requestCameraPermission)

        await appModel.alarm.stop()

        XCTAssertFalse(appModel.alarm.isActive)
        XCTAssertEqual(appModel.alarm.reason, "")
        XCTAssertEqual(alarmDelegate.stopCallCount, 1)
    }
}

@MainActor
private final class HostAlarmDelegate: AlarmEngineDelegate {
    private(set) var stopCallCount = 0

    func alarmDidStop() async {
        stopCallCount += 1
    }
}
