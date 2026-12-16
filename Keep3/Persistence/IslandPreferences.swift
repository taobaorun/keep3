import Foundation

enum IslandWeatherStyle: String, Codable, Sendable {
  case current, daylight, rain
}

enum IslandTransport: String, Codable, Sendable, CaseIterable {
  case drive, walk, transit
}

enum IslandDisplayMode: String, CaseIterable, Codable, Sendable {
  case primary, builtIn, all, selected
}

enum IslandPairing: String, CaseIterable, Codable, Sendable {
  case automatic, always, off
}

enum IslandRestingChoice: String, CaseIterable, Codable, Sendable {
  case priorities, recent, player, calendar, pair
}

enum IslandHUDStyle: String, Codable, Sendable, CaseIterable {
  case white, accent, gradient, glow
}

enum IslandHUDResponse: String, Codable, Sendable, CaseIterable {
  case smooth, fast, instant
}

/// Only presentation preferences live here. Event contents, device names and player data
/// stay in memory, and the existing priority document and media preferences are unchanged.
struct IslandOptions: Codable, Equatable, Sendable {
  var collectMenuBar = false
  var expandOnHover = false
  var hoverDelay = 0.35
  var haptics = true
  var followsNaturalScrolling = true
  var swipeToToggle = true
  var swipeToCycle = true
  var swipeToDismiss = true
  var swipeToSkip = true
  var progressiveBlur = true
  var contrastOutline = true
  var displayMode: IslandDisplayMode = .primary
  var displayUUID = ""
  var simulatedNotch = false
  var extraWidth = 0.0
  var extraHeight = 0.0
  var hideInFullscreen = false
  var hideInMissionControl = true
  var hideInGames = false
  var hideInCapture = false
  var pairing: IslandPairing = .automatic
  var restingChoice: IslandRestingChoice = .priorities
  var pinRestingChoice = false
  var notifyBattery = true
  var lowBattery = 10.0
  var notifyLowPower = true
  var notifyDevices = false
  var lowDeviceBattery = 20.0
  var notifyFocus = false
  var focusInsteadOfWaveform = false
  var notifyVolume = false
  var notifyBrightness = false
  var replaceSystemHUD = false
  var hudDuration = 1.5
  var alertDuration = 5.0
  var hudStyle: IslandHUDStyle = .white
  var hudResponse: IslandHUDResponse = .fast
  var showPercentage = true
  var linkAdjustments = true
  var brightnessGauge = IslandGauge()
  var volumeIcon = IslandVolumeIcon.output
  var notifyRoutes = false
  var deviceStyle = IslandDeviceStyle.turntable
  var headphoneFinish = IslandHeadphoneFinish.automatic
  var showDeviceCharge = true
  var showBatteryTime = true
  var showBatteryPercent = true
  var batteryAlertDuration: Double?
  var focusAlertDuration: Double?
  var allowBrightnessDuringFocus: Bool?
  var focusRules: [String: IslandFocusRule] = [:]
  var mutedChimes: Set<IslandChime> = []
  var automaticWeatherLocation = false
  var sound = false
  var allowBatteryDuringFocus = true
  var allowDevicesDuringFocus = false
  var allowAdjustmentsDuringFocus = true
  var allowCalendarDuringFocus = false
  var useLiveAudio = false
  var showOutputSlider = false
  var calendarPeek = true
  var calendarAtStart = false
  var calendarIndicators = true
  var calendarPeekDuration = 4.0
  var calendarLeadMinutes = 15.0
  var showOngoing = true
  var showMonth = true
  var calendarVisibility: [String: CalendarVisibility] = [:]
  var travelMinutes = 0.0
  var estimateTravel = false
  var transport: IslandTransport = .drive
  var useCalendarColor = true
  var departureReminder = false
  var departureBufferMinutes = 10.0
  var departureDuration = 8.0
  var hourlyChime = false
  var lockWidgets = false
  var lockGlyph = true
  var lockSound = false
  var unlockSound = false
  var lockArtwork = false
  var lockMaterial = IslandLockMaterial.clear
  var lockBattery = true
  var lockFocus = false
  var lockDevices = false
  var lockCalendar = false
  var lockPlayer = false
  var lockWeather = false
  var lockStatusOrder = IslandLockField.allCases.map(\.rawValue)
  var lockControls = false
  var lockVolume = false
  var lockPlayerX = 0.0
  var lockPlayerY = 0.0
  var lockPauseSeconds = 0
  var lockAwakeMinutes = 0
  var lockScreenSaver = false
  var lockNoticePower = false
  var lockNoticeDevices = false
  var lockNoticeFocus = false
  var lockNoticeVolume = false
  var lockNoticeBrightness = false
  var weatherEnabled = false
  var weatherStyle: IslandWeatherStyle = .current
  var weatherCity = ""

