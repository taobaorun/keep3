import AppKit
import Foundation
import IOKit.pwr_mgt
import ImageIO

enum IslandLockField: String, CaseIterable, Sendable {
  case battery, focus, weather, devices, calendar

  var title: String {
    switch self {
    case .battery: "电量"
    case .focus: "专注状态"
    case .weather: "天气"
    case .devices: "音频输出设备名称"
    case .calendar: "下次日程时间（隐藏标题）"
    }
  }

  var setting: WritableKeyPath<IslandOptions, Bool> {
    switch self {
    case .battery: \.lockBattery
    case .focus: \.lockFocus
    case .weather: \.lockWeather
    case .devices: \.lockDevices
    case .calendar: \.lockCalendar
    }
  }
}

extension IslandOptions {
  /// Recover missing or unrecognised fields without discarding the user's other settings.
  var lockFields: [IslandLockField] {
    var seen = Set<IslandLockField>()
    return (lockStatusOrder.compactMap(IslandLockField.init(rawValue:)) + IslandLockField.allCases)
      .filter { seen.insert($0).inserted }
  }

  mutating func moveLockField(_ field: IslandLockField, by delta: Int) {
    var fields = lockFields
    guard delta == 1 || delta == -1, let index = fields.firstIndex(of: field),
      fields.indices.contains(index + delta)
    else { return }
    fields.swapAt(index, index + delta)
    lockStatusOrder = fields.map(\.rawValue)
  }

  var lockAllowsControls: Bool { lockWidgets && lockPlayer && lockControls }

  var hasLockNotices: Bool {
    lockWidgets
      && (lockNoticePower || lockNoticeDevices || lockNoticeFocus
        || lockNoticeVolume || lockNoticeBrightness)
  }

  /// Build a fresh monitoring configuration. Desktop key handling, live audio,
  /// chimes and output controls must never carry over to the login screen.
  func lockMonitorOptions(hasPlayer: Bool) -> Self? {
    let volume = hasPlayer && lockAllowsControls && lockVolume
    guard lockWidgets, hasLockNotices || volume || lockBattery || lockDevices || lockFocus else {
      return nil
    }
    var result = Self()
    result.lockWidgets = true
    result.lockBattery = lockBattery
    result.lockDevices = lockDevices
    result.lockFocus = lockFocus
    result.notifyBattery = lockNoticePower
    result.notifyLowPower = lockNoticePower
    result.lowBattery = lowBattery
    result.notifyDevices = lockNoticeDevices
    result.lowDeviceBattery = lowDeviceBattery
    result.notifyFocus = lockNoticeFocus || hasLockNotices
    result.notifyVolume = lockNoticeVolume
    result.notifyBrightness = lockNoticeBrightness
    result.showOutputSlider = volume
    result.replaceSystemHUD = false
    result.hourlyChime = false
    return result
  }

  func lockPresentationChanged(from old: Self) -> Bool {
    lockWidgets != old.lockWidgets || lockPlayer != old.lockPlayer
      || lockGlyph != old.lockGlyph || lockArtwork != old.lockArtwork
      || lockMaterial != old.lockMaterial || lockFields != old.lockFields
      || IslandLockField.allCases.contains { self[keyPath: $0.setting] != old[keyPath: $0.setting] }
      || lockControls != old.lockControls || lockVolume != old.lockVolume
      || lockPlayerX != old.lockPlayerX || lockPlayerY != old.lockPlayerY
      || lockPauseSeconds != old.lockPauseSeconds || lockAwakeMinutes != old.lockAwakeMinutes
      || lockScreenSaver != old.lockScreenSaver
      || lockNoticePower != old.lockNoticePower || lockNoticeDevices != old.lockNoticeDevices
      || lockNoticeFocus != old.lockNoticeFocus || lockNoticeVolume != old.lockNoticeVolume
      || lockNoticeBrightness != old.lockNoticeBrightness
      || weatherEnabled != old.weatherEnabled || weatherCity != old.weatherCity
      || automaticWeatherLocation != old.automaticWeatherLocation
      || calendarVisibility != old.calendarVisibility
  }

  func changedOnlyLockPosition(from old: Self) -> Bool {
    var moved = old
    moved.lockPlayerX = lockPlayerX
    moved.lockPlayerY = lockPlayerY
    return moved == self && moved != old
  }
}

extension IslandNotice {
  /// Deliberately independent from desktop notification switches. Calendar data,
  /// links and unrecognised notice types have no path into the lock presentation.
  func allowedOnLock(using options: IslandOptions, focused: Bool) -> Self? {
    guard options.lockWidgets else { return nil }
    switch self {
    case .volume:
      guard options.lockNoticeVolume, !focused || options.allowAdjustmentsDuringFocus else {
        return nil
      }
    case .brightness:
      guard options.lockNoticeBrightness,
        !focused || (options.allowBrightnessDuringFocus ?? options.allowAdjustmentsDuringFocus)
      else {
        return nil
      }
    case .lowPower, .charging, .batteryLow:
      guard options.lockNoticePower, !focused || options.allowBatteryDuringFocus else { return nil }
    case .connected(let name), .accessoryLow(let name, _):
      guard options.lockNoticeDevices, !focused || options.allowDevicesDuringFocus else {
        return nil
      }
      let label = options.lockDevices && !name.isEmpty ? String(name.prefix(25)) : "音频设备"
      if case .accessoryLow(_, let level) = self { return .accessoryLow(label, level) }
      return .connected(label)
    case .focus:
      guard options.lockNoticeFocus else { return nil }
    case .calendar, .departure, .unlocked:
      return nil
    }
    return self
  }
}

