import XCTest

@testable import Keep3

@MainActor
final class AppPreferencesTests: XCTestCase {
  func testEffectiveWidthsMatchRealNotchedPreviewAndIndependentFloatingPreference() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)
    preferences.setCapsuleWidth(330)
    let notched = DisplayDescriptor(
      frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1079),
      safeAreaInsets: DisplayInsets(top: 32, left: 0, bottom: 0, right: 0),
      auxiliaryTopLeftArea: CGRect(x: 0, y: 1085, width: 771, height: 32),
      auxiliaryTopRightArea: CGRect(x: 956, y: 1085, width: 772, height: 32))
    let external = DisplayDescriptor(
      frame: notched.frame, visibleFrame: notched.visibleFrame, safeAreaInsets: .zero,
      auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
    XCTAssertNil(DisplayGeometry(descriptor: external).focusWidthRange)
    XCTAssertEqual(DisplayGeometry(descriptor: notched).focusWidthRange, 377...420)
    for (preset, width) in zip(NotchedWidth.allCases, [377.0, 399.0, 420.0]) {
      preferences.setNotchedWidth(preset)
      let geometry = DisplayGeometry(
        descriptor: notched, metrics: preferences.focusMetrics(on: notched))
      let compact = geometry.layout(level: .compact)
      XCTAssertEqual(compact.surfaceFrameInScreen.width, width)
      XCTAssertEqual(geometry.expandedFrame.width, width)
      XCTAssertEqual(
        compact.presentationStyle, .notchAttached(notchSize: CGSize(width: 185, height: 32)))
      let floating = DisplayGeometry(
        descriptor: external, metrics: preferences.focusMetrics(on: external))
      XCTAssertEqual(floating.compactFrame.width, 330)
      XCTAssertEqual(floating.expandedFrame.width, 362)
      XCTAssertEqual(floating.layout(level: .compact).presentationStyle, .floatingCapsule)
    }
  }

  func testFirstCardOnlyOpensOnceForAnInteractiveFreshStart() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)
    XCTAssertFalse(preferences.shouldOpenFirstCard(isNewDocument: true, backgroundLaunch: true))
    XCTAssertFalse(preferences.shouldOpenFirstCard(isNewDocument: false, backgroundLaunch: false))
    XCTAssertTrue(preferences.shouldOpenFirstCard(isNewDocument: true, backgroundLaunch: false))
    preferences.markEditorOpened()
    XCTAssertFalse(
      AppPreferences(defaults: defaults).shouldOpenFirstCard(
        isNewDocument: true, backgroundLaunch: false))
  }

  func testNotchedWidthAndVisibilitySurviveLaunchWithoutChangingExternalScreenWidth() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)
    XCTAssertTrue(preferences.showsFocusTitle)
    preferences.setCapsuleWidth(330)
    preferences.setNotchedWidth(.wide)
    preferences.setShowsFocusTitle(false)
    let reloaded = AppPreferences(defaults: defaults)
    XCTAssertEqual(reloaded.capsuleWidth, 330)
    XCTAssertEqual(reloaded.notchedWidth, .wide)
    XCTAssertFalse(reloaded.showsFocusTitle)
  }

  func testDefaultsMatchProductDecisions() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)

    XCTAssertTrue(preferences.isAutomaticRotationEnabled)
    XCTAssertEqual(preferences.currentFocusDuration, 30)
    XCTAssertEqual(preferences.secondaryDuration, 8)
    XCTAssertEqual(preferences.expansionTrigger, .hover)
    XCTAssertEqual(preferences.capsuleWidth, 280)
    XCTAssertEqual(preferences.backgroundOpacity, 0.94)
    XCTAssertEqual(preferences.itemSwitchEffect, .instant)
  }

  func testCardMotionPersistsIndependentlyOfNotchPresentation() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)
    XCTAssertTrue(preferences.isCardMotionEnabled)
    preferences.onChange = { XCTFail("Card motion must not reset notch rotation") }
    preferences.setCardMotionEnabled(false)
    let reloaded = AppPreferences(defaults: defaults)
    XCTAssertFalse(reloaded.isCardMotionEnabled)
    XCTAssertEqual(reloaded.itemSwitchEffect, .instant)
  }

  func testBehaviorValuesClampPersistAndEmitOneChangeEach() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)
    var changeCount = 0
    preferences.onChange = { changeCount += 1 }

    preferences.setAutomaticRotationEnabled(false)
    preferences.setCurrentFocusDuration(999)
    preferences.setSecondaryDuration(99)
    preferences.setExpansionTrigger(.click)
    preferences.setItemSwitchEffect(.cardFlip)

    XCTAssertFalse(preferences.isAutomaticRotationEnabled)
    XCTAssertEqual(preferences.currentFocusDuration, 600)
    XCTAssertEqual(preferences.secondaryDuration, 30)
    XCTAssertEqual(preferences.expansionTrigger, .click)
    XCTAssertEqual(preferences.itemSwitchEffect, .cardFlip)
    XCTAssertEqual(changeCount, 5)

    let reloaded = AppPreferences(defaults: defaults)
    XCTAssertFalse(reloaded.isAutomaticRotationEnabled)
    XCTAssertEqual(reloaded.currentFocusDuration, 600)
    XCTAssertEqual(reloaded.secondaryDuration, 30)
    XCTAssertEqual(reloaded.expansionTrigger, .click)
    XCTAssertEqual(reloaded.itemSwitchEffect, .cardFlip)
  }

  func testAppearanceValuesClampAndPersist() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let preferences = AppPreferences(defaults: defaults)

    preferences.setCapsuleWidth(100)
    preferences.setBackgroundOpacity(0.1)

    let reloaded = AppPreferences(defaults: defaults)
    XCTAssertEqual(reloaded.capsuleWidth, 240)
    XCTAssertEqual(reloaded.backgroundOpacity, 0.78)
  }

  func testInvalidStoredEnumsFallBackWithoutChangingOtherValues() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("unknown-trigger", forKey: "expansionTrigger")
    defaults.set("carousel", forKey: "itemSwitchEffect")
    defaults.set(360, forKey: "capsuleWidth")

    let preferences = AppPreferences(defaults: defaults)

    XCTAssertEqual(preferences.expansionTrigger, .hover)
    XCTAssertEqual(preferences.itemSwitchEffect, .instant)
    XCTAssertEqual(preferences.capsuleWidth, 360)
  }

  func testSurfaceAppearanceKeepsConfiguredOpacityAndSwitchEffect() {
    let appearance = SurfaceAppearance(
      backgroundOpacity: 0.78,
      itemSwitchEffect: .cardFlip
    )
    XCTAssertEqual(appearance.backgroundOpacity, 0.78)
    XCTAssertEqual(appearance.itemSwitchEffect, .cardFlip)
  }

  func testItemSwitchTransitionOnlyRunsCardFlipInCompactLevel() {
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .instant,
        level: .compact,
        reduceMotion: false
      ),
      .instant
    )
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .cardFlip,
        level: .compact,
        reduceMotion: false
      ),
      .cardFlip(duration: 0.22)
    )
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .cardFlip,
        level: .compact,
        reduceMotion: true
      ),
      .crossfade(duration: 0.12)
    )
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .cardFlip,
        level: .expanded,
        reduceMotion: false
      ),
      .instant
    )
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .cardFlip,
        level: .hardware,
        reduceMotion: false
      ),
      .instant
    )
    XCTAssertEqual(
      FocusItemSwitchTransition.resolve(
        effect: .cardFlip,
        level: .compact,
        reduceMotion: false,
        keyboardNavigationActive: true
      ),
      .instant
    )
  }

  func testSettingsCategoriesPreserveVisualOrderAndExposeEventEntries() {
    XCTAssertEqual(
      SettingsCategory.allCases.map(\.title),
      ["通用", "屏幕顶部", "菜单栏收纳", "交互", "正在播放", "日历", "系统提示", "设备与电量", "声音", "锁屏与天气", "使用指南", "权限中心"])
    XCTAssertEqual(
      SettingsCategory.allCases,
      [
        .general,
        .focusSurface,
        .menuBar,
        .interaction,
        .media,
        .calendar,
        .systemAlerts,
        .devices,
        .sound,
        .lockScreen,
        .guide,
        .permissions,
      ]
    )
  }

  private func makeDefaults() -> (UserDefaults, String) {
    let suiteName = "Keep3Tests.AppPreferences.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
  }
}