  var validated: Self {
    var value = self
    if pairing == .off && restingChoice == .pair { value.restingChoice = .player }
    value.hoverDelay = hoverDelay.limited(0...2, fallback: 0.35)
    value.extraWidth = extraWidth.limited(0...48, fallback: 0)
    value.extraHeight = extraHeight.limited(0...10, fallback: 0)
    value.hudDuration = hudDuration.limited(0.5...5, fallback: 1.5)
    value.alertDuration = alertDuration.limited(1...12, fallback: 5)
    value.brightnessGauge.duration = brightnessGauge.duration.limited(0.5...5, fallback: 1.5)
    value.batteryAlertDuration = batteryAlertDuration?.limited(1...12, fallback: 5)
    value.focusAlertDuration = focusAlertDuration?.limited(1...12, fallback: 5)
    value.focusRules = focusRules.filter { IslandFocusProfile(rawValue: $0.key) != nil }
    value.lowBattery = lowBattery.limited(5...50, fallback: 10)
    value.lowDeviceBattery = lowDeviceBattery.limited(5...50, fallback: 20)
    value.calendarLeadMinutes = calendarLeadMinutes.limited(0...60, fallback: 15)
    value.calendarPeekDuration = calendarPeekDuration.limited(1...10, fallback: 4)
    value.departureBufferMinutes = departureBufferMinutes.limited(0...60, fallback: 10)
    value.travelMinutes = travelMinutes.limited(0...180, fallback: 0)
    value.departureDuration = departureDuration.limited(2...15, fallback: 8)
    value.displayUUID = String(displayUUID.prefix(64))
    value.weatherCity = String(weatherCity.prefix(60))
    value.lockStatusOrder = lockFields.map(\.rawValue)
    value.lockPlayerX = lockPlayerX.limited(-320...320, fallback: 0)
    value.lockPlayerY = lockPlayerY.limited(-240...240, fallback: 0)
    value.lockPauseSeconds =
      [0, 15, 60, 300, 900].contains(lockPauseSeconds) ? lockPauseSeconds : 0
    value.lockAwakeMinutes =
      [0, 1, 5, 10, 15, 30].contains(lockAwakeMinutes) ? lockAwakeMinutes : 0
    if !lockWidgets || !lockPlayer { value.lockControls = false }
    if !value.lockControls { value.lockVolume = false }
    if !lockWidgets { value.lockAwakeMinutes = 0 }
    return value
  }

  func permits(
    _ intent: SurfaceGestureIntent, level: SurfaceLevel,
    canCycle: Bool, capabilities: Set<MediaCapability>, canRestore: Bool = false
  ) -> Bool {
    switch intent {
    case .advanceDepth:
      swipeToToggle || (level != .expanded && swipeToDismiss && canRestore)
    case .retreatDepth:
      level == .expanded ? swipeToToggle : swipeToDismiss && level != .hardware
    case .nextComponent, .previousComponent:
      canCycle && swipeToCycle
    case .previousTrack:
      swipeToSkip && capabilities.contains(.previous)
    case .nextTrack:
      swipeToSkip && capabilities.contains(.next)
    case .nextItem, .previousItem:
      swipeToSkip
    }
  }
}

extension Double {
  fileprivate func limited(_ range: ClosedRange<Double>, fallback: Double) -> Double {
    isFinite ? min(range.upperBound, max(range.lowerBound, self)) : fallback
  }
}

@MainActor
final class IslandPreferences: ObservableObject {
  private(set) lazy var menuBar = MenuBarStore(
    defaults: defaults, preservingExisting: options.collectMenuBar)
  private static let key = "island.options.v1"
  private let defaults: UserDefaults
  var onChange: ((IslandOptions, IslandOptions) -> Void)?
  var onPreview: ((IslandNotice) -> Void)?
  @Published var handlesKeys = false
  @Published var brightnessAvailable = false
  @Published var audioStatus: String?
  @Published var weatherStatus: String?
  @Published var lockStatus: String?
  @Published var routeStatus: String?
  var onPreviewChime: ((IslandChime) -> Void)?
  var onPreviewDevice: ((IslandDeviceKind, IslandHeadphoneFinish) -> Void)?
  var onRetryWeather: (() -> Void)?
  @Published var activeProfile: IslandFocusProfile?
  @Published var connectedDevices: [IslandHeadset] = []
  @Published var power: IslandPowerReading?
  @Published var currentOutput: String?
  var onPreviewLock: (() -> Void)?
  var onPreviewLockSound: ((IslandLockCue) -> Void)?
  @Published var options: IslandOptions {
    didSet {
      if options != options.validated { options = options.validated }
      guard oldValue != options else { return }
      if let data = try? JSONEncoder().encode(options) {
        defaults.set(data, forKey: Self.key)
      }
      onChange?(oldValue, options)
    }
  }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    // Missing preferences on upgrade take the new field's default.
    let base = IslandOptions()
    if let saved = defaults.data(forKey: Self.key),
      let json = try? JSONSerialization.jsonObject(with: saved) as? [String: Any],
      let initial = try? JSONEncoder().encode(base),
      let fresh = try? JSONSerialization.jsonObject(with: initial) as? [String: Any],
      let combined = try? JSONSerialization.data(
        withJSONObject: fresh.merging(json) { _, saved in saved }),
      let result = try? JSONDecoder().decode(IslandOptions.self, from: combined)
    {
      var restored = result.validated
      // In earlier versions a zero-minute preview meant “at the start”.
      if json["calendarAtStart"] == nil && restored.calendarPeek
        && restored.calendarLeadMinutes == 0
      {
        restored.calendarPeek = false
        restored.calendarAtStart = true
      }
      options = restored
    } else {
      options = base
    }
  }
}
