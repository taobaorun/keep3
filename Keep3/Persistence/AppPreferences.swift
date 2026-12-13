import Foundation

enum SurfaceExpansionTrigger: String, CaseIterable, Sendable {
  case hover
  case click
}

enum FocusItemSwitchEffect: String, CaseIterable, Sendable {
  case instant
  case cardFlip
}

enum NotchedWidth: String, CaseIterable {
  case compact
  case standard
  case wide

  func width(in range: ClosedRange<CGFloat>) -> CGFloat {
    switch self {
    case .compact: range.lowerBound
    case .standard: ((range.lowerBound + range.upperBound) / 2).rounded().clamped(to: range)
    case .wide: range.upperBound
    }
  }
}

@MainActor
final class AppPreferences: ObservableObject {
  @Published var offersGestureTour = false
  @Published var showsGestureTour = false
  private enum Key {
    static let didOpenEditor = "didOpenEditor"
    static let showsFocusTitle = "showsFocusTitle"
    static let notchedWidth = "notchedWidth"
    static let isAutomaticRotationEnabled = "isAutomaticRotationEnabled"
    static let currentFocusDuration = "currentFocusDuration"
    static let secondaryDuration = "secondaryDuration"
    static let expansionTrigger = "expansionTrigger"
    static let capsuleWidth = "capsuleWidth"
    static let backgroundOpacity = "backgroundOpacity"
    static let isCardMotionEnabled = "isCardMotionEnabled"
    static let itemSwitchEffect = "itemSwitchEffect"
  }

  static let capsuleWidthRange = SurfaceMetrics.focusCompactWidthRange
  static let backgroundOpacityRange = 0.78...1.0

  @Published private(set) var isAutomaticRotationEnabled: Bool
  @Published private(set) var currentFocusDuration: TimeInterval
  @Published private(set) var secondaryDuration: TimeInterval
  @Published private(set) var expansionTrigger: SurfaceExpansionTrigger
  @Published private(set) var capsuleWidth: Double
  @Published private(set) var showsFocusTitle: Bool
  @Published private(set) var notchedWidth: NotchedWidth
  @Published private(set) var backgroundOpacity: Double
  @Published private(set) var isCardMotionEnabled: Bool
  @Published private(set) var itemSwitchEffect: FocusItemSwitchEffect

  var onChange: (() -> Void)?

  let island: IslandPreferences
  private let defaults: UserDefaults

  init(defaults: UserDefaults) {
    self.defaults = defaults
    island = IslandPreferences(defaults: defaults)
    showsFocusTitle = defaults.object(forKey: Key.showsFocusTitle) as? Bool ?? true
    notchedWidth =
      defaults.string(forKey: Key.notchedWidth)
      .flatMap(NotchedWidth.init(rawValue:)) ?? .standard
    isAutomaticRotationEnabled =
      defaults.object(forKey: Key.isAutomaticRotationEnabled) as? Bool ?? true
    currentFocusDuration =
      (defaults.object(forKey: Key.currentFocusDuration) as? Double
      ?? RotationDurations.default.currentFocus).clamped(to: RotationDurations.currentFocusRange)
    secondaryDuration =
      (defaults.object(forKey: Key.secondaryDuration) as? Double
      ?? RotationDurations.default.secondary).clamped(to: RotationDurations.secondaryRange)
    expansionTrigger =
      defaults.string(forKey: Key.expansionTrigger)
      .flatMap(SurfaceExpansionTrigger.init(rawValue:)) ?? .hover
    capsuleWidth =
      (defaults.object(forKey: Key.capsuleWidth) as? Double ?? 280)
      .clamped(to: Self.capsuleWidthRange)
    backgroundOpacity =
      (defaults.object(forKey: Key.backgroundOpacity) as? Double ?? 0.94)
      .clamped(to: Self.backgroundOpacityRange)
    isCardMotionEnabled = defaults.object(forKey: Key.isCardMotionEnabled) as? Bool ?? true
    itemSwitchEffect =
      defaults.string(forKey: Key.itemSwitchEffect)
      .flatMap(FocusItemSwitchEffect.init(rawValue:)) ?? .instant
  }

  static func live() -> AppPreferences {
    AppPreferences(defaults: .standard)
  }

  func shouldOpenFirstCard(isNewDocument: Bool, backgroundLaunch: Bool) -> Bool {
    isNewDocument && !backgroundLaunch && !defaults.bool(forKey: Key.didOpenEditor)
  }

  func markEditorOpened() {
    defaults.set(true, forKey: Key.didOpenEditor)
  }

  func setShowsFocusTitle(_ visible: Bool) {
    update(\.showsFocusTitle, value: visible, key: Key.showsFocusTitle)
  }

  func setNotchedWidth(_ width: NotchedWidth) {
    update(\.notchedWidth, value: width, key: Key.notchedWidth, storedValue: width.rawValue)
  }

  func focusMetrics(
    on display: DisplayDescriptor?, contentClass: FocusExpandedContentClass = .supportingContent
  ) -> SurfaceMetrics {
    let range = display.flatMap { DisplayGeometry(descriptor: $0).focusWidthRange }
    return .focus(
      compactWidth: range.map { notchedWidth.width(in: $0) } ?? capsuleWidth,
      contentClass: contentClass, attached: range != nil)
  }

  var rotationDurations: RotationDurations {
    RotationDurations(
      currentFocus: currentFocusDuration,
      secondary: secondaryDuration
    )
  }

  func setAutomaticRotationEnabled(_ value: Bool) {
    update(
      \.isAutomaticRotationEnabled,
      value: value,
      key: Key.isAutomaticRotationEnabled
    )
  }

  func setCurrentFocusDuration(_ value: TimeInterval) {
    update(
      \.currentFocusDuration,
      value: value.clamped(to: RotationDurations.currentFocusRange),
      key: Key.currentFocusDuration
    )
  }

  func setSecondaryDuration(_ value: TimeInterval) {
    update(
      \.secondaryDuration,
      value: value.clamped(to: RotationDurations.secondaryRange),
      key: Key.secondaryDuration
    )
  }

  func setExpansionTrigger(_ value: SurfaceExpansionTrigger) {
    update(
      \.expansionTrigger,
      value: value,
      key: Key.expansionTrigger,
      storedValue: value.rawValue
    )
  }

  func setCapsuleWidth(_ value: Double) {
    update(
      \.capsuleWidth,
      value: value.clamped(to: Self.capsuleWidthRange),
      key: Key.capsuleWidth
    )
  }

  func setBackgroundOpacity(_ value: Double) {
    update(
      \.backgroundOpacity,
      value: value.clamped(to: Self.backgroundOpacityRange),
      key: Key.backgroundOpacity
    )
  }

  // The editor observes this directly. A card preference must not reset notch rotation.
  func setCardMotionEnabled(_ enabled: Bool) {
    guard isCardMotionEnabled != enabled else { return }
    isCardMotionEnabled = enabled
    defaults.set(enabled, forKey: Key.isCardMotionEnabled)
  }

  func setItemSwitchEffect(_ value: FocusItemSwitchEffect) {
    update(
      \.itemSwitchEffect,
      value: value,
      key: Key.itemSwitchEffect,
      storedValue: value.rawValue
    )
  }

  private func update<Value: Equatable>(
    _ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>,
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
}
