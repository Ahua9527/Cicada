import AVFoundation
import CoreMedia
import Foundation

enum CameraSessionControllerError: Error {
    case unavailableDevice
    case failedToAddOutput
}

struct CameraRecordingPolicy: Equatable {
    /// 单次告警录像最长时长（默认 30 分钟），避免无人值守过夜录满磁盘。
    let maxRecordedDuration: CMTime
    /// 单次告警录像最大体积（默认 512 MB）。
    let maxRecordedFileSize: Int64
    /// 录像目录保留的最大 `.mov` 片段数量（默认 50）。
    let maxRetainedClipCount: Int
    /// 录像目录保留的最大总字节数（默认 2 GB）。
    let maxRetainedTotalBytes: Int64

    static let `default` = CameraRecordingPolicy(
        maxRecordedDuration: CMTime(seconds: 30 * 60, preferredTimescale: 1),
        maxRecordedFileSize: 512 * 1024 * 1024,
        maxRetainedClipCount: 50,
        maxRetainedTotalBytes: 2 * 1024 * 1024 * 1024
    )
}

struct CameraClipPruneReport: Equatable {
    let removedCount: Int
    let removedBytes: Int64
    let remainingCount: Int
    let remainingBytes: Int64
}

final class CameraSessionController: NSObject {
    private typealias RecordingCompletion = (URL, Error?) -> Void

    private struct PendingRecordingStart {
        let deviceID: String?
        let outputURL: URL
        let completion: RecordingCompletion
    }

    let captureSession = AVCaptureSession()
    let recordingPolicy: CameraRecordingPolicy

    private let captureQueue = DispatchQueue(label: "wiki.qaq.Sentry.camera-session")
    private let clipMaintenanceQueue = DispatchQueue(
        label: "wiki.qaq.Sentry.camera-clip-maintenance",
        qos: .utility
    )
    private var videoDeviceInput: AVCaptureDeviceInput?
    private var movieFileOutput: AVCaptureMovieFileOutput?
    private var recordingCompletion: RecordingCompletion?
    private var pendingRecordingStart: PendingRecordingStart?
    private var isStoppingRecording = false
    /// 解决 AVFoundation 异步启动窗口竞态：若在 `startRecording` 调用后、`isRecording` 变为 true 前收到 `stop()`，
    /// 延迟到 `didStartRecordingTo` 回调时立刻停止，避免摄像头指示灯和录屏永不关闭。
    private var pendingStopAfterStart = false

    init(recordingPolicy: CameraRecordingPolicy = .default) {
        self.recordingPolicy = recordingPolicy
        super.init()
    }

    func startPreview(device: AVCaptureDevice?) {
        guard let device else {
            stop()
            return
        }

        enqueueOnCaptureQueue {
            guard self.configureSession(for: device, includeMovieOutput: false) else { return }
            self.startSessionIfNeeded()
        }
    }

    func startRecording(
        deviceID: String?,
        outputURL: URL,
        completion: @escaping (URL, Error?) -> Void
    ) {
        enqueueOnCaptureQueue {
            let start = PendingRecordingStart(deviceID: deviceID, outputURL: outputURL, completion: completion)

            guard self.canStartRecordingImmediately else {
                self.pendingRecordingStart = start
                self.requestRecordingStop(clearPendingStart: false)
                return
            }

            self.startRecordingNow(start)
        }
    }

    func stop() {
        enqueueOnCaptureQueue {
            self.requestRecordingStop(clearPendingStart: true)
        }
    }

    private func configureSession(for device: AVCaptureDevice, includeMovieOutput: Bool) -> Bool {
        captureSession.beginConfiguration()
        defer { captureSession.commitConfiguration() }

        if captureSession.canSetSessionPreset(.medium) {
            captureSession.sessionPreset = .medium
        }

        if videoDeviceInput?.device.uniqueID != device.uniqueID {
            if let videoDeviceInput {
                captureSession.removeInput(videoDeviceInput)
                self.videoDeviceInput = nil
            }

            guard let newInput = try? AVCaptureDeviceInput(device: device),
                  captureSession.canAddInput(newInput)
            else {
                return false
            }

            captureSession.addInput(newInput)
            videoDeviceInput = newInput
        }

        if includeMovieOutput {
            guard ensureMovieFileOutput() else { return false }
        } else if let movieFileOutput {
            captureSession.removeOutput(movieFileOutput)
            self.movieFileOutput = nil
        }

        return true
    }

    func applyRecordingLimits(to output: AVCaptureMovieFileOutput) {
        output.maxRecordedDuration = recordingPolicy.maxRecordedDuration
        output.maxRecordedFileSize = recordingPolicy.maxRecordedFileSize
    }

