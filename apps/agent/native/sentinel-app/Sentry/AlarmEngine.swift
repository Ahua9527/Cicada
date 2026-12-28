//
//  AlarmEngine.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import CoreAudioKit

enum AlarmEngine {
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
        var aopa = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var propSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize) == noErr,
              propSize > 0
        else { return false }
        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        let devices = UnsafeMutablePointer<AudioDeviceID>.allocate(capacity: count)
        defer { devices.deallocate() }
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize, devices) == noErr else {
            return false
        }
        for i in 0 ..< count {
            let id = devices[i]
            var transport: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var tAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(id, &tAddr, 0, nil, &size, &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBuiltIn
            else { continue }
            var streamSize: UInt32 = 0
            var sAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyDataSize(id, &sAddr, 0, nil, &streamSize) == noErr, streamSize > 0 {
                return true
            }
        }
        return false
    }

    static func defaultSpeakerDevice() -> AudioDeviceID {
        var aopa = AudioObjectPropertyAddress()
        aopa.mSelector = kAudioHardwarePropertyDevices
        aopa.mScope = kAudioObjectPropertyScopeGlobal
        aopa.mElement = kAudioObjectPropertyElementMain

        var propSize: UInt32 = 0
        var error = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize)

        guard error == noErr else { return kAudioObjectUnknown }

        let deviceCount = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        let audioDevices = UnsafeMutablePointer<AudioDeviceID>.allocate(capacity: deviceCount)
        defer { audioDevices.deallocate() }

        error = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &aopa, 0, nil, &propSize, audioDevices)
        guard error == noErr else { return kAudioObjectUnknown }

        for i in 0 ..< deviceCount {
            let deviceID = audioDevices[i]

            aopa.mSelector = kAudioDevicePropertyTransportType
            aopa.mScope = kAudioObjectPropertyScopeGlobal

            var size = UInt32(MemoryLayout<UInt32>.size)
            var transportType: UInt32 = 0

            error = AudioObjectGetPropertyData(deviceID, &aopa, 0, nil, &size, &transportType)

            guard error == noErr else { continue }
            guard transportType == kAudioDeviceTransportTypeBuiltIn else { continue }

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

        // 台式 Mac 若无内置扬声器，回退到系统默认输出设备。
        return defaultDevice() ?? kAudioObjectUnknown
    }

    static func builtInSpeakerUID() -> String? {
        let deviceID = defaultSpeakerDevice()
        guard deviceID != kAudioObjectUnknown else { return nil }
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &uid) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr else { return nil }
        let value = uid as String
        return value.isEmpty ? nil : value
    }

    static func readSystemVolume() -> Float? {
        var volume: Float32 = -1
        var size = UInt32(MemoryLayout.size(ofValue: volume))
        var address = AudioObjectPropertyAddress()
        address.mSelector = AudioObjectPropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        address.mScope = AudioObjectPropertyScope(kAudioDevicePropertyScopeOutput)
        address.mElement = AudioObjectPropertyElement(kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(defaultSpeakerDevice(), &address, 0, nil, &size, &volume)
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
        let device = defaultSpeakerDevice()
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
        if volume > 0 {
            // 必须使用 UInt32 (4 字节) 解除静音，避免 Int (8 字节) 触发 kAudioHardwareBadPropertySizeError 导致静音机告警无声。
            setSystemMuted(false)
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
        AudioObjectSetPropertyData(defaultSpeakerDevice(), &address, 0, nil, size, &volume)
    }

    static func setOutputDevice() {}
}
