import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// 菜单栏 44pt 硬件机身缩略图静态缓存。
///
/// 原始透视 PNG 资源为 `1152×864` / `1024×1024`（完整解码约 3.8–4.0 MB RGBA），
/// 菜单栏弹窗仅显示 `44×44pt`（`@2x` Retina 为 `88×88px`）。
/// 按目标像素尺寸一次性下采样并缓存，将解码内存从 ~4.0 MB 降至 ~0.03 MB（64x–170x 降幅），
/// 并避免每次打开弹窗重复解码大图。
public final class HardwareCutoutThumbnailCache: @unchecked Sendable {
    public static let shared = HardwareCutoutThumbnailCache()
    public static let defaultMenuBarMaxPixelDimension: Int = 88

    private struct CacheKey: Hashable {
        let bundleIdentifierOrPath: String
        let assetName: String
        let maxPixelDimension: Int
    }

    private let lock = NSLock()
    private var entries: [CacheKey: NSImage] = [:]

    public init() {}

    /// 获取已缓存的缩略图；首次调用时下采样为 `maxPixelDimension` 以内并立即释放原始大图。
    public func thumbnail(
        for assetName: String,
        bundle: Bundle = CicadaUIAssetBundle.bundle,
        maxPixelDimension: Int = HardwareCutoutThumbnailCache.defaultMenuBarMaxPixelDimension
    ) -> NSImage? {
        let targetMax = max(16, maxPixelDimension)
        let key = CacheKey(
            bundleIdentifierOrPath: bundle.bundlePath,
            assetName: assetName,
            maxPixelDimension: targetMax
        )

        lock.lock()
        if let cached = entries[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let rendered = Self.makeThumbnail(
            assetName: assetName,
            bundle: bundle,
            maxPixelDimension: targetMax
        ) else {
            return nil
        }

        lock.lock()
        entries[key] = rendered
        lock.unlock()
        return rendered
    }

    public func clear() {
        lock.withLock {
            entries.removeAll(keepingCapacity: false)
        }
    }

    internal var cachedEntryCount: Int {
        lock.withLock { entries.count }
    }

    private static func makeThumbnail(
        assetName: String,
        bundle: Bundle,
        maxPixelDimension: Int
    ) -> NSImage? {
        autoreleasepool {
            // 优先走 CGImageSourceCreateThumbnailAtIndex（原始文件资源可跳过完整大图解码）。
            if let url = bundle.urlForImageResource(NSImage.Name(assetName)),
               let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    return NSImage(
                        cgImage: thumbCG,
                        size: NSSize(width: CGFloat(thumbCG.width) / 2.0, height: CGFloat(thumbCG.height) / 2.0)
                    )
                }
            }

            // SPM 编译为 Assets.car 时，在 autoreleasepool 内取出一次 CGImage 并立即下采样为小位图。
            guard let sourceImage = bundle.image(forResource: NSImage.Name(assetName)),
                  let sourceCG = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                return nil
            }

            let srcW = sourceCG.width
            let srcH = sourceCG.height
            guard srcW > 0, srcH > 0 else { return nil }

            let longest = max(srcW, srcH)
            let scale = min(1.0, Double(maxPixelDimension) / Double(longest))
            let targetW = max(1, Int((Double(srcW) * scale).rounded()))
            let targetH = max(1, Int((Double(srcH) * scale).rounded()))

            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            ctx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

            guard let thumbCG = ctx.makeImage() else { return nil }
            return NSImage(
                cgImage: thumbCG,
                size: NSSize(width: CGFloat(targetW) / 2.0, height: CGFloat(targetH) / 2.0)
            )
        }
    }
}