    private func ensureMovieFileOutput() -> Bool {
        if let existing = movieFileOutput {
            applyRecordingLimits(to: existing)
            return true
        }

        let movieFileOutput = AVCaptureMovieFileOutput()
        applyRecordingLimits(to: movieFileOutput)
        guard captureSession.canAddOutput(movieFileOutput) else {
            return false
        }

        captureSession.addOutput(movieFileOutput)
        self.movieFileOutput = movieFileOutput
        return true
    }

    private func startRecordingNow(_ start: PendingRecordingStart) {
        guard let device = Self.loadDevice(for: start.deviceID) else {
            failRecordingStart(start, error: CameraSessionControllerError.unavailableDevice)
            return
        }

        guard configureSession(for: device, includeMovieOutput: true) else {
            failRecordingStart(start, error: CameraSessionControllerError.failedToAddOutput)
            return
        }

        startSessionIfNeeded()

        guard let movieFileOutput else {
            failRecordingStart(start, error: CameraSessionControllerError.failedToAddOutput)
            return
        }

        scheduleClipPruning(for: start.outputURL, reserveSlotForIncomingClip: true)

        recordingCompletion = start.completion
        pendingStopAfterStart = false
        movieFileOutput.startRecording(to: start.outputURL, recordingDelegate: self)
    }

    private func scheduleClipPruning(for outputURL: URL, reserveSlotForIncomingClip: Bool) {
        let directory = outputURL.deletingLastPathComponent()
        let policy = recordingPolicy
        clipMaintenanceQueue.async {
            _ = Self.pruneClips(
                in: directory,
                policy: policy,
                excluding: [outputURL],
                reserveSlotForIncomingClip: reserveSlotForIncomingClip
            )
        }
    }

    private func requestRecordingStop(clearPendingStart: Bool) {
        if clearPendingStart {
            pendingRecordingStart = nil
        }

        guard let movieFileOutput else {
            clearRecordingState()
            stopSessionIfNeeded()
            return
        }

        guard movieFileOutput.isRecording else {
            if recordingCompletion != nil {
                pendingStopAfterStart = true
                isStoppingRecording = true
                // 同时尝试停止并兜底防止某些异常设备未触发 didStartRecordingTo。
                movieFileOutput.stopRecording()
            } else {
                stopSessionIfIdle()
            }
            return
        }

        guard !isStoppingRecording else { return }
        isStoppingRecording = true
        pendingStopAfterStart = false
        movieFileOutput.stopRecording()
    }

    private func enqueueOnCaptureQueue(_ action: @escaping () -> Void) {
        captureQueue.async(execute: action)
    }

    private func failRecordingStart(_ start: PendingRecordingStart, error: Error) {
        completeOnMain(start.completion, outputURL: start.outputURL, error: error)
    }

    private func completeOnMain(
        _ completion: @escaping (URL, Error?) -> Void,
        outputURL: URL,
        error: Error?
    ) {
        DispatchQueue.main.async {
            completion(outputURL, error)
        }
    }

    private func clearRecordingState() {
        recordingCompletion = nil
        isStoppingRecording = false
        pendingStopAfterStart = false
    }

    private func stopSessionIfIdle() {
        guard recordingCompletion == nil else { return }
        isStoppingRecording = false
        stopSessionIfNeeded()
    }

    private var canStartRecordingImmediately: Bool {
        !isStoppingRecording
            && recordingCompletion == nil
            && movieFileOutput?.isRecording != true
    }

    private func takePendingRecordingStart() -> PendingRecordingStart? {
        let pendingStart = pendingRecordingStart
        pendingRecordingStart = nil
        return pendingStart
    }

    private func handleRecordingFinished(outputFileURL: URL, error: Error?) {
        let completion = recordingCompletion
        clearRecordingState()

        scheduleClipPruning(for: outputFileURL, reserveSlotForIncomingClip: false)

        if let pendingStart = takePendingRecordingStart() {
            startRecordingNow(pendingStart)
        } else {
            stopSessionIfNeeded()
        }

        if let completion {
            completeOnMain(completion, outputURL: outputFileURL, error: error)
        }
    }

    private func startSessionIfNeeded() {
        guard !captureSession.isRunning else { return }
        captureSession.startRunning()
    }

    private func stopSessionIfNeeded() {
        guard captureSession.isRunning else { return }
        captureSession.stopRunning()
    }

