import Foundation

enum AutomationPermissionPosture: String, Equatable, Sendable {
  case notRequested
  case granted
  case denied
}

enum MediaPauseTimeout: Int, CaseIterable, Sendable {
  case never = 0
  case tenSeconds = 10
  case thirtySeconds = 30
  case oneMinute = 60
  case fiveMinutes = 300
  case fifteenMinutes = 900
  case oneHour = 3_600

  var label: String {
    switch self {
    case .never: "一直显示"
    case .tenSeconds, .thirtySeconds: "\(rawValue) 秒"
    case .oneMinute, .fiveMinutes, .fifteenMinutes: "\(rawValue / 60) 分钟"
    case .oneHour: "1 小时"
    }
  }
}

@MainActor
final class MediaPreferences: ObservableObject {
  static let quickPeekDurationRange = 1.0...5.0
  static let maximumSuppressedSources = 32
  static let backgroundOpacityRange = 0.78...1.0

  @Published private(set) var isMediaFirstEnabled: Bool
  @Published private(set) var pausesForOtherAudio: Bool
  @Published private(set) var playbackSource: MediaPlaybackSource
  @Published private(set) var pauseTimeout: MediaPauseTimeout
  @Published private(set) var scrollsLongTitles: Bool
  @Published private(set) var focusesBrowserPlaybackTab: Bool
  @Published private(set) var isQuickPeekEnabled: Bool
  @Published private(set) var quickPeekDuration: TimeInterval
  @Published private(set) var hidesFrontmostSource: Bool
  @Published private(set) var expansionTrigger: SurfaceExpansionTrigger
  @Published private(set) var artworkTreatment: MediaArtworkTreatment
  @Published private(set) var showsWaveform: Bool
  @Published private(set) var usesSoftArtworkTransition: Bool
  @Published private(set) var showsMediaTitleExtras: Bool
  @Published private(set) var secondaryAction: MediaSecondaryAction
  @Published private(set) var backgroundOpacity: Double
  @Published private(set) var suppressedBundleIdentifiers: Set<String>
  @Published private(set) var automationPermissionPosture: AutomationPermissionPosture

  var onChange: (() -> Void)?

  private let defaults: UserDefaults