/// One bounded assertion per lock. The OS deadline still applies if the app
/// hangs. Do not declare user activity or wake a sleeping display.
@MainActor
final class IslandLockDisplayHold {
  typealias Acquire = (TimeInterval) -> (() -> Void)?
  private let acquire: Acquire
  private var release: (() -> Void)?
  private var attempted = false

  init(
    acquire: @escaping Acquire = { seconds in
      var identifier: IOPMAssertionID = 0
      let deadline = ContinuousClock.now + .seconds(seconds)
      guard
        IOPMAssertionCreateWithDescription(
          kIOPMAssertPreventUserIdleDisplaySleep as CFString, "Keep3 · 锁屏组件" as CFString,
          nil, nil, nil, seconds, kIOPMAssertionTimeoutActionRelease as CFString, &identifier
        ) == kIOReturnSuccess
      else { return nil }
      return {
        if ContinuousClock.now < deadline { IOPMAssertionRelease(identifier) }
      }
    }
  ) {
    self.acquire = acquire
  }

  func start(options: IslandOptions) {
    guard options.lockWidgets, !attempted, (1...30).contains(options.lockAwakeMinutes) else {
      return
    }
    attempted = true
    release = acquire(Double(options.lockAwakeMinutes) * 60)
  }

  func end(reset: Bool = false) {
    release?()
    release = nil
    if reset { attempted = false }
  }
}

/// A hint for one display during one lock. Only the amount of extra shading
/// reaches SwiftUI. Unknown artwork uses the conservative, bright-wallpaper tint.
struct IslandLockBackdrop: Equatable, Sendable {
  let shading: Double

  init(luminance: Double? = nil) {
    if let luminance, (0...1).contains(luminance) {
      shading = min(1, max(0, (luminance - 0.055) / 0.48))
    } else {
      shading = 1
    }
  }

  /// The upper decile protects small text over highlights in a mixed image.
  /// Linear gray keeps the estimate independent of the image's color profile.
  static func luminance(of image: CGImage) -> Double? {
    let side = 16
    guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray) else { return nil }
    var pixels = [UInt8](repeating: 255, count: side * side)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
          bytesPerRow: side, space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
      else { return false }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return nil }
    return Double(pixels.sorted()[pixels.count * 9 / 10]) / 255
  }

  /// Only use ordinary local desktop pictures. Decline cloud placeholders,
  /// protected folders, other users' files, live wallpapers and oversized images.
  /// All file access and decoding runs off the main actor and has no disk cache.
  static func estimate(at url: URL) async -> Double? {
    autoreleasepool {
      guard !Task.isCancelled, url.isFileURL, url.host?.isEmpty != false,
        ["heic", "heif", "jpg", "jpeg", "png", "tif", "tiff", "webp", "avif"]
          .contains(url.pathExtension.lowercased())
      else { return nil }
      let path = url.standardizedFileURL.path
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let personal =
        path.hasPrefix(home + "/Pictures/")
        || path.hasPrefix(home + "/Library/Application Support/com.apple.wallpaper/")
      let system =
        path.hasPrefix("/System/Library/Desktop Pictures/")
        || path.hasPrefix("/Library/Desktop Pictures/")
        || path.hasPrefix("/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture/")
      guard personal || system, !path.lowercased().contains(".photoslibrary/"),
        url.resolvingSymlinksInPath().path == path,
        let info = try? url.resourceValues(forKeys: [
          .fileSizeKey, .isRegularFileKey, .isUbiquitousItemKey, .volumeIsLocalKey,
        ]), info.isRegularFile == true, info.isUbiquitousItem != true,
        info.volumeIsLocal == true, let size = info.fileSize,
        (1...24_000_000).contains(size),
        let attributes = try? FileManager.default.attributesOfItem(atPath: path),
        let owner = attributes[.ownerAccountID] as? NSNumber,
        owner.uint32Value == getuid() || (system && owner.uint32Value == 0),
        !Task.isCancelled,
        let data = try? Data(contentsOf: url, options: [.mappedIfSafe, .uncached]),
        data.count == size
      else { return nil }
      return estimate(encodedPicture: data)
    }
  }

  static func estimate(encodedPicture data: Data) -> Double? {
    guard !Task.isCancelled, (1...24_000_000).contains(data.count),
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0, !Task.isCancelled,
      let thumbnail = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceShouldCache: false,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 64,
        ] as CFDictionary)
    else { return nil }
    return luminance(of: thumbnail)
  }
}

@MainActor
final class IslandLockBackdropSource: ObservableObject {
  @Published private(set) var current = IslandLockBackdrop()
  private var task: Task<Void, Never>?

  func begin(on frame: CGRect) {
    let environment = ProcessInfo.processInfo.environment
    guard task == nil, environment["XCTestConfigurationFilePath"] == nil,
      environment["KEEP3_UI_TEST_STATE_PATH"] == nil,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
      !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
      IslandLockPlacement.currentSessionLocked
    else { return }
    let matching = NSScreen.screens.filter { $0.frame == frame }
    guard matching.count == 1, let display = matching.first,
      let url = NSWorkspace.shared.desktopImageURL(for: display)
    else { return }
    task = Task { @MainActor [weak self] in
      guard !Task.isCancelled, IslandLockPlacement.currentSessionLocked,
        let value = await IslandLockBackdrop.estimate(at: url),
        !Task.isCancelled, let self, IslandLockPlacement.currentSessionLocked
      else { return }
      self.current = .init(luminance: value)
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    current = .init()
  }
}
