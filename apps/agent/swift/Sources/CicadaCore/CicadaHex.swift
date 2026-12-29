import Foundation

/// 零 Objective-C 桥接的十六进制编码助手，供指纹与摘要热路径复用。
public enum CicadaHex {
    private static let lowerTable: [UInt8] = Array("0123456789abcdef".utf8)

    public static func encode(_ data: Data) -> String {
        data.withUnsafeBytes { raw in
            encodeBuffer(raw.bindMemory(to: UInt8.self))
        }
    }

    public static func encode<C: ContiguousBytes>(_ bytes: C) -> String {
        bytes.withUnsafeBytes { raw in
            encodeBuffer(raw.bindMemory(to: UInt8.self))
        }
    }

    private static func encodeBuffer(_ buf: UnsafeBufferPointer<UInt8>) -> String {
        let count = buf.count
        guard count > 0, let base = buf.baseAddress else { return "" }
        return String(unsafeUninitializedCapacity: count * 2) { out in
            var outIdx = 0
            for i in 0 ..< count {
                let byte = Int(base[i])
                out[outIdx] = lowerTable[byte >> 4]
                out[outIdx + 1] = lowerTable[byte & 0x0F]
                outIdx += 2
            }
            return count * 2
        }
    }
}
