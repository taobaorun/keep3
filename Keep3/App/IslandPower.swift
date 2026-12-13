import AppKit
import IOBluetooth
import IOKit.ps

struct IslandPowerReading: Equatable, Sendable {
  let level: Int?
  let external: Bool
  let lowPower: Bool
  var remainingMinutes: Int?
  static func estimate(_ seconds: TimeInterval) -> Int? {
    guard seconds.isFinite, (1...604800).contains(seconds) else { return nil }
    return Int(ceil(seconds / 60))
  }

  var remainingLabel: String? {
    guard let mins = remainingMinutes, mins > 0, !external else { return nil }
    return mins >= 60 ? "\(mins/60) 小时 \(mins%60) 分钟" : "\(mins) 分钟"
  }

  static func sample() -> Self {
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let missing = Self(level: nil, external: false, lowPower: lowPower)
    guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
    else { return missing }

    for source in sources {
      guard
        let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue()
          as? [String: Any], info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let current = info[kIOPSCurrentCapacityKey] as? Int,
        let maxCapacity = info[kIOPSMaxCapacityKey] as? Int, maxCapacity > 0
      else { continue }
      let percent = min(100, max(0, Int((Double(current) / Double(maxCapacity) * 100).rounded())))
      return Self(
        level: percent, external: info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
        lowPower: lowPower, remainingMinutes: estimate(IOPSGetTimeRemainingEstimate()))
    }
    return missing
  }

  func change(from previous: Self?, threshold: Int) -> IslandNotice? {
    guard let previous else { return nil }
    if let level, previous.level != nil, external && !previous.external { return .charging(level) }
    if let level, let old = previous.level, !external, level <= threshold, old > threshold {
      return .batteryLow(level)
    }
    if lowPower != previous.lowPower { return .lowPower(lowPower) }
    return nil
  }
}

@MainActor
final class IslandPowerObserver {
  private var source: CFRunLoopSource?
  private var observer: NSObjectProtocol?
  var onChange: ((IslandPowerReading) -> Void)?

  func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.onChange?(.sample()) }
    }
    source = IOPSNotificationCreateRunLoopSource(
      { context in
        guard let context else { return }
        MainActor.assumeIsolated {
          let monitor = Unmanaged<IslandPowerObserver>.fromOpaque(context).takeUnretainedValue()
          monitor.onChange?(.sample())
        }
      }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
    if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    onChange?(.sample())
  }

  func stop() {
    if let source { CFRunLoopSourceInvalidate(source) }
    source = nil
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
  }
}

/// All charge readings are optional. A missing ear or case never inherits
/// the other ear's level. A connected case is not a listening device.
struct IslandHeadset: Equatable, Sendable {
  let name: String
  let charge: Int?
  var left: Int?
  var right: Int?
  var caseCharge: Int?
  var productID: UInt32?
  var kind: IslandDeviceKind { .detect(name, productID: productID) }

  var displayLevels: [(String, Int)] {
    var result: [(String, Int)] = []
    if let left { result.append(("左", left)) }
    if let right { result.append(("右", right)) }
    if left == nil, right == nil, let charge { result.append(("电量", charge)) }
    if let caseCharge { result.append(("盒", caseCharge)) }
    return result
  }

  static func reading(name: String, values: [String: Int], productID: UInt32? = nil) -> Self {
    func valid(_ key: String) -> Int? {
      guard let n = values[key], (0...100).contains(n) else { return nil }
      return n
    }
    let left = valid("batteryPercentLeft")
    let right = valid("batteryPercentRight")
    let single = valid("batteryPercentSingle") ?? valid("batteryPercent")
    let lowest = [left, right].compactMap { $0 }.min() ?? single
    return Self(
      name: String(name.prefix(60)), charge: lowest, left: left, right: right,
      caseCharge: valid("batteryPercentCase"), productID: productID)
  }

  static func example(_ kind: IslandDeviceKind) -> Self {
    switch kind {
    case .stem, .air, .bud, .seal, .sport:
      return .init(name: kind.example, charge: 78, left: 86, right: 78, caseCharge: 59)
    case .band, .cushion: return .init(name: kind.example, charge: 82)
    default: return .init(name: kind.example, charge: nil)
    }
  }

  @MainActor
  static func connected() -> [Self] {
    guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
    return devices.compactMap { device in
      guard device.isConnected(), device.deviceClassMajor == kBluetoothDeviceClassMajorAudio,
        let name = device.name, !name.isEmpty
      else { return nil }
      var values: [String: Int] = [:]
      for key in [
        "batteryPercentLeft", "batteryPercentRight", "batteryPercentSingle", "batteryPercentCase",
        "batteryPercent", "productID", "vendorID",
      ] {
        guard device.responds(to: NSSelectorFromString(key)),
          let number = device.value(forKey: key) as? NSNumber
        else { continue }
        values[key] = number.intValue
      }
      let knownVendor = values["vendorID"].map { [0x004C, 0x05AC].contains($0) } ?? false
      return reading(
        name: name, values: values,
        productID: knownVendor ? values["productID"].flatMap(UInt32.init(exactly:)) : nil)
    }
  }

  func change(from previous: [Self], threshold: Int) -> IslandNotice? {
    guard let prior = previous.first(where: { $0.name == name }) else { return .connected(name) }
    guard let charge, charge <= threshold, prior.charge.map({ $0 > threshold }) ?? true else {
      return nil
    }
    return .accessoryLow(name, charge)
  }
}