    static func resolveDevice<Device>(
        for deviceID: String?,
        lookupByUniqueID: (String) -> Device?,
        defaultFrontCamera: () -> Device?,
        fallbackDiscovery: () -> Device?
    ) -> Device? {
        if let deviceID, !deviceID.isEmpty, let direct = lookupByUniqueID(deviceID) {
            return direct
        }
        if let front = defaultFrontCamera() {
            return front
        }
        return fallbackDiscovery()
    }

    static func loadDevice(for deviceID: String?) -> AVCaptureDevice? {
        resolveDevice(
            for: deviceID,
            lookupByUniqueID: { id in
                guard let device = AVCaptureDevice(uniqueID: id),
                      device.hasMediaType(.video),
                      device.isConnected
                else {
                    return nil
                }
                return device
            },
            defaultFrontCamera: {
                AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            },
            fallbackDiscovery: {
                let deviceTypes: [AVCaptureDevice.DeviceType]
                if #available(macOS 14.0, *) {
                    deviceTypes = [.builtInWideAngleCamera, .external]
                } else {
                    deviceTypes = [.builtInWideAngleCamera, .externalUnknown]
                }
                return AVCaptureDevice.DiscoverySession(
                    deviceTypes: deviceTypes,
                    mediaType: .video,
                    position: .unspecified
                ).devices.first
            }
        )
    }

    @discardableResult
    static func pruneClips(
        in directory: URL,
        policy: CameraRecordingPolicy = .default,
        excluding excludedURLs: Set<URL> = [],
        reserveSlotForIncomingClip: Bool = false,
        fileManager: FileManager = .default
    ) -> CameraClipPruneReport {
        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
        ]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        ) else {
            return CameraClipPruneReport(removedCount: 0, removedBytes: 0, remainingCount: 0, remainingBytes: 0)
        }

        let excludedPaths = Set(excludedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })

        struct ClipEntry {
            let url: URL
            let size: Int64
            let sortDate: Date
        }

        var prunable: [ClipEntry] = []
        prunable.reserveCapacity(urls.count)
        var protectedCount = 0
        var protectedBytes: Int64 = 0
        var prunableBytes: Int64 = 0

        let keySet = Set(resourceKeys)
        for url in urls where url.pathExtension.lowercased() == "mov" {
            guard let values = try? url.resourceValues(forKeys: keySet),
                  values.isRegularFile == true
            else {
                continue
            }

            let fileSize = Int64(max(0, values.fileSize ?? 0))
            let normalizedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
            if excludedPaths.contains(normalizedPath) {
                protectedCount += 1
                protectedBytes += fileSize
                continue
            }

            let sortDate = values.contentModificationDate ?? values.creationDate ?? .distantPast
            prunable.append(ClipEntry(url: url, size: fileSize, sortDate: sortDate))
            prunableBytes += fileSize
        }

        prunable.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate < rhs.sortDate
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }

        let baseMaxCount = max(0, policy.maxRetainedClipCount)
        let effectiveMaxCount = reserveSlotForIncomingClip && protectedCount == 0
            ? max(0, baseMaxCount - 1)
            : baseMaxCount
        let effectiveMaxBytes = max(0, policy.maxRetainedTotalBytes)

        var remainingCount = protectedCount + prunable.count
        var remainingBytes = protectedBytes + prunableBytes
        var removedCount = 0
        var removedBytes: Int64 = 0

        for entry in prunable {
            if remainingCount <= effectiveMaxCount && remainingBytes <= effectiveMaxBytes {
                break
            }
            do {
                try fileManager.removeItem(at: entry.url)
                remainingCount -= 1
                remainingBytes -= entry.size
                removedCount += 1
                removedBytes += entry.size
            } catch {
                // 若文件已被并发清理或暂不可删，跳过继续处理其余旧片段，保持统计准确。
                continue
            }
        }

        return CameraClipPruneReport(
            removedCount: removedCount,
            removedBytes: removedBytes,
            remainingCount: remainingCount,
            remainingBytes: remainingBytes
        )
    }

    deinit {
        let captureSession = captureSession
        let movieFileOutput = movieFileOutput
        enqueueOnCaptureQueue {
            if movieFileOutput?.isRecording == true {
                movieFileOutput?.stopRecording()
            }
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }
}

extension CameraSessionController: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo _: URL,
        from _: [AVCaptureConnection]
    ) {
        enqueueOnCaptureQueue {
            guard self.pendingStopAfterStart else { return }
            self.pendingStopAfterStart = false
            self.isStoppingRecording = true
            output.stopRecording()
        }
    }

    func fileOutput(
        _: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from _: [AVCaptureConnection],
        error: Error?
    ) {
        enqueueOnCaptureQueue {
            self.handleRecordingFinished(outputFileURL: outputFileURL, error: error)
        }
    }
}
