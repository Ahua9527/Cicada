//
//  AlarmEngine.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import CoreAudioKit

enum AlarmEngine {
    private struct SpeakerCacheEntry {
        let builtInSpeakerID: AudioDeviceID
        let resolvedSpeakerID: AudioDeviceID
    }

    private static let cacheLock = NSLock()
    private static var cachedSpeaker: SpeakerCacheEntry?
    private static var cacheGeneration: UInt64 = 0
    private static var enumerationCount: Int = 0
    private static let listenerQueue = DispatchQueue(label: "com.cicada.sentry.audio-device-listener")

    private static let installListenersOnce: Void = {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultOutputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, listenerQueue) { _, _ in
            invalidateSpeakerCache()
        }
        _ = AudioObjectAddPropertyListenerBlock(systemObject, &defaultOutputAddress, listenerQueue) { _, _ in
            invalidateSpeakerCache()
        }
    }()

    static var speakerEnumerationCountForTesting: Int {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return enumerationCount
    }

    static func invalidateSpeakerCache() {
        cacheLock.lock()
        cachedSpeaker = nil
        cacheGeneration &+= 1
        cacheLock.unlock()
    }

    static func resetCacheForTesting() {
        cacheLock.lock()
        cachedSpeaker = nil
        cacheGeneration &+= 1
        enumerationCount = 0
        cacheLock.unlock()
    }

    static func defaultDevice() -> AudioDeviceID? {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var address = AudioObjectPropertyAddress()
        address.mSelector = kAudioHardwarePropertyDefaultOutputDevice
        address.mScope = kAudioObjectPropertyScopeGlobal
        address.mElement = kAudioObjectPropertyElementMain

        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let error = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard error == noErr else {
            print("[*] error getting default audio device: \(error)")
            return nil
        }
        return deviceID
    }

    static func hasBuiltInSpeaker() -> Bool {
        resolveSpeakerCache().builtInSpeakerID != kAudioObjectUnknown
    }

    static func defaultSpeakerDevice() -> AudioDeviceID {
        resolveSpeakerCache().resolvedSpeakerID
    }

    private static func resolveSpeakerCache() -> SpeakerCacheEntry {
        cacheLock.lock()
        if let entry = cachedSpeaker {
            cacheLock.unlock()
            return entry
        }
        let startGeneration = cacheGeneration
        cacheLock.unlock()

        // 在 HAL 枚举前确保监听器已注册，避免枚举期间设备热插拔丢失失效事件。
        _ = installListenersOnce

        let builtInID = enumerateBuiltInSpeakerDevice()
        let resolvedID = builtInID != kAudioObjectUnknown
            ? builtInID
            : (defaultDevice() ?? kAudioObjectUnknown)
        let entry = SpeakerCacheEntry(builtInSpeakerID: builtInID, resolvedSpeakerID: resolvedID)

        cacheLock.lock()
        enumerationCount += 1
        if cacheGeneration == startGeneration {
            cachedSpeaker = entry
        }
        let result = cachedSpeaker ?? entry
        cacheLock.unlock()
        return result
    }

    private static func enumerateBuiltInSpeakerDevice() -> AudioDeviceID {
        var aopa = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var propSize: UInt32 = 0
        var error = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize)

        guard error == noErr, propSize > 0 else { return kAudioObjectUnknown }

        let deviceCount = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        let audioDevices = UnsafeMutablePointer<AudioDeviceID>.allocate(capacity: deviceCount)
        defer { audioDevices.deallocate() }

        error = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize, audioDevices)
        guard error == noErr else { return kAudioObjectUnknown }

        for i in 0 ..< deviceCount {
            let deviceID = audioDevices[i]

            var transportAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var size = UInt32(MemoryLayout<UInt32>.size)
            var transportType: UInt32 = 0

            error = AudioObjectGetPropertyData(deviceID, &transportAddress, 0, nil, &size, &transportType)
            guard error == noErr, transportType == kAudioDeviceTransportTypeBuiltIn else { continue }

            // 必须校验该内置设备存在输出声道，防止命中内置麦克风（BuiltInMicrophoneDevice）导致警报静音。
            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamPropSize: UInt32 = 0
            let streamErr = AudioObjectGetPropertyDataSize(deviceID, &streamAddress, 0, nil, &streamPropSize)
            guard streamErr == noErr, streamPropSize > 0 else { continue }

            return deviceID
        }

        return kAudioObjectUnknown
    }

    static func builtInSpeakerUID() -> String? {
        let deviceID = defaultSpeakerDevice()
        guard deviceID != kAudioObjectUnknown else { return nil }
        var rawUID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &rawUID) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let value = rawUID?.takeRetainedValue() as String? else { return nil }
        return value.isEmpty ? nil : value
    }

    static func readSystemVolume() -> Float? {
        readSystemVolume(device: defaultSpeakerDevice())
    }

    static func readSystemVolume(device: AudioDeviceID) -> Float? {
        guard device != kAudioObjectUnknown else { return nil }
        var volume: Float32 = -1
        var size = UInt32(MemoryLayout.size(ofValue: volume))
        var address = AudioObjectPropertyAddress()
        address.mSelector = AudioObjectPropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        address.mScope = AudioObjectPropertyScope(kAudioDevicePropertyScopeOutput)
        address.mElement = AudioObjectPropertyElement(kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume)
        guard volume >= 0, volume <= 1 else { return nil }
        return volume
    }

    static func readSystemMuted() -> Bool? {
        let device = defaultSpeakerDevice()
        guard device != kAudioObjectUnknown else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: muted))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted)
        guard status == noErr else { return nil }
        return muted != 0
    }

    static func setSystemMuted(_ muted: Bool) {
        setSystemMuted(muted, device: defaultSpeakerDevice())
    }

    private static func setSystemMuted(_ muted: Bool, device: AudioDeviceID) {
        guard device != kAudioObjectUnknown else { return }
        var muteVal: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout.size(ofValue: muteVal))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(device, &address, 0, nil, size, &muteVal)
    }

    static func setSystemVolume(_ volume: Float) {
        let device = defaultSpeakerDevice()
        guard device != kAudioObjectUnknown else { return }
        if volume > 0 {
            // 必须使用 UInt32 (4 字节) 解除静音，避免 Int (8 字节) 触发 kAudioHardwareBadPropertySizeError 导致静音机告警无声。
            setSystemMuted(false, device: device)
        }
        var volume = volume

        #if DEBUG
            if volume > 0.25 { volume = 0.25 }
        #endif

        let size = UInt32(MemoryLayout.size(ofValue: volume))
        var address = AudioObjectPropertyAddress()
        address.mScope = AudioObjectPropertyScope(kAudioDevicePropertyScopeOutput)
        address.mElement = AudioObjectPropertyElement(kAudioObjectPropertyElementMain)
        address.mSelector = AudioObjectPropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        AudioObjectSetPropertyData(device, &address, 0, nil, size, &volume)
    }

    static func setOutputDevice() {}
}
