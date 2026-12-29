import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// 线程安全的二维码图像缓存。
///
/// 使用单一静态 CPU `CIContext`（禁用 Metal GPU 管线编译与中间缓存），并按载荷字符串与尺寸缓存已渲染的 `NSImage`。
/// 只要配对载荷未变化，SwiftUI 任意重绘均直接命中内存缓存（零 `CIContext` 分配、零 CoreImage 渲染、零显存/RSS 增长）。
public final class QRCodeImageCache: @unchecked Sendable {
    public static let shared = QRCodeImageCache()

    private struct CacheKey: Hashable {
        let payload: String
        let scaleTenths: Int
        let widthTenths: Int
        let heightTenths: Int
        let correctionLevel: String
    }

    private static let cpuContext = CIContext(options: [
        .useSoftwareRenderer: true,
        .cacheIntermediates: false,
    ])

    private let lock = NSLock()
    private let maxEntries: Int
    private var lastKey: CacheKey?
    private var lastImage: NSImage?
    private var entries: [CacheKey: NSImage] = [:]
    private var insertionOrder: [CacheKey] = []
    private var hits = 0
    private var misses = 0

    public init(maxEntries: Int = 8) {
        self.maxEntries = max(1, maxEntries)
    }

    /// 返回给定载荷的缓存二维码 `NSImage`；仅在载荷或参数变化时重新生成。
    public func image(
        for payload: String,
        scale: CGFloat = 6,
        size: NSSize = NSSize(width: 128, height: 128),
        correctionLevel: String = "M"
    ) -> NSImage? {
        let key = CacheKey(
            payload: payload,
            scaleTenths: Int((scale * 10).rounded()),
            widthTenths: Int((size.width * 10).rounded()),
            heightTenths: Int((size.height * 10).rounded()),
            correctionLevel: correctionLevel
        )

        lock.lock()
        if lastKey == key, let image = lastImage {
            hits += 1
            lock.unlock()
            return image
        }
        if let cached = entries[key] {
            lastKey = key
            lastImage = cached
            hits += 1
            lock.unlock()
            return cached
        }
        misses += 1
        lock.unlock()

        guard let rendered = Self.renderQRCode(
            payload: payload,
            scale: scale,
            size: size,
            correctionLevel: correctionLevel
        ) else {
            return nil
        }

        lock.lock()
        if entries[key] == nil {
            if insertionOrder.count >= maxEntries, let evicted = insertionOrder.first {
                insertionOrder.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            insertionOrder.append(key)
        }
        entries[key] = rendered
        lastKey = key
        lastImage = rendered
        lock.unlock()
        return rendered
    }

    public func clear() {
        lock.lock()
        lastKey = nil
        lastImage = nil
        entries.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
        hits = 0
        misses = 0
        lock.unlock()
    }

    internal var cacheHitCount: Int {
        lock.withLock { hits }
    }

    internal var cacheMissCount: Int {
        lock.withLock { misses }
    }

    internal var cachedEntryCount: Int {
        lock.withLock { entries.count }
    }

    private static func renderQRCode(
        payload: String,
        scale: CGFloat,
        size: NSSize,
        correctionLevel: String
    ) -> NSImage? {
        autoreleasepool {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(payload.utf8)
            filter.correctionLevel = correctionLevel
            guard let output = filter.outputImage?.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale)
            ),
                let cgImage = cpuContext.createCGImage(output, from: output.extent)
            else {
                return nil
            }
            return NSImage(cgImage: cgImage, size: size)
        }
    }
}
