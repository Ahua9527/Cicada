import AppKit
import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import XCTest
@testable import Sentry

final class SentryPerformanceTests: XCTestCase {
    // MARK: - 1. SentryView / AlarmSunsetBackdrop

    func testAlarmBackdropMotionPolicyOnlyAnimatesWhenVisibleAwakeAndMotionAllowed() {
        XCTAssertTrue(
            AlarmBackdropMotionPolicy.shouldAnimate(
                isVisible: true,
                isScreenAsleep: false,
                reduceMotion: false
            )
        )
        XCTAssertFalse(
            AlarmBackdropMotionPolicy.shouldAnimate(
                isVisible: false,
                isScreenAsleep: false,
                reduceMotion: false
            )
        )
        XCTAssertFalse(
            AlarmBackdropMotionPolicy.shouldAnimate(
                isVisible: true,
                isScreenAsleep: true,
                reduceMotion: false
            )
        )
        XCTAssertFalse(
            AlarmBackdropMotionPolicy.shouldAnimate(
                isVisible: true,
                isScreenAsleep: false,
                reduceMotion: true
            )
        )
        XCTAssertFalse(
            AlarmBackdropMotionPolicy.shouldAnimate(
                isVisible: false,
                isScreenAsleep: true,
                reduceMotion: true
            )
        )
    }

    @MainActor
    func testAlarmBackdropSleepObserverTracksSleepAndWakeNotifications() {
        let center = NotificationCenter()
        let observer = AlarmBackdropSleepObserver(notificationCenter: center)

        XCTAssertFalse(observer.isScreenAsleep)

        for _ in 0 ..< 10 {
            center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            XCTAssertTrue(observer.isScreenAsleep)

            center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            XCTAssertFalse(observer.isScreenAsleep)
        }
    }

    @MainActor
    func testSentryViewAlarmingTransitionsWithoutColorfulXKeepExactFrame() throws {
        let sentry = Sentry(
            configuration: .init(),
            onAlarmingActivaty: { _ in },
            shouldStartRuntimeLoop: false
        )
        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = SentryOverlayWindow(frame: frame, sentry: sentry)
        defer { window.close() }

        let host = try XCTUnwrap(window.contentView as? NSHostingView<SentryView>)
        for index in 0 ..< 10 {
            sentry.isAlrming = (index % 2 == 0)
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            XCTAssertEqual(window.frame, frame)
            XCTAssertEqual(host.frame.size, frame.size)
        }
    }

    // MARK: - 2. MenuBarStatusItemController NSHostingController Reuse

    @MainActor
    func testMenuBarPopoverReusesSingleHostingControllerAcross50CyclesWithZeroClosedRedraws() {
        let model = PopoverTestModel()
        let evalCounter = PopoverEvalCounter()
        var factoryCalls = 0

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false

        let controller = MenuBarStatusItemController(popover: popover) { hostState in
            factoryCalls += 1
            let rootView = MenuBarPopoverHostView(state: hostState) {
                PopoverTestContentView(model: model, counter: evalCounter)
            }
            let hosting = NSHostingController(rootView: rootView)
            hosting.sizingOptions = [.preferredContentSize]
            return hosting
        }

        let firstHosting = controller.preparePopoverForPresentation()
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertTrue(controller.popoverHostState.isVisible)
        XCTAssertTrue(popover.contentViewController === firstHosting)
        let compactHeight = popover.contentSize.height
        XCTAssertGreaterThan(compactHeight, 50)

        for _ in 0 ..< 50 {
            controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
            XCTAssertFalse(controller.popoverHostState.isVisible)
            XCTAssertTrue(popover.contentViewController === firstHosting)

            let nextHosting = controller.preparePopoverForPresentation()
            XCTAssertTrue(nextHosting === firstHosting)
            XCTAssertTrue(controller.popoverHostState.isVisible)
        }

        XCTAssertEqual(factoryCalls, 1)

        // Close popover and verify mutating observed models triggers zero SwiftUI body evaluations.
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        let countAfterClose = evalCounter.count

        for tick in 1 ... 100 {
            model.tick = tick
        }
        model.expanded = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        XCTAssertEqual(evalCounter.count, countAfterClose, "Closed popover must not redraw on background model ticks")

        // Reopen and verify content remounts with updated expanded height.
        _ = controller.preparePopoverForPresentation()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertGreaterThan(evalCounter.count, countAfterClose)
        XCTAssertGreaterThan(popover.contentSize.height, compactHeight + 40)
    }

    @MainActor
    func testDefaultMenuBarControllerReusesHostingControllerAndSizesDropdown() {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        let controller = MenuBarStatusItemController(popover: popover)

        let first = controller.preparePopoverForPresentation()
        XCTAssertEqual(popover.contentSize.width, 280, accuracy: 2.0)
        XCTAssertGreaterThan(popover.contentSize.height, 200)

        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        XCTAssertFalse(controller.popoverHostState.isVisible)
        XCTAssertTrue(popover.contentViewController === first)

        let second = controller.preparePopoverForPresentation()
        XCTAssertTrue(first === second)
        XCTAssertEqual(popover.contentSize.width, 280, accuracy: 2.0)
        XCTAssertGreaterThan(popover.contentSize.height, 200)
    }