  private enum Key {
    static let enabled = "mediaFirstEnabled"
    static let pausesForOtherAudio = "mediaPausesForOtherAudio"
    static let playbackSource = "mediaPlaybackSource"
    static let pauseTimeout = "mediaPauseTimeout"
    static let scrollsLongTitles = "mediaScrollsLongTitles"
    static let focusesBrowserPlaybackTab = "mediaFocusesBrowserPlaybackTab"
    static let quickPeekEnabled = "mediaQuickPeekEnabled"
    static let quickPeekDuration = "mediaQuickPeekDuration"
    static let frontmost = "mediaHideFrontmost"
    static let expansionTrigger = "mediaExpansionTrigger"
    static let artworkTreatment = "mediaArtworkTreatment"
    static let waveform = "mediaShowsWaveform"
    // Preserve the existing opt-in when replacing the flip animation.
    static let softArtworkTransition = "mediaShowsArtworkFlip"
    static let titleExtras = "mediaShowsTitleExtras"
    static let secondaryAction = "mediaSecondaryAction"
    static let backgroundOpacity = "mediaBackgroundOpacity"
    static let suppressed = "mediaSuppressedSources"
    static let permissionPosture = "mediaAutomationPermissionPosture"
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isMediaFirstEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
    pausesForOtherAudio = defaults.object(forKey: Key.pausesForOtherAudio) as? Bool ?? true
    playbackSource =
      defaults.string(forKey: Key.playbackSource)
      .flatMap(MediaPlaybackSource.init(rawValue:)) ?? .automatic
    pauseTimeout = MediaPauseTimeout(rawValue: defaults.integer(forKey: Key.pauseTimeout)) ?? .never
    scrollsLongTitles = defaults.object(forKey: Key.scrollsLongTitles) as? Bool ?? true
    let tabOptIn = defaults.object(forKey: Key.focusesBrowserPlaybackTab) as? NSNumber
    focusesBrowserPlaybackTab =
      tabOptIn.map {
        CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue
      } ?? false
    isQuickPeekEnabled =
      defaults.object(forKey: Key.quickPeekEnabled) as? Bool ?? true
    quickPeekDuration =
      (defaults.object(forKey: Key.quickPeekDuration) as? Double ?? 2)
      .clamped(to: Self.quickPeekDurationRange)
    hidesFrontmostSource = defaults.bool(forKey: Key.frontmost)
    expansionTrigger =
      defaults.string(forKey: Key.expansionTrigger)
      .flatMap(SurfaceExpansionTrigger.init(rawValue:)) ?? .hover
    artworkTreatment =
      defaults.string(forKey: Key.artworkTreatment)
      .flatMap(MediaArtworkTreatment.init(rawValue:)) ?? .artwork
    showsWaveform =
      defaults.object(forKey: Key.waveform) as? Bool ?? true
    usesSoftArtworkTransition =
      defaults.object(forKey: Key.softArtworkTransition) as? Bool ?? false
    showsMediaTitleExtras =
      defaults.object(forKey: Key.titleExtras) as? Bool ?? false
    secondaryAction =
      defaults.string(forKey: Key.secondaryAction)
      .flatMap(MediaSecondaryAction.init(rawValue:)) ?? .none
    backgroundOpacity =
      (defaults.object(forKey: Key.backgroundOpacity) as? Double ?? 0.94)
      .clamped(to: Self.backgroundOpacityRange)
    suppressedBundleIdentifiers = Set(
      (defaults.stringArray(forKey: Key.suppressed) ?? [])
        .filter(Self.isPersistableBundleIdentifier)
        .sorted()
        .prefix(Self.maximumSuppressedSources)
    )
    automationPermissionPosture =
      defaults.string(forKey: Key.permissionPosture)
      .flatMap(AutomationPermissionPosture.init(rawValue:))
      ?? .notRequested
  }

  static func live() -> MediaPreferences {
    MediaPreferences(defaults: .standard)
  }

  func setMediaFirstEnabled(_ value: Bool) {
    update(\.isMediaFirstEnabled, value: value, key: Key.enabled)
  }

  func setPausesForOtherAudio(_ value: Bool) {
    update(\.pausesForOtherAudio, value: value, key: Key.pausesForOtherAudio)
  }

  func setPlaybackSource(_ value: MediaPlaybackSource) {
    update(\.playbackSource, value: value, key: Key.playbackSource, storedValue: value.rawValue)
  }

  func setPauseTimeout(_ value: MediaPauseTimeout) {
    update(\.pauseTimeout, value: value, key: Key.pauseTimeout, storedValue: value.rawValue)
  }

  func setScrollsLongTitles(_ value: Bool) {
    update(\.scrollsLongTitles, value: value, key: Key.scrollsLongTitles)
  }

  func setFocusesBrowserPlaybackTab(_ value: Bool) {
    update(\.focusesBrowserPlaybackTab, value: value, key: Key.focusesBrowserPlaybackTab)
  }

  func setQuickPeekEnabled(_ value: Bool) {
    update(\.isQuickPeekEnabled, value: value, key: Key.quickPeekEnabled)
  }

  func setQuickPeekDuration(_ value: TimeInterval) {
    update(
      \.quickPeekDuration,
      value: value.clamped(to: Self.quickPeekDurationRange),
      key: Key.quickPeekDuration
    )
  }

  func setHidesFrontmostSource(_ value: Bool) {
    update(\.hidesFrontmostSource, value: value, key: Key.frontmost)
  }

  func setExpansionTrigger(_ value: SurfaceExpansionTrigger) {
    update(
      \.expansionTrigger,
      value: value,
      key: Key.expansionTrigger,
      storedValue: value.rawValue
    )
  }

