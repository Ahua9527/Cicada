import CoreGraphics
import Foundation

/// 守护、幕帘和手机状态共用当前登录会话的锁屏信号。读不到会话时不能推断为已解锁。
public enum MacSession {
    public static var isScreenLocked: Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        if session[kCGSessionOnConsoleKey as String] as? Bool == false { return true }
        if let locked = session["CGSSessionScreenIsLocked"] as? Bool { return locked }
        // 解锁后 macOS 通常会移除锁屏字段。
        return (session[kCGSessionLoginDoneKey as String] as? Bool).map { !$0 }
    }
}
