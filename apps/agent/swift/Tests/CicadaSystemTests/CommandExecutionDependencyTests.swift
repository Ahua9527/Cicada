import Foundation
import XCTest

final class CommandExecutionDependencyTests: XCTestCase {
    func testCommandExecutionOnlyAllowsFixedDisplaySleepTool() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let roots = [
            packageRoot.appendingPathComponent("Sources/CicadaSystem"),
            packageRoot.appendingPathComponent("Tests/CicadaSystemTests"),
        ]
        let forbidden = [
            "blue" + "util",
            "CG" + "Session",
            "osa" + "script",
            "pm" + "set",
            "/usr/bin/" + "caffeinate",
            "kill" + "all",
            "pb" + "paste",
            "pb" + "copy",
            "commandExists(",
            "isProcessRunning(",
        ]
        let displayController = packageRoot.appendingPathComponent("Sources/CicadaSystem/NativeDisplayController.swift")
            .resolvingSymlinksInPath()
        let displaySleep = #"ProcessRunner().run("/usr/bin/pmset", args: ["displaysleepnow"])"#
        var violations: [String] = []

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                if file.lastPathComponent == "CommandExecutionDependencyTests.swift" {
                    continue
                }
                var text = try String(contentsOf: file, encoding: .utf8)
                // 只允许显示器控制器中这一处固定的熄屏调用。
                if let range = text.range(of: displaySleep), file.resolvingSymlinksInPath() == displayController {
                    text.removeSubrange(range)
                }
                for token in forbidden where text.contains(token) {
                    violations.append("\(file.lastPathComponent): \(token)")
                }
            }
        }

        XCTAssertEqual(violations, [], violations.joined(separator: "\n"))
    }
}
