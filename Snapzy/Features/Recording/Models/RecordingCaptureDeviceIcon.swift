//
//  RecordingCaptureDeviceIcon.swift
//  Snapzy
//
//  SF Symbols for the camera and microphone lists, picked from how the device is connected.
//

import AVFoundation
import CoreAudio
import IOKit.ps

@MainActor
enum RecordingCaptureDeviceIcon {
  static func camera(_ device: AVCaptureDevice?) -> String {
    guard let device else { return "video.fill" }
    if device.isContinuityCamera { return "iphone" }
    return isBuiltIn(device) ? thisMac : "video.fill"
  }

  static func microphone(_ device: AVCaptureDevice?) -> String {
    guard let device else { return "mic.fill" }
    switch UInt32(bitPattern: device.transportType) {
    case kAudioDeviceTransportTypeBuiltIn: return thisMac
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
    default: return "mic.fill"
    }
  }

  private static func isBuiltIn(_ device: AVCaptureDevice) -> Bool {
    UInt32(bitPattern: device.transportType) == kAudioDeviceTransportTypeBuiltIn
  }

  /// A Mac with an internal battery is a laptop.
  private static let thisMac: String = {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    let hasBattery = sources.contains { source in
      let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
      return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
    }
    return hasBattery ? "laptopcomputer" : "desktopcomputer"
  }()
}