  func setArtworkTreatment(_ value: MediaArtworkTreatment) {
    update(
      \.artworkTreatment,
      value: value,
      key: Key.artworkTreatment,
      storedValue: value.rawValue
    )
  }

  func setShowsWaveform(_ value: Bool) {
    update(\.showsWaveform, value: value, key: Key.waveform)
  }

  func setUsesSoftArtworkTransition(_ value: Bool) {
    update(\.usesSoftArtworkTransition, value: value, key: Key.softArtworkTransition)
  }

  func setShowsMediaTitleExtras(_ value: Bool) {
    update(\.showsMediaTitleExtras, value: value, key: Key.titleExtras)
  }

  func setSecondaryAction(_ value: MediaSecondaryAction) {
    update(
      \.secondaryAction,
      value: value,
      key: Key.secondaryAction,
      storedValue: value.rawValue
    )
  }

  func setBackgroundOpacity(_ value: Double) {
    update(
      \.backgroundOpacity,
      value: value.clamped(to: Self.backgroundOpacityRange),
      key: Key.backgroundOpacity
    )
  }

  @discardableResult
  func setSuppressed(
    _ identifier: String?,
    isSuppressed: Bool
  ) -> Bool {
    guard let identifier,
      Self.isPersistableBundleIdentifier(identifier)
    else {
      return false
    }

    var updated = suppressedBundleIdentifiers
    if isSuppressed {
      guard
        updated.contains(identifier)
          || updated.count < Self.maximumSuppressedSources
      else {
        return false
      }
      updated.insert(identifier)
    } else {
      guard updated.remove(identifier) != nil else {
        return false
      }
    }
    guard updated != suppressedBundleIdentifiers else {
      return false
    }

    suppressedBundleIdentifiers = updated
    defaults.set(updated.sorted(), forKey: Key.suppressed)
    onChange?()
    return true
  }

  func setAutomationPermissionPosture(
    _ posture: AutomationPermissionPosture
  ) {
    update(
      \.automationPermissionPosture,
      value: posture,
      key: Key.permissionPosture,
      storedValue: posture.rawValue
    )
  }

  var sourcePolicy: MediaSourcePolicy {
    MediaSourcePolicy(
      isMediaFirstEnabled: isMediaFirstEnabled,
      hidesFrontmostSource: hidesFrontmostSource,
      suppressedBundleIdentifiers: suppressedBundleIdentifiers,
      source: playbackSource
    )
  }

  var appearance: MediaSurfaceAppearance {
    MediaSurfaceAppearance(
      artworkTreatment: artworkTreatment,
      showsWaveform: showsWaveform,
      usesSoftArtworkTransition: usesSoftArtworkTransition,
      showsMediaTitleExtras: showsMediaTitleExtras,
      secondaryAction: secondaryAction,
      backgroundOpacity: backgroundOpacity,
      scrollsLongTitles: scrollsLongTitles,
      focusesBrowserPlaybackTab: focusesBrowserPlaybackTab
    )
  }

  private func update<Value: Equatable>(
    _ keyPath: ReferenceWritableKeyPath<MediaPreferences, Value>,
    value: Value,
    key: String,
    storedValue: Any? = nil
  ) {
    guard self[keyPath: keyPath] != value else {
      return
    }
    self[keyPath: keyPath] = value
    defaults.set(storedValue ?? value, forKey: key)
    onChange?()
  }

  nonisolated static func isPersistableBundleIdentifier(
    _ identifier: String
  ) -> Bool {
    guard !identifier.isEmpty, identifier.utf8.count <= 255,
      identifier.contains(".")
    else {
      return false
    }
    return identifier.unicodeScalars.allSatisfy { scalar in
      CharacterSet.alphanumerics.contains(scalar)
        || scalar == "." || scalar == "-"
    }
  }
}
