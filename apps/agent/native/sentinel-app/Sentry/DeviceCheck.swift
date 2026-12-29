//
//  DeviceCheck.swift
//  Sentry
//
//  Created by 秋星桥 on 5/24/25.
//

import CicadaCore
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import SystemConfiguration

enum DeviceCheck {
    struct PowerAndBatterySnapshot: Equatable, Sendable {
        let isConnectedToPower: Bool
        let batteryLevel: Int?
    }

    private static let cachedRootDomainService: io_service_t = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("IOPMrootDomain")
    )

    private static let defaultRouteReachability: SCNetworkReachability? = {
        var zeroAddress = sockaddr_in(
            sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
            sin_family: sa_family_t(AF_INET),
            sin_port: 0,
            sin_addr: in_addr(s_addr: 0),
            sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
        )
        return withUnsafePointer(to: &zeroAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { zeroSockAddress in
                SCNetworkReachabilityCreateWithAddress(nil, zeroSockAddress)
            }
        }
    }()

    static func isMacLocked() -> Bool? {
        MacSession.isScreenLocked
    }

    static func isMacLidClosed() -> Bool? {
        let service = cachedRootDomainService
        guard service != IO_OBJECT_NULL else { return false }

        let clamshellStateKey = "AppleClamshellState" as CFString
        let clamshellState = IORegistryEntryCreateCFProperty(service, clamshellStateKey, kCFAllocatorDefault, 0)

        if let state = clamshellState?.takeRetainedValue() as? Bool {
            return state
        }

        return nil
    }

    static func isConnectedToWirelessNetwork() -> Bool {
        guard let reachability = defaultRouteReachability else {
            return false
        }

        var flags = SCNetworkReachabilityFlags(rawValue: 0)
        if SCNetworkReachabilityGetFlags(reachability, &flags) == false {
            return false
        }

        return flags.contains(.reachable) && !flags.contains(.connectionRequired)
    }

    static func powerAndBatterySnapshot() -> PowerAndBatterySnapshot {
        guard let powerInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerAndBatterySnapshot(isConnectedToPower: false, batteryLevel: nil)
        }

        var powerConnected = false
        if let providing = IOPSGetProvidingPowerSourceType(powerInfo)?.takeUnretainedValue() as? String,
           providing == kIOPSACPowerValue
        {
            powerConnected = true
        }

        guard let powerSources = IOPSCopyPowerSourcesList(powerInfo)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerAndBatterySnapshot(isConnectedToPower: powerConnected, batteryLevel: nil)
        }

        if powerSources.isEmpty {
            // 台式 Mac（Mac Studio / Mac mini / iMac）无电池也无 UPS 时始终接入市电。
            return PowerAndBatterySnapshot(isConnectedToPower: true, batteryLevel: nil)
        }

        var batteryLevel: Int?
        for powerSource in powerSources {
            guard let description = IOPSGetPowerSourceDescription(powerInfo, powerSource)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if !powerConnected,
               let powerState = description[kIOPSPowerSourceStateKey] as? String,
               powerState == kIOPSACPowerValue
            {
                powerConnected = true
            }
            if batteryLevel == nil,
               let type = description[kIOPSTypeKey] as? String,
               type == kIOPSInternalBatteryType,
               let currentCapacity = description[kIOPSCurrentCapacityKey] as? Int,
               let maxCapacity = description[kIOPSMaxCapacityKey] as? Int,
               maxCapacity > 0
            {
                batteryLevel = (currentCapacity * 100) / maxCapacity
            }
        }

        return PowerAndBatterySnapshot(isConnectedToPower: powerConnected, batteryLevel: batteryLevel)
    }

    static func isConnectedToPower() -> Bool {
        guard let powerInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return false
        }
        if let providing = IOPSGetProvidingPowerSourceType(powerInfo)?.takeUnretainedValue() as? String,
           providing == kIOPSACPowerValue
        {
            return true
        }
        guard let powerSources = IOPSCopyPowerSourcesList(powerInfo)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        if powerSources.isEmpty {
            // 台式 Mac（Mac Studio / Mac mini / iMac）无电池也无 UPS 时始终接入市电。
            return true
        }

        for powerSource in powerSources {
            if let description = IOPSGetPowerSourceDescription(powerInfo, powerSource)?.takeUnretainedValue() as? [String: Any],
               let powerState = description[kIOPSPowerSourceStateKey] as? String,
               powerState == kIOPSACPowerValue
            {
                return true
            }
        }

        return false
    }

    static func getBatteryLevel() -> Int? {
        powerAndBatterySnapshot().batteryLevel
    }
}
