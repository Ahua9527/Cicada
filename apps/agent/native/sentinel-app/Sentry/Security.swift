//
//  Security.swift
//  Axchange
//
//  Created by 秋星桥 on 2024/12/2.
//

import Foundation
import Security

enum Security {
    static let requirementText =
        #"""
        anchor apple generic
        and identifier "com.ahua.cicada"
        and (
            certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */
            or certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */
                and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */
        )
        """#
        .trimmingCharacters(in: .whitespacesAndNewlines)

    private static func secCall<T>(_ exec: (_ input: UnsafeMutablePointer<T?>) -> (OSStatus)) throws -> T {
        let pointer = UnsafeMutablePointer<T?>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        let err = exec(pointer)
        guard err == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(err))
        }
        guard let value = pointer.pointee else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(err))
        }
        return value
    }

    private static let deepValidationQueue = DispatchQueue(
        label: "com.ahua.cicada.security.deep-signature-validation",
        qos: .utility
    )

    /// 快速同步校验当前运行进程的内核动态代码签名与证书需求（~3-5ms，不阻塞冷启动遍历全盘 sealed resources）。
    static func validateDynamicSelfSignature(requirementString: String = requirementText) -> Bool {
        do {
            let req = try secCall { SecRequirementCreateWithString(requirementString as NSString, [], $0) }
            let selfCode = try secCall { SecCodeCopySelf([], $0) }
            let err = SecCodeCheckValidityWithErrors(selfCode, [], req, nil)
            return err == errSecSuccess
        } catch {
            return false
        }
    }

    /// 完整静态校验磁盘上可执行文件与全部 sealed resources（在后台 `.utility` 队列异步执行）。
    static func validateStaticBundleSignature(
        at url: URL? = nil,
        requirementString: String = requirementText
    ) -> Bool {
        do {
            let req = try secCall { SecRequirementCreateWithString(requirementString as NSString, [], $0) }
            let targetURL = url
                ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }
                ?? Bundle.main.bundleURL
            let code = try secCall { SecStaticCodeCreateWithPath(targetURL as NSURL, [], $0) }
            let err = SecStaticCodeCheckValidityWithErrors(code, [], req, nil)
            return err == errSecSuccess
        } catch {
            return false
        }
    }

    @inline(__always)
    static func validateAppSignature() -> Bool {
        validateAppSignature(
            fastValidator: { validateDynamicSelfSignature() },
            deepValidator: { validateStaticBundleSignature() },
            backgroundQueue: deepValidationQueue,
            onDeepValidationFailure: { crashOut() }
        )
    }

    static func validateAppSignature(
        fastValidator: () -> Bool,
        deepValidator: @escaping () -> Bool,
        backgroundQueue: DispatchQueue = deepValidationQueue,
        onDeepValidationFailure: @escaping () -> Void
    ) -> Bool {
        guard fastValidator() else {
            return false
        }

        backgroundQueue.async {
            guard deepValidator() else {
                onDeepValidationFailure()
                return
            }
        }
        return true
    }

    static func removeDebugger() {
        #if !DEBUG
            do {
                typealias ptrace = @convention(c) (_ request: Int, _ pid: Int, _ addr: Int, _ data: Int) -> AnyObject
                let open = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_NOW)
                if let open, let result = dlsym(open, "ptrace") {
                    let target = unsafeBitCast(result, to: ptrace.self)
                    _ = target(0x1F, 0, 0, 0)
                }
            }
        #endif
    }

    static func crashOut() -> Never {
        fatalError("Binary integrity validation failed.")
    }
}
