import Darwin
import Foundation

/// 进程级静态主机名缓存，避免在每次 SwiftUI View `init` / `body` 中反复触发 `Host.current().localizedName`（SCDynamicStore 查询）。
enum LocalHostInfo {
    static let localizedName: String? = Host.current().localizedName
    static let displayName: String = localizedName ?? "Mac"
}

/// 轻量 `stat(2)` 文件签名，用于按 `(st_dev, st_ino, st_size, st_mtimespec)` 跳过未变化配置文件的磁盘读取与 JSON 解码。
struct FileStatSignature: Equatable, Sendable {
    let dev: dev_t
    let ino: ino_t
    let size: off_t
    let mtimeSec: Int
    let mtimeNsec: Int

    static func read(atPath path: String) -> FileStatSignature? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStatSignature(
            dev: st.st_dev,
            ino: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }
}

/// 在保持既有公开非 `@Sendable` 闭包签名兼容的前提下，将线程安全闭包桥接到后台 `Task.detached`。
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// 相机热插拔通知常量（避免 `CicadaUI` 直接引入 `AVFoundation` 依赖）。
enum CameraDeviceNotifications {
    static let wasConnected = Notification.Name("AVCaptureDeviceWasConnectedNotification")
    static let wasDisconnected = Notification.Name("AVCaptureDeviceWasDisconnectedNotification")
}
