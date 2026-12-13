import AppKit
import AudioToolbox
import CoreAudio

struct IslandOutputReading: Equatable, Sendable {
  let device: AudioDeviceID
  let name: String?
  let volume: Float?
  let muted: Bool
  let adjustable: Bool
  let wireless: Bool
  var route: IslandAudioRoute = .unknown
  var decibels: Float?
  var kind: IslandDeviceKind {
    IslandDeviceKind.detect(name ?? "", transport: route)
  }

  var level: Int? { volume.map { Int(($0 * 100).rounded()) } }

  func change(from previous: Self?) -> IslandNotice? {
    guard let previous else { return nil }
    if device != previous.device || (name != nil && name != previous.name) {
      if wireless, let name { return .connected(name) }
      return nil
    }
    if let level, previous.level != nil, previous.level != level || previous.muted != muted {
      return .volume(level: level, muted: muted)
    }
    return nil
  }
}

@MainActor
final class IslandOutput {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private var subscriptions:
    [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
  private var generation: UInt64 = 0
  private(set) var latest: IslandOutputReading?
  var onChange: ((IslandOutputReading?) -> Void)?

  private static func address(
    _ selector: AudioObjectPropertySelector,
    output: Bool = false
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }

  private func currentDevice() -> AudioDeviceID? {
    var property = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout.size(ofValue: device))
    guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device) == noErr,
      device != kAudioObjectUnknown
    else { return nil }
    return device
  }

  private func route(_ number: UInt32) -> IslandAudioRoute {
    switch number {
    case kAudioDeviceTransportTypeBuiltIn: .builtIn
    case kAudioDeviceTransportTypeAirPlay: .airPlay
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
    case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: .display
    case kAudioDeviceTransportTypeUSB: .usb
    case kAudioDeviceTransportTypeAggregate: .group
    default: .unknown
    }
  }

  private func read(_ device: AudioDeviceID) -> IslandOutputReading {
    var property = Self.address(kAudioObjectPropertyName)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout.size(ofValue: name))
    let named = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &name) == noErr
    let displayName = named ? name?.takeRetainedValue() as String? : nil
    property = Self.address(kAudioDevicePropertyTransportType)
    var transport: UInt32 = 0
    size = UInt32(MemoryLayout.size(ofValue: transport))
    _ = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &transport)
    property = Self.address(kAudioDevicePropertyMute, output: true)
    var mute: UInt32 = 0
    _ = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &mute)
    var volume: Float32 = 0
    size = UInt32(MemoryLayout.size(ofValue: volume))
    property = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true)
    let valid =
      AudioObjectGetPropertyData(device, &property, 0, nil, &size, &volume) == noErr
      && volume.isFinite
    var writable = DarwinBoolean(false)
    let adjustable =
      valid && AudioObjectIsPropertySettable(device, &property, &writable) == noErr
      && writable.boolValue
    var decibels: Float32 = 0
    size = UInt32(MemoryLayout<Float32>.size)
    property = Self.address(kAudioDevicePropertyVolumeDecibels, output: true)
    let dbValid =
      AudioObjectGetPropertyData(device, &property, 0, nil, &size, &decibels) == noErr
      && decibels.isFinite && (-160...40).contains(decibels)
    return IslandOutputReading(
      device: device, name: displayName,
      volume: valid ? min(1, max(0, volume)) : nil, muted: mute != 0, adjustable: adjustable,
      wireless: [
        kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
        kAudioDeviceTransportTypeAirPlay,
      ].contains(transport), route: route(transport), decibels: dbValid ? decibels : nil)
  }

  func start() {
    guard subscriptions.isEmpty else { return }
    listen(system, Self.address(kAudioHardwarePropertyDefaultOutputDevice))
    bindDevice()
  }

  private func bindDevice() {
    if let id = currentDevice() {
      for key in [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute,
      ] {
        listen(id, Self.address(key, output: true))
      }
      listen(id, Self.address(kAudioObjectPropertyName))
      latest = read(id)
    } else {
      latest = nil
    }
    onChange?(latest)
  }

  private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) {
    var property = address
    let token = generation
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor [weak self] in
        guard let self, self.generation == token else { return }
        if object == self.system {
          self.stop()
          self.start()
        } else if object == self.latest?.device {
          let fresh = self.read(object)
          if fresh != self.latest {
            self.latest = fresh
            self.onChange?(fresh)
          }
        }
      }
    }
    if AudioObjectAddPropertyListenerBlock(object, &property, .main, listener) == noErr {
      subscriptions.append((object, property, listener))
    }
  }

  func stop() {
    generation &+= 1
    for (id, original, listener) in subscriptions {
      var property = original
      AudioObjectRemovePropertyListenerBlock(id, &property, .main, listener)
    }
    subscriptions.removeAll()
    latest = nil
  }

  @discardableResult
  func setVolume(_ value: Double) -> Bool {
    guard value.isFinite, let previous = latest, previous.adjustable,
      currentDevice() == previous.device
    else { return false }
    var property = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true)
    var next = Float32(min(1, max(0, value)))
    guard
      AudioObjectSetPropertyData(
        previous.device, &property, 0, nil,
        UInt32(MemoryLayout<Float32>.size), &next) == noErr
    else { return false }
    if previous.muted && next > 0 { _ = setMuted(false) }
    latest = read(previous.device)
    onChange?(latest)
    return true
  }

  func setMuted(_ muted: Bool) -> Bool {
    guard let current = latest, currentDevice() == current.device else { return false }
    var value: UInt32 = muted ? 1 : 0
    var property = Self.address(kAudioDevicePropertyMute, output: true)
    guard
      AudioObjectSetPropertyData(
        current.device, &property, 0, nil,
        UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    else { return false }
    latest = read(current.device)
    onChange?(latest)
    return true
  }
}

/// DisplayServices is optional. Unknown devices and systems without the required
/// entry points always retain their own native brightness behavior.
@MainActor
final class IslandBrightness {
  private typealias Read = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
  private typealias Write = @convention(c) (CGDirectDisplayID, Float) -> Int32
  private let readValue: Read?
  private let writeValue: Write?
  private let handle: UnsafeMutableRawPointer?

  init() {
    let library = dlopen(
      "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
      RTLD_LAZY | RTLD_LOCAL)
    handle = library
    readValue = library.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
      .map { unsafeBitCast($0, to: Read.self) }
    writeValue = library.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
      .map { unsafeBitCast($0, to: Write.self) }
  }

  private var target: CGDirectDisplayID? {
    let ids = NSScreen.screens.compactMap {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    return ids.first { CGDisplayIsBuiltin($0) != 0 } ?? ids.first
  }

  var value: Float? {
    var brightness: Float = 0
    guard let display = target, let readValue, readValue(display, &brightness) == 0,
      brightness.isFinite, (0...1).contains(brightness)
    else { return nil }
    return brightness
  }

  func adjust(by amount: Float) -> Bool {
    guard amount.isFinite, let display = target, let value, let writeValue else { return false }
    return writeValue(display, min(1, max(0, value + amount))) == 0
  }
}
