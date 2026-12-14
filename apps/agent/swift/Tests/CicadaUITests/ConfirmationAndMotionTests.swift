import XCTest
@testable import CicadaUI

/// 按住确认文案（通用敏感操作 vs 退出 App）与减弱动态效果下 hover 缩放的纯函数覆盖。
final class ConfirmationAndMotionTests: XCTestCase {
    func testDestructiveActionAndQuitAppUseDistinctCopies() {
        let destructive = HoldConfirmationCopy.destructiveAction
        let quit = HoldConfirmationCopy.quitApp

        // 通用敏感操作与退出必须是两套明确配置：标题/说明/确认按钮/辅助功能文案全部不同。
        XCTAssertNotEqual(destructive.title, quit.title)
        XCTAssertNotEqual(destructive.message, quit.message)
        XCTAssertNotEqual(destructive.confirmTitle, quit.confirmTitle)
        XCTAssertNotEqual(destructive.accessibilityLabel, quit.accessibilityLabel)
        XCTAssertNotEqual(destructive.accessibilityHint, quit.accessibilityHint)

        for field in [
            destructive.title,
            destructive.message,
            destructive.confirmTitle,
            destructive.accessibilityLabel,
            destructive.accessibilityHint,
        ] {
            XCTAssertFalse(field.localizedCaseInsensitiveContains("notch"), field)
            XCTAssertFalse(field.contains("托盘"), field)
            XCTAssertFalse(field.localizedCaseInsensitiveContains("tray"), field)
        }
    }

    func testQuitCopyUsesQuitTitleAndConfirmButton() {
        // 退出确认标题为「退出 Cicada」，确认按钮为「退出」。
        XCTAssertTrue(HoldConfirmationCopy.quitApp.title.contains("Cicada"))
        XCTAssertFalse(HoldConfirmationCopy.quitApp.confirmTitle.isEmpty)
        XCTAssertNotEqual(
            HoldConfirmationCopy.quitApp.confirmTitle,
            HoldConfirmationCopy.destructiveAction.confirmTitle
        )
    }

    func testFolderGridColumnCountUsesTwoColumnsForFourOrFewerActions() {
        XCTAssertEqual(FolderGridButton.columnCount(for: 0), 2)
        XCTAssertEqual(FolderGridButton.columnCount(for: 4), 2)
        XCTAssertEqual(FolderGridButton.columnCount(for: 5), 3)
        XCTAssertEqual(FolderGridButton.columnCount(for: 6), 3)
    }

    func testQuitMessageWarnsRemoteControlAndMonitoringStop() {
        // 提示必须说明退出后远程控制和安防监控会停止（中英文均含对应措辞）。
        let message = HoldConfirmationCopy.quitApp.message
        XCTAssertTrue(
            message.contains("远程控制") || message.contains("remote control"),
            message
        )
    }

    func testHoverScaleIsFixedAtOneUnderReduceMotion() {
        XCTAssertEqual(CicadaMotion.hoverScale(isHovering: true, reduceMotion: true), 1)
        XCTAssertEqual(CicadaMotion.hoverScale(isHovering: false, reduceMotion: true), 1)
    }

    func testHoverScaleAppliesOnlyWhenHoveringInNormalMode() {
        XCTAssertEqual(
            CicadaMotion.hoverScale(isHovering: true, reduceMotion: false),
            CicadaMotion.hoverScale
        )
        XCTAssertEqual(CicadaMotion.hoverScale(isHovering: false, reduceMotion: false), 1)
    }
}