    // MARK: - 3. Security Non-Blocking Signature Validation

    func testSecurityValidateAppSignatureFailsFastWithoutRunningDeepValidation() {
        let queue = DispatchQueue(label: "com.cicada.tests.security.fail-fast")
        var deepCalled = false
        var failureCalled = false

        let result = Security.validateAppSignature(
            fastValidator: { false },
            deepValidator: {
                deepCalled = true
                return true
            },
            backgroundQueue: queue,
            onDeepValidationFailure: {
                failureCalled = true
            }
        )

        queue.sync {}
        XCTAssertFalse(result)
        XCTAssertFalse(deepCalled)
        XCTAssertFalse(failureCalled)
    }

    func testSecurityValidateAppSignatureReturnsImmediatelyAndRunsDeepCheckAsync() {
        let queue = DispatchQueue(label: "com.cicada.tests.security.async-pass")
        let deepStarted = expectation(description: "deep validation started off-main")
        let deepFinished = expectation(description: "deep validation finished")
        let gate = DispatchSemaphore(value: 0)
        var failureCalled = false
        var ranOffMainThread = false

        let result = Security.validateAppSignature(
            fastValidator: { true },
            deepValidator: {
                ranOffMainThread = !Thread.isMainThread
                deepStarted.fulfill()
                gate.wait()
                deepFinished.fulfill()
                return true
            },
            backgroundQueue: queue,
            onDeepValidationFailure: {
                failureCalled = true
            }
        )

        // Must return immediately BEFORE the blocked deep validator completes.
        XCTAssertTrue(result)
        wait(for: [deepStarted], timeout: 2.0)
        gate.signal()
        wait(for: [deepFinished], timeout: 2.0)
        queue.sync {}

        XCTAssertTrue(ranOffMainThread)
        XCTAssertFalse(failureCalled)
    }

    func testSecurityValidateAppSignatureTriggersFailureCallbackWhenDeepCheckFails() {
        let queue = DispatchQueue(label: "com.cicada.tests.security.async-fail")
        let failureTriggered = expectation(description: "deep failure callback triggered")

        let result = Security.validateAppSignature(
            fastValidator: { true },
            deepValidator: { false },
            backgroundQueue: queue,
            onDeepValidationFailure: {
                failureTriggered.fulfill()
            }
        )

        XCTAssertTrue(result)
        wait(for: [failureTriggered], timeout: 2.0)
    }

    func testSecurityStaticValidationRejectsUnsignedFileCleanly() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-sec-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dummyFile = tempDir.appendingPathComponent("unsigned-binary")
        try Data("not-a-signed-macho".utf8).write(to: dummyFile)

