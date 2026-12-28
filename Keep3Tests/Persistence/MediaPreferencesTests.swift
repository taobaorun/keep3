import XCTest

@testable import Keep3

@MainActor
final class MediaPreferencesTests: XCTestCase {
  func testInterruptionSettingDefaultsOnAndCanBeDisabledIndependently() {
    let defaults = makeDefaults()
    let preferences = MediaPreferences(defaults: defaults)
    XCTAssertTrue(preferences.pausesForOtherAudio)
    var changes = 0
    preferences.onChange = { changes += 1 }
    preferences.setPausesForOtherAudio(false)
    preferences.setPausesForOtherAudio(false)
    XCTAssertEqual(changes, 1)
    let restored = MediaPreferences(defaults: defaults)
    XCTAssertFalse(restored.pausesForOtherAudio)
    XCTAssertTrue(restored.isMediaFirstEnabled)
    restored.setPausesForOtherAudio(true)
    XCTAssertTrue(MediaPreferences(defaults: defaults).pausesForOtherAudio)
  }

  func testPlaybackChoicesPersistWithPrivateDefaultsAndStableFallbacks() {
    let defaults = makeDefaults()
    defaults.set("unsupported", forKey: "mediaPlaybackSource")
    defaults.set(-5, forKey: "mediaPauseTimeout")
    defaults.set("yes", forKey: "mediaFocusesBrowserPlaybackTab")
    let preferences = MediaPreferences(defaults: defaults)
    XCTAssertEqual(preferences.playbackSource, .automatic)
    XCTAssertEqual(preferences.pauseTimeout, .never)
    XCTAssertTrue(preferences.scrollsLongTitles)
    XCTAssertFalse(preferences.focusesBrowserPlaybackTab)
    preferences.setPlaybackSource(.music)
    preferences.setPauseTimeout(.thirtySeconds)
    preferences.setFocusesBrowserPlaybackTab(true)
    preferences.setScrollsLongTitles(false)
    let loaded = MediaPreferences(defaults: defaults)
    XCTAssertEqual(loaded.sourcePolicy.source, .music)
    XCTAssertEqual(loaded.pauseTimeout, .thirtySeconds)
    XCTAssertFalse(loaded.appearance.scrollsLongTitles)
    XCTAssertTrue(loaded.appearance.focusesBrowserPlaybackTab)
  }

  func testMediaFirstDefaultsOnAndSuppressionIsReversible() {
    let defaults = makeDefaults()
    let preferences = MediaPreferences(defaults: defaults)

    XCTAssertTrue(preferences.isMediaFirstEnabled)
    XCTAssertTrue(preferences.isQuickPeekEnabled)
    XCTAssertEqual(preferences.quickPeekDuration, 2)
    XCTAssertFalse(preferences.hidesFrontmostSource)
    XCTAssertEqual(preferences.expansionTrigger, .hover)
    XCTAssertEqual(preferences.artworkTreatment, .artwork)
    XCTAssertTrue(preferences.showsWaveform)
    XCTAssertFalse(preferences.usesSoftArtworkTransition)
    XCTAssertFalse(preferences.showsMediaTitleExtras)
    XCTAssertEqual(preferences.secondaryAction, .none)
    XCTAssertEqual(preferences.backgroundOpacity, 0.94)
    XCTAssertEqual(preferences.automationPermissionPosture, .notRequested)

    XCTAssertTrue(
      preferences.setSuppressed(
        "com.spotify.client",
        isSuppressed: true
      )
    )
    XCTAssertTrue(
      preferences.suppressedBundleIdentifiers.contains("com.spotify.client")
    )

    XCTAssertTrue(
      preferences.setSuppressed(
        "com.spotify.client",
        isSuppressed: false
      )
    )
    XCTAssertFalse(
      preferences.suppressedBundleIdentifiers.contains("com.spotify.client")
    )
  }

  func testSoftTransitionKeepsTheExistingCoverAnimationPreference() {
    let defaults = makeDefaults()
    defaults.set(true, forKey: "mediaShowsArtworkFlip")
    let preferences = MediaPreferences(defaults: defaults)
    XCTAssertTrue(preferences.appearance.usesSoftArtworkTransition)
    preferences.setUsesSoftArtworkTransition(false)
    XCTAssertFalse(defaults.bool(forKey: "mediaShowsArtworkFlip"))
  }

  func testAppearanceSettingsPersistAndOpacityIsBounded() {
    let defaults = makeDefaults()
    let preferences = MediaPreferences(defaults: defaults)

    preferences.setExpansionTrigger(.click)
    preferences.setArtworkTreatment(.monochrome)
    preferences.setShowsWaveform(false)
    preferences.setUsesSoftArtworkTransition(true)
    preferences.setShowsMediaTitleExtras(true)
    preferences.setSecondaryAction(.repeatOne)
    preferences.setBackgroundOpacity(9)

    let relaunched = MediaPreferences(defaults: defaults)
    XCTAssertEqual(relaunched.expansionTrigger, .click)
    XCTAssertEqual(relaunched.artworkTreatment, .monochrome)
    XCTAssertFalse(relaunched.showsWaveform)
    XCTAssertTrue(relaunched.usesSoftArtworkTransition)
    XCTAssertTrue(relaunched.showsMediaTitleExtras)
    XCTAssertEqual(relaunched.secondaryAction, .repeatOne)
    XCTAssertEqual(
      relaunched.backgroundOpacity,
      MediaPreferences.backgroundOpacityRange.upperBound
    )
    XCTAssertEqual(
      relaunched.appearance,
      MediaSurfaceAppearance(
        artworkTreatment: .monochrome,
        showsWaveform: false,
        usesSoftArtworkTransition: true,
        showsMediaTitleExtras: true,
        secondaryAction: .repeatOne,
        backgroundOpacity: 1
      )
    )
  }

  func testQuickPeekDurationIsClampedOnReadAndWrite() {
    let defaults = makeDefaults()
    defaults.set(99.0, forKey: "mediaQuickPeekDuration")
    let preferences = MediaPreferences(defaults: defaults)

    XCTAssertEqual(preferences.quickPeekDuration, 5)

    preferences.setQuickPeekDuration(-4)

    XCTAssertEqual(preferences.quickPeekDuration, 1)
    XCTAssertEqual(defaults.double(forKey: "mediaQuickPeekDuration"), 1)
  }

  func testStoredSuppressionIsBoundedValidatedAndPersistsPermissionPosture() {
    let defaults = makeDefaults()
    defaults.set(
      ["", "invalid value"] + (0..<40).map { "com.example.player\($0)" },
      forKey: "mediaSuppressedSources"
    )
    defaults.set("future-value", forKey: "mediaAutomationPermissionPosture")

    let preferences = MediaPreferences(defaults: defaults)

    XCTAssertEqual(preferences.suppressedBundleIdentifiers.count, 32)
    XCTAssertFalse(
      preferences.setSuppressed("", isSuppressed: true)
    )
    XCTAssertEqual(preferences.automationPermissionPosture, .notRequested)

    preferences.setAutomationPermissionPosture(.denied)
    let relaunched = MediaPreferences(defaults: defaults)

    XCTAssertEqual(relaunched.automationPermissionPosture, .denied)
    XCTAssertEqual(
      relaunched.suppressedBundleIdentifiers,
      preferences.suppressedBundleIdentifiers
    )
  }

  private func makeDefaults() -> UserDefaults {
    let suiteName = "MediaPreferencesTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
  }
}