        XCTAssertFalse(Security.validateStaticBundleSignature(at: dummyFile))
    }

    // MARK: - 4. CameraSessionController O(1) Lookup & Bounded Recording Safety

    func testCameraRecordingPolicyAppliesDefaultAndCustomCapsToMovieOutput() {
        let defaultController = CameraSessionController()
        let defaultOutput = AVCaptureMovieFileOutput()
        defaultController.applyRecordingLimits(to: defaultOutput)

        XCTAssertEqual(defaultOutput.maxRecordedDuration, CMTime(seconds: 30 * 60, preferredTimescale: 1))
        XCTAssertEqual(defaultOutput.maxRecordedFileSize, 512 * 1024 * 1024)

        let customPolicy = CameraRecordingPolicy(
            maxRecordedDuration: CMTime(seconds: 15, preferredTimescale: 1),
            maxRecordedFileSize: 4 * 1024 * 1024,
            maxRetainedClipCount: 5,
            maxRetainedTotalBytes: 16 * 1024 * 1024
        )
        let customController = CameraSessionController(recordingPolicy: customPolicy)
        let customOutput = AVCaptureMovieFileOutput()
        customController.applyRecordingLimits(to: customOutput)

        XCTAssertEqual(customOutput.maxRecordedDuration, CMTime(seconds: 15, preferredTimescale: 1))
        XCTAssertEqual(customOutput.maxRecordedFileSize, 4 * 1024 * 1024)
    }

    func testCameraDeviceResolutionShortCircuitsWithO1UniqueIDBeforeDiscovery() {
        var uniqueIDCalls = 0
        var frontCalls = 0
        var discoveryCalls = 0

        let direct = CameraSessionController.resolveDevice(
            for: "cam-usb-01",
            lookupByUniqueID: { id in
                uniqueIDCalls += 1
                return id == "cam-usb-01" ? "USB Camera" : nil
            },
            defaultFrontCamera: {
                frontCalls += 1
                return "Built-in Front"
            },
            fallbackDiscovery: {
                discoveryCalls += 1
                return "Fallback Camera"
            }
        )
        XCTAssertEqual(direct, "USB Camera")
        XCTAssertEqual(uniqueIDCalls, 1)
        XCTAssertEqual(frontCalls, 0)
        XCTAssertEqual(discoveryCalls, 0)

        // Missing preferred ID falls back to default front camera without running DiscoverySession.
        let front = CameraSessionController.resolveDevice(
            for: "disconnected-cam",
            lookupByUniqueID: { _ in nil },
            defaultFrontCamera: {
                frontCalls += 1
                return "Built-in Front"
            },
            fallbackDiscovery: {
                discoveryCalls += 1
                return "Fallback Camera"
            }
        )
        XCTAssertEqual(front, "Built-in Front")
        XCTAssertEqual(frontCalls, 1)
        XCTAssertEqual(discoveryCalls, 0)

        // Only when both preferred ID and built-in front camera are absent do we invoke DiscoverySession.
        let fallback = CameraSessionController.resolveDevice(
            for: nil,
            lookupByUniqueID: { _ in nil },
            defaultFrontCamera: { nil },
            fallbackDiscovery: {
                discoveryCalls += 1
                return "Fallback Camera"
            }
        )
        XCTAssertEqual(fallback, "Fallback Camera")
        XCTAssertEqual(discoveryCalls, 1)
    }

    func testClipPruningEnforcesCountAndByteCapsAcross500SyntheticFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-clip-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileSize = 8 * 1024 // 8 KB per synthetic clip -> 500 clips = 4 MB
        let payload = Data(repeating: 0x5A, count: fileSize)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0 ..< 500 {
            let clipURL = dir.appendingPathComponent(String(format: "Sentry_%04d.mov", index))
            try payload.write(to: clipURL)
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(index))],
                ofItemAtPath: clipURL.path
            )
        }

        // Non-.mov file and directory ending in .mov must never be touched.
        let noteURL = dir.appendingPathComponent("keep-notes.txt")
        try Data("keep".utf8).write(to: noteURL)
        let dirNamedMov = dir.appendingPathComponent("subdir.mov", isDirectory: true)
        try FileManager.default.createDirectory(at: dirNamedMov, withIntermediateDirectories: true)

        // Protect an older active clip (index 10) to verify excluded files are never removed.
        let protectedURL = dir.appendingPathComponent("Sentry_0010.mov")

        let policy = CameraRecordingPolicy(
            maxRecordedDuration: CMTime(seconds: 60, preferredTimescale: 1),
            maxRecordedFileSize: 1024 * 1024,
            maxRetainedClipCount: 50,
            maxRetainedTotalBytes: Int64(32 * fileSize) // 256 KB cap -> 32 clips total (1 protected + 31 newest)
        )

        let report = CameraSessionController.pruneClips(
            in: dir,
            policy: policy,
            excluding: [protectedURL]
        )

        XCTAssertEqual(report.removedCount, 468)
        XCTAssertEqual(report.removedBytes, Int64(468 * fileSize))
        XCTAssertEqual(report.remainingCount, 32)
        XCTAssertEqual(report.remainingBytes, Int64(32 * fileSize))

        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirNamedMov.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_0000.mov").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_0468.mov").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_0469.mov").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_0499.mov").path))
    }

    func testClipPruningReservesIncomingSlotAndHandlesMissingDirectory() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-missing-\(UUID().uuidString)", isDirectory: true)
        let missingReport = CameraSessionController.pruneClips(in: missingDir)
        XCTAssertEqual(
            missingReport,
            CameraClipPruneReport(removedCount: 0, removedBytes: 0, remainingCount: 0, remainingBytes: 0)
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-slot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0 ..< 5 {
            let clipURL = dir.appendingPathComponent(String(format: "Sentry_%02d.mov", index))
            try Data(repeating: 1, count: 1024).write(to: clipURL)
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(index))],
                ofItemAtPath: clipURL.path
            )
        }

        let incomingURL = dir.appendingPathComponent("Sentry_incoming.mov")
        let policy = CameraRecordingPolicy(
            maxRecordedDuration: CMTime(seconds: 60, preferredTimescale: 1),
            maxRecordedFileSize: 1024 * 1024,
            maxRetainedClipCount: 3,
            maxRetainedTotalBytes: 1024 * 1024
        )
        let report = CameraSessionController.pruneClips(
            in: dir,
            policy: policy,
            excluding: [incomingURL],
            reserveSlotForIncomingClip: true
        )

        XCTAssertEqual(report.removedCount, 3)
        XCTAssertEqual(report.remainingCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_03.mov").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sentry_04.mov").path))
    }
}

@MainActor
private final class PopoverTestModel: ObservableObject {
    @Published var tick = 0
    @Published var expanded = false
}

private final class PopoverEvalCounter {
    var count = 0
}

private struct PopoverTestContentView: View {
    @ObservedObject var model: PopoverTestModel
    let counter: PopoverEvalCounter

    var body: some View {
        let _ = (counter.count += 1)
        return VStack(spacing: 8) {
            Text("Tick \(model.tick)")
                .frame(width: 240, height: 60)
            if model.expanded {
                Text("Expanded Warning Action")
                    .frame(width: 240, height: 60)
            }
        }
        .padding(12)
    }
}
