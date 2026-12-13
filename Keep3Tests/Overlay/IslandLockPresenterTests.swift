import AppKit
import XCTest

@testable import Keep3

@MainActor
final class IslandLockPresenterTests: XCTestCase {
  private final class Clock: AppTimerScheduling {
    final class Token: AppTimerCancellation { func cancel() {} }
    var calls: [(TimeInterval, @MainActor () -> Void)] = []
    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
      -> any AppTimerCancellation
    {
      calls.append((delay, action))
      return Token()
    }
    func fire(_ index: Int) {
      guard calls.indices.contains(index) else {
        XCTFail("Missing delay at \(index)")
        return
      }
      calls[index].1()
    }
  }

  private final class Windows: IslandLockDisplaying {
    var active: IslandLockSummary?
    var displays: [(IslandDisplayMode, Bool)] = []
    var notice: IslandNotice?
    var backdropRequests = 0
    func adaptBackdrop() { backdropRequests += 1 }
    var lastOptions: IslandOptions?
    var offsets: [CGPoint] = []
    var count = 1
    var visibleCount = 1
    var placement: IslandLockPlacement = .grouped
    func show(_ summary: IslandLockSummary, options: IslandOptions, preview: Bool) -> Int {
      active = summary
      lastOptions = options
      displays.append((options.displayMode, preview))
      return count
    }
    func updatePlayback(_ track: IslandLockTrack?) { active?.playback = track }
    func updateNotice(_ next: IslandNotice?) { notice = next }
    func updateStatus(_ items: [IslandLockSummary.Item]) { active?.items = items }
    func movePreview(_ options: IslandOptions) {
      offsets.append(CGPoint(x: options.lockPlayerX, y: options.lockPlayerY))
    }
    func hide() {
      active = nil
      notice = nil
    }
  }

  private final class Console {
    var confirmed = true
    var holds: [TimeInterval] = []
    var releases = 0
  }

  @MainActor
  private final class Session {
    let console = Console()
    let clock = Clock()
    let windows = Windows()
    let presenter: IslandLockPresenter
    var preferences = IslandOptions()
    var snapshot: IslandLockSummary? = .init(items: [
      .init(symbol: "battery.100percent", text: "87%")
    ])
    var reports: [String?] = []
    var captures = 0
    var changes: [Bool] = []

    init() {
      let console = self.console
      presenter = IslandLockPresenter(
        windows: windows, clock: clock,
        hold: .init { duration in
          console.holds.append(duration)
          return { console.releases += 1 }
        },
        sessionLocked: { console.confirmed })
      preferences.lockWidgets = true
      presenter.options = { [weak self] in self?.preferences ?? .init() }
      presenter.capture = { [weak self] in
        self?.captures += 1
        return self?.snapshot
      }
      presenter.onStatus = { [weak self] in self?.reports.append($0) }
      presenter.onLockChanged = { [weak self] in self?.changes.append($0) }
    }
  }

  func testLockedAndPreviewWindowsHaveSeparateDisplayPoliciesAndNeverTakeInput() {
    // Never order a real lock panel onscreen from a test.
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    for preview in [true, false] {
      let panel = IslandLockPanel(screenFrame: screen, preview: preview)
      defer { panel.clear() }
      XCTAssertFalse(panel.isVisible)
      XCTAssertEqual(panel.canBecomeVisibleWithoutLogin, !preview)
      XCTAssertTrue(panel.ignoresMouseEvents)
      XCTAssertFalse(panel.canBecomeMain)
      XCTAssertFalse(panel.canBecomeKey)
      XCTAssertFalse(panel.hidesOnDeactivate)
      XCTAssertEqual(panel.sharingType, .none)
      XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
      XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
      if preview {
        XCTAssertEqual(panel.level, .statusBar)
      } else {
        XCTAssertEqual(panel.level.rawValue, Int(CGShieldingWindowLevel()))
        XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.screenSaver.rawValue)
      }
    }
  }

  func testCuesFollowConfirmedTransitionsOnlyOnceAndNeverFireForPreviewOrWake() {
    let s = Session()
    let p = s.presenter
    var cues: [IslandLockCue] = []
    p.onTransition = { cues.append($0) }
    var previews: [Bool] = []
    p.onPreviewChanged = { [weak p] in previews.append(p?.isPreviewing == true) }
    p.preview(.demo(options: s.preferences), options: s.preferences)
    XCTAssertTrue(cues.isEmpty)
    p.setLocked(true)
    XCTAssertEqual(previews, [true, false])
    s.clock.fire(0)
    s.windows.placement = .waiting
    s.windows.count = 0
    s.clock.fire(1)
    XCTAssertTrue(cues.isEmpty)
    s.windows.placement = .grouped
    s.windows.count = 1
    s.clock.fire(2)
    p.setLocked(true)
    p.refreshDisplays()
    s.clock.fire(s.clock.calls.count - 1)
    p.setDisplayAvailable(false)
    p.setDisplayAvailable(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(cues, [.lock])
    p.setLocked(false)
    p.setLocked(false)
    XCTAssertEqual(cues, [.lock, .unlock])
    p.setLocked(true)
    p.setLocked(false)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(cues, [.lock, .unlock])
  }

  @MainActor
  private final class Authorization: IslandWeatherAuthorizing {
    var state: IslandLocationAccess = .allowed
    var onChange: (() -> Void)?
  }

  func testLockedWeatherRevokesAcrossSleepAndScreenSaver() async throws {
    for scenario in 0..<4 {
      let s = Session()
      let permission = Authorization()
      s.preferences.lockWeather = true
      s.preferences.weatherEnabled = true
      s.preferences.automaticWeatherLocation = true
      s.preferences.lockScreenSaver = true
      let provider = IslandForecastSource(authorization: permission)
      provider.loadNearby = {
        IslandForecast(city: "附近", temperature: 13, code: 1, sunrise: nil, sunset: nil, rain: nil)
      }
      var report: String?
      provider.onUpdate = { text, _ in report = text }
      provider.onRevoke = { [weak presenter = s.presenter] in presenter?.removeWeather() }
      provider.configure(s.preferences)
      for _ in 0..<20 where report == nil { try await Task.sleep(for: .milliseconds(5)) }
      let weather = try XCTUnwrap(report)
      s.snapshot = .init(items: [
        .init(symbol: "bolt", text: "80%", field: .battery),
        .init(symbol: "cloud", text: weather, field: .weather),
      ])
      let p = s.presenter
      p.canShowNearbyWeather = { [weak provider] in provider?.canShowNearby == true }
      if scenario == 2 {
        p.setLocked(true)
        s.clock.fire(0)
        p.setScreenSaver(true)
        s.clock.fire(s.clock.calls.count - 1)
        XCTAssertEqual(s.windows.active?.items.count, 2)
      } else {
        p.setDisplayAvailable(false)
      }
      XCTAssertTrue(p.shouldWatchWeatherPermission)
      provider.stop(keepingLockPermission: p.shouldWatchWeatherPermission)
      if scenario == 1 { p.setLocked(true) }
      permission.state = .denied
      if scenario != 3 { permission.onChange?() }
      if scenario == 0 || scenario == 3 { p.setLocked(true) }
      if scenario != 2 {
        p.setDisplayAvailable(true)
        s.clock.fire(s.clock.calls.count - 1)
      }
      XCTAssertEqual(s.windows.active?.items.map(\.text), ["80%"], "scenario \(scenario)")
      p.setLocked(false)
      provider.stop()
    }
  }

  func testNearbyAuthorizationRevocationRemovesOnlyWeatherFromLiveCard() {
    let session = Session()
    session.preferences.weatherEnabled = true
    session.preferences.automaticWeatherLocation = true
    session.preferences.lockWeather = true
    session.presenter.canShowNearbyWeather = { true }
    session.snapshot = .init(items: [
      .init(symbol: "bolt", text: "67%", field: .battery),
      .init(symbol: "cloud", text: "附近 26°", field: .weather),
    ])
    session.presenter.setLocked(true)
    session.clock.fire(0)
    XCTAssertEqual(session.windows.active?.items.count, 2)
    session.presenter.removeWeather()
    XCTAssertEqual(session.windows.active?.items.map(\.text), ["67%"])
    session.presenter.updateStatus(.init(power: .init(level: 75, external: false, lowPower: false)))
    XCTAssertEqual(session.windows.active?.items.map(\.text), ["75%"])
    session.presenter.setLocked(false)
    XCTAssertNil(session.windows.active)
  }

  func testLockPlayerOnlyUpdatesTheApprovedCardWhilePresented() throws {
    let s = Session()
    s.preferences.lockPlayer = true
    s.snapshot = .init(playback: .init(title: "Song A"))
    s.presenter.setLocked(true)
    s.clock.fire(0)
    let next = IslandLockTrack(
      title: "Song B", artist: "Artist", artwork: Data([1, 2]),
      duration: 100, elapsed: 12)
    s.presenter.updatePlayback(next)
    let active = try XCTUnwrap(s.windows.active?.playback)
    XCTAssertEqual(active.title, "Song B")
    XCTAssertNil(active.artist)
    XCTAssertNil(active.artwork)
    XCTAssertEqual(s.windows.displays.count, 1)
    s.presenter.updatePlayback(nil)
    XCTAssertNil(s.windows.active?.playback)
    s.presenter.updatePlayback(next)
    XCTAssertEqual(s.windows.active?.playback?.title, "Song B")
    s.presenter.setLocked(false)
    s.presenter.updatePlayback(next)
    XCTAssertNil(s.windows.active)
    s.snapshot = .init(items: [.init(symbol: "moon", text: "Focus")])
    s.presenter.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    s.presenter.updatePlayback(next)
    XCTAssertNil(s.windows.active?.playback)
  }

  func testPlaybackGapDuringLockDoesNotAbandonApprovedSource() {
    let s = Session()
    s.preferences.lockPlayer = true
    s.snapshot = .init(playback: .init(title: "First"))
    s.presenter.setLocked(true)
    s.presenter.updatePlayback(nil)
    s.clock.fire(0)
    XCTAssertNil(s.windows.active?.playback)
    XCTAssertEqual(s.windows.active?.awaitingTrack, true)
    s.presenter.updatePlayback(.init(title: "Second"))
    XCTAssertEqual(s.windows.active?.playback?.title, "Second")
  }

  func testSelectedCuesCanPlayWithoutStatusFieldsAfterSessionConfirmation() {
    let s = Session()
    s.preferences.lockGlyph = false
    s.preferences.unlockSound = true
    s.snapshot = .init()
    s.windows.count = 0
    s.windows.placement = .waiting
    var sounds: [IslandLockCue] = []
    s.presenter.onTransition = { [weak s] cue in
      if let s, cue.enabled(in: s.preferences) { sounds.append(cue) }
    }
    s.presenter.setLocked(true)
    s.clock.fire(0)
    s.presenter.setLocked(false)
    XCTAssertTrue(sounds.isEmpty)
    s.windows.placement = .inactive
    s.presenter.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    s.presenter.setLocked(false)
    XCTAssertEqual(sounds, [.unlock])
  }

  func testDesktopPreviewCannotAttachToTheLockWidgetGroup() {
    let preview = IslandLockPanel(
      screenFrame: .init(x: 0, y: 0, width: 1440, height: 900), preview: true)
    defer { preview.clear() }
    XCTAssertNil(IslandLockWidgetGroup(panels: []))
    XCTAssertNil(IslandLockWidgetGroup(panels: [preview]))
    XCTAssertFalse(preview.isVisible)
  }

  func testOnlyLockedActiveConsoleMayShowTheWidget() {
    let console = kCGSessionOnConsoleKey as String
    let locked = "CGSSessionScreenIsLocked"
    XCTAssertFalse(IslandLockPlacement.permitsWidget(session: nil))
    XCTAssertFalse(IslandLockPlacement.permitsWidget(session: [:]))
    XCTAssertFalse(IslandLockPlacement.permitsWidget(session: [console: true]))
    XCTAssertFalse(IslandLockPlacement.permitsWidget(session: [console: true, locked: false]))
    XCTAssertFalse(IslandLockPlacement.permitsWidget(session: [console: false, locked: true]))
    XCTAssertFalse(
      IslandLockPlacement.permitsWidget(session: [
        console: true, locked: true, kCGSessionLoginDoneKey as String: false,
      ]))
    XCTAssertFalse(
      IslandLockPlacement.permitsWidget(session: [
        console: true, locked: true, kCGSessionUserIDKey as String: NSNumber(value: getuid() &+ 1),
      ]))
    XCTAssertTrue(IslandLockPlacement.permitsWidget(session: [console: true, locked: true]))
  }

  func testLockConfirmationRetriesOnceAndUnlockCancelsTheRetry() {
    let session = Session()
    session.windows.placement = .waiting
    session.windows.count = 0
    session.presenter.setLocked(true)
    session.clock.fire(0)
    session.clock.fire(1)
    XCTAssertEqual(session.clock.calls.count, 2)
    XCTAssertTrue(session.reports.compactMap { $0 }.last?.contains("未确认当前用户") == true)
    session.presenter.setLocked(false)
    session.presenter.setLocked(true)
    session.clock.fire(2)
    session.presenter.setLocked(false)
    session.clock.fire(3)
    XCTAssertEqual(session.windows.displays.count, 3)
    XCTAssertNil(session.windows.active)
  }

  func testMissingWidgetSpaceDoesNotClaimSuccessfulPlacement() {
    for placement in [IslandLockPlacement.standalone, .unconfirmed] {
      let session = Session()
      session.windows.placement = placement
      session.presenter.setLocked(true)
      session.clock.fire(0)
      session.clock.fire(1)
      let message = session.reports.compactMap { $0 }.last
      XCTAssertTrue(message?.contains("空间") == true)
      XCTAssertFalse(message?.contains("窗口可见") == true)
    }
  }

  func testOwnEmptyWidgetCanJoinAndLeaveItsGroupWithoutOrderingAWindow() throws {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let panel = IslandLockPanel(screenFrame: screen, preview: false)
    defer { panel.clear() }
    XCTAssertFalse(panel.isVisible)
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertGreaterThan(panel.windowNumber, 0)
    guard let group = IslandLockWidgetGroup(panels: [panel]) else {
      throw XCTSkip("The optional display-group framework is unavailable")
    }
    defer { group.finish() }
    XCTAssertFalse(panel.isVisible)
    guard let confirmed = group.membershipConfirmed else {
      throw XCTSkip("This system does not report widget display-group membership")
    }
    XCTAssertTrue(confirmed)
    group.finish()
    group.finish()
    XCTAssertEqual(group.membershipConfirmed, false)
    XCTAssertFalse(panel.isVisible)
  }

  func testWidgetFitsBelowClockWithoutCoveringLowerScreenOnSelectedDisplay() {
    for screen in [
      CGRect(x: 0, y: 0, width: 1728, height: 1117),
      CGRect(x: -1920, y: 37, width: 1920, height: 1080),
      CGRect(x: 0, y: -480, width: 620, height: 480),
      CGRect(x: -370, y: 1080, width: 370, height: 860),
    ] {
      let frame = IslandLockPanel.placement(on: screen)
      XCTAssertTrue(screen.contains(frame))
      XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.5)
      XCTAssertGreaterThan(screen.maxY - frame.maxY, screen.height * 0.18)
      XCTAssertGreaterThan(frame.minY, screen.midY)
    }
  }

  func testLockDefersUntilSpaceSettlesThenDuplicateDoesNotHidePanel() {
    let session = Session()
    let presenter = session.presenter
    let expected = session.snapshot
    presenter.onLockChanged = { [weak session] in
      session?.changes.append($0)
      session?.snapshot = nil
    }
    presenter.setLocked(true)
    presenter.setLocked(true)
    XCTAssertEqual(session.changes, [true])
    XCTAssertEqual(session.captures, 1)
    XCTAssertNil(session.windows.active)
    XCTAssertEqual(session.clock.calls.count, 1)
    session.clock.fire(0)
    XCTAssertEqual(session.windows.active, expected)
    presenter.setLocked(true)
    XCTAssertEqual(session.windows.active, expected)
    XCTAssertEqual(session.windows.displays.count, 1)
    XCTAssertEqual(session.windows.displays.first?.1, false)
    presenter.setLocked(false)
    presenter.setLocked(false)
    XCTAssertEqual(session.changes, [true, false])
    XCTAssertNil(session.windows.active)
  }

  func testFastUnlockAndNewLockCannotRenderOldSnapshot() {
    let session = Session()
    let p = session.presenter
    p.setLocked(true)
    p.setLocked(false)
    session.clock.fire(0)
    XCTAssertTrue(session.windows.displays.isEmpty)
    session.snapshot = .init(playback: .init(title: "Second"))
    p.setLocked(true)
    session.clock.fire(0)
    XCTAssertNil(session.windows.active)
    session.clock.fire(1)
    XCTAssertEqual(session.windows.active?.playback?.title, "Second")
    p.stop()
    session.clock.fire(1)
    XCTAssertFalse(p.isLocked)
    XCTAssertNil(session.windows.active)
  }

  func testSleepCanPrecedeOrFollowLockAndOnlyAnActiveDisplayCanResume() {
    for lockFirst in [true, false] {
      let session = Session()
      let p = session.presenter
      let saved = session.snapshot
      let availability = DisplayLifecycleCoordinator(
        onRefresh: { p.refreshDisplays() },
        onDeactivate: { p.setDisplayAvailable(false) },
        onActivate: { p.setDisplayAvailable(true) })
      if lockFirst {
        p.setLocked(true)
        session.clock.fire(0)
        XCTAssertNotNil(session.windows.active)
      }
      availability.handle(.screensSlept)
      session.snapshot = nil
      if !lockFirst { p.setLocked(true) }
      availability.handle(.sessionResigned)
      availability.handle(.screensWoke)
      XCTAssertFalse(availability.isAvailable)
      XCTAssertNil(session.windows.active)
      availability.handle(.sessionBecameActive)
      XCTAssertTrue(availability.isAvailable)
      XCTAssertEqual(session.captures, 1)
      session.clock.fire(session.clock.calls.count - 1)
      XCTAssertEqual(session.windows.active, saved)
      availability.handle(.willSleep)
      p.setLocked(false)
      availability.handle(.didWake)
      session.clock.fire(session.clock.calls.count - 1)
      XCTAssertNil(session.windows.active)
    }
  }

  func testActiveSpaceOrMonitorChangeReplacesStalePresentationOnlyWhileLocked() {
    let session = Session()
    let p = session.presenter
    p.setLocked(true)
    session.preferences.displayMode = .all
    p.refreshDisplays()
    session.clock.fire(0)
    XCTAssertNil(session.windows.active)
    session.clock.fire(1)
    XCTAssertEqual(session.windows.displays.first?.0, .all)
    p.refreshDisplays()
    p.setLocked(false)
    session.clock.fire(2)
    session.clock.fire(3)
    p.refreshDisplays()
    XCTAssertEqual(session.windows.displays.count, 1)
    XCTAssertNil(session.windows.active)
  }

  func testPreviewTimeoutCannotCloseLockOrLeaveAWidgetAfterUnlock() {
    let session = Session()
    let p = session.presenter
    let sample = IslandLockSummary(playback: .init(title: "Example"))
    p.preview(sample, options: session.preferences)
    XCTAssertEqual(session.clock.calls.first?.0, 4)
    XCTAssertEqual(session.windows.active, sample)
    p.setLocked(true)
    XCTAssertNil(session.windows.active)
    session.clock.fire(1)
    session.clock.fire(0)
    p.preview(sample, options: session.preferences)
    XCTAssertEqual(session.windows.active, session.snapshot)
    XCTAssertEqual(session.windows.displays.map { $0.1 }, [true, false])
    p.setLocked(false)
    XCTAssertNil(session.windows.active)
  }

  func testOffsetsMoveLivePreviewWithoutReplacingItsPlayerOrAffectingALock() {
    let s = Session()
    let p = s.presenter
    let original = s.preferences
    p.preview(.init(playback: .demo()), options: original)
    s.preferences.lockPlayerX = 60
    s.preferences.lockPlayerY = -48
    XCTAssertTrue(s.preferences.changedOnlyLockPosition(from: original))
    p.repositionPreview(s.preferences)
    XCTAssertEqual(s.windows.offsets, [.init(x: 60, y: -48)])
    XCTAssertEqual(s.windows.displays.count, 1)
    s.clock.fire(0)
    XCTAssertTrue(p.isPreviewing)
    s.preferences.lockWidgets = false
    XCTAssertFalse(s.preferences.changedOnlyLockPosition(from: original))
    p.setLocked(true)
    p.repositionPreview(original)
    s.clock.fire(1)
    XCTAssertFalse(p.isPreviewing)
    XCTAssertEqual(s.windows.offsets.count, 1)
  }

  func testDisabledNeverReadsContentAndRevokedFieldsCancelPendingWork() {
    let session = Session()
    let p = session.presenter
    session.preferences.lockWidgets = false
    p.setLocked(true)
    XCTAssertTrue(session.clock.calls.isEmpty)
    XCTAssertEqual(session.captures, 0)
    XCTAssertEqual(session.changes, [true])
    p.setLocked(false)
    session.preferences.lockWidgets = true
    p.setLocked(true)
    session.preferences.lockBattery = false
    p.clearContent()
    session.clock.fire(0)
    XCTAssertTrue(session.windows.displays.isEmpty)
    p.refreshDisplays()
    XCTAssertNil(session.windows.active)
  }

  func testNoEligibleItemsExplainedWithoutPresentingAnything() {
    let session = Session()
    session.snapshot = nil
    session.presenter.setLocked(true)
    XCTAssertTrue(session.windows.displays.isEmpty)
    XCTAssertTrue(session.clock.calls.isEmpty)
    XCTAssertTrue(session.reports.compactMap { $0 }.last?.contains("没有可显示") == true)
  }

  func testVisibilityIsCheckedAfterOrderingWithoutRecordingWidgetContent() {
    for visible in [0, 1] {
      let session = Session()
      session.snapshot = .init(playback: .init(title: "Selected song"))
      session.windows.visibleCount = visible
      session.presenter.setLocked(true)
      session.clock.fire(0)
      XCTAssertTrue(session.reports.compactMap { $0 }.last?.contains("提交") == true)
      session.clock.fire(1)
      let status = session.reports.compactMap { $0 }.last
      XCTAssertTrue(status?.contains(visible > 0 ? "1 个组件窗口可见" : "未报告窗口可见") == true)
      XCTAssertFalse(session.reports.compactMap { $0 }.contains { $0.contains("Selected song") })
    }
  }

  func testOldVisibilityCheckCannotOverwriteANewerLockReport() {
    let session = Session()
    session.presenter.setLocked(true)
    session.clock.fire(0)
    session.presenter.setLocked(false)
    session.snapshot = nil
    session.presenter.setLocked(true)
    session.clock.fire(1)
    XCTAssertTrue(session.reports.compactMap { $0 }.last?.contains("没有可显示") == true)
  }

  func testPausedTimeoutDoesNotSlideWithRepeatedMetadataOrVolumeChanges() throws {
    let s = Session()
    s.preferences.lockPlayer = true
    s.preferences.lockControls = true
    s.preferences.lockPauseSeconds = 15
    let controls = IslandLockControls.example()
    let playing = IslandLockTrack(title: "Sample", controls: controls)
    var paused = playing
    paused.playing = false
    let request = IslandLockRequest(token: controls.token, action: .toggle)
    s.snapshot = .init(playback: playing)
    s.presenter.setLocked(true)
    s.clock.fire(0)
    XCTAssertTrue(s.presenter.accepts(request))
    s.presenter.updatePlayback(paused)
    let timeout = s.clock.calls.count - 1
    XCTAssertEqual(s.clock.calls[timeout].0, 15)
    paused.controls?.volume = 0.2
    s.presenter.updatePlayback(paused)
    XCTAssertEqual(s.clock.calls.count - 1, timeout)
    s.clock.fire(timeout)
    XCTAssertNil(s.windows.active?.playback)
    XCTAssertFalse(s.presenter.accepts(request))
    s.presenter.updatePlayback(paused)
    XCTAssertNil(s.windows.active?.playback)
    s.presenter.updatePlayback(playing)
    XCTAssertEqual(s.windows.active?.playback?.title, "Sample")
    s.presenter.updatePlayback(paused)
    let cancelled = s.clock.calls.count - 1
    s.presenter.updatePlayback(playing)
    s.clock.fire(cancelled)
    XCTAssertTrue(s.presenter.accepts(request))
    s.presenter.setLocked(false)
    s.clock.fire(timeout)
    XCTAssertNil(s.windows.active)
  }

  func testIdleExpiryTracksRateAndCannotHideNextTrackOrLiveAudio() {
    let s = Session()
    s.preferences.lockPlayer = true
    s.preferences.lockPauseSeconds = 60
    let at = Date()
    let playing = IslandLockTrack(
      title: "One", duration: 200, elapsed: 140, sampledAt: at, rate: 2)
    s.snapshot = .init(playback: playing)
    s.presenter.setLocked(true)
    s.clock.fire(0)
    s.presenter.updatePlayback(playing)
    let first = s.clock.calls.count - 1
    XCTAssertEqual(s.clock.calls[first].0, 90, accuracy: 1)
    s.presenter.updatePlayback(playing)
    XCTAssertEqual(first, s.clock.calls.count - 1)
    let next = IslandLockTrack(title: "Two", duration: 30, elapsed: 30)
    s.presenter.updatePlayback(next)
    let second = s.clock.calls.count - 1
    XCTAssertEqual(s.clock.calls[second].0, 60)
    s.clock.fire(first)
    XCTAssertEqual(s.windows.active?.playback?.title, "Two")
    s.clock.fire(second)
    XCTAssertNil(s.windows.active?.playback)
    s.presenter.updatePlayback(next)
    XCTAssertNil(s.windows.active?.playback)
    s.presenter.updatePlayback(.init(title: "Live"))
    XCTAssertEqual(s.windows.active?.playback?.title, "Live")
    XCTAssertEqual(second, s.clock.calls.count - 1)
  }

  func testChangedConsoleDuringPlacementCannotStartHoldOrInput() {
    let s = Session()
    s.preferences.lockAwakeMinutes = 15
    s.preferences.lockNoticePower = true
    s.console.confirmed = false
    s.presenter.setLocked(true)
    s.clock.fire(0)
    s.clock.fire(1)
    XCTAssertNil(s.windows.active)
    XCTAssertTrue(s.console.holds.isEmpty)
    XCTAssertFalse(s.presenter.showNotice(.lowPower(true), focused: false))
    XCTAssertTrue(s.reports.compactMap { $0 }.last?.contains("未确认") == true)
  }

  func testLockedNoticesHonorSessionFocusPrivacyAndExpiredTimers() {
    let s = Session()
    s.preferences.lockNoticeDevices = true
    s.preferences.lockNoticeVolume = true
    let p = s.presenter
    XCTAssertFalse(p.showNotice(.connected("Private"), focused: false))
    p.setLocked(true)
    XCTAssertFalse(p.showNotice(.connected("Private"), focused: false))
    s.clock.fire(0)
    XCTAssertFalse(p.showNotice(.connected("Private"), focused: true))
    XCTAssertFalse(p.showNotice(.brightness(30), focused: false))
    XCTAssertTrue(p.showNotice(.connected("Private"), focused: false))
    XCTAssertEqual(s.windows.notice, .connected("音频设备"))
    let old = s.clock.calls.count - 1
    XCTAssertTrue(p.showNotice(.volume(level: 20, muted: false), focused: false))
    s.clock.fire(old)
    XCTAssertEqual(s.windows.notice, .volume(level: 20, muted: false))
    s.clock.fire(old + 1)
    XCTAssertNil(s.windows.notice)
    s.console.confirmed = false
    XCTAssertFalse(p.showNotice(.volume(level: 75, muted: false), focused: false))
    s.console.confirmed = true
    XCTAssertTrue(p.showNotice(.connected("Private"), focused: false))
    p.setLocked(false)
    XCTAssertNil(s.windows.notice)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertNil(s.windows.active)
  }

  func testSaverIsOffByDefaultAndRequiresALockEvenWhenEnabled() {
    let s = Session()
    s.preferences.lockPlayer = true
    s.preferences.lockControls = true
    s.preferences.lockAwakeMinutes = 5
    s.preferences.lockNoticePower = true
    let controls = IslandLockControls.example()
    s.snapshot = .init(playback: .init(title: "Example", controls: controls))
    let request = IslandLockRequest(token: controls.token, action: .toggle)
    let p = s.presenter
    p.setScreenSaver(true)
    p.preview(.demo(options: s.preferences), options: s.preferences)
    XCTAssertTrue(s.clock.calls.isEmpty)
    p.setLocked(true)
    XCTAssertTrue(s.clock.calls.isEmpty)
    XCTAssertFalse(p.accepts(request))
    p.setScreenSaver(false)
    s.clock.fire(0)
    XCTAssertTrue(p.accepts(request))
    XCTAssertEqual(s.console.holds, [300])
    s.preferences.lockScreenSaver = true
    p.setScreenSaver(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.windows.active?.playback?.title, "Example")
    XCTAssertNil(s.windows.active?.playback?.controls)
    XCTAssertFalse(s.windows.lastOptions?.lockControls == true)
    XCTAssertFalse(p.accepts(request))
    XCTAssertFalse(p.showNotice(.charging(90), focused: false))
    XCTAssertEqual(s.console.releases, 1)
    p.setLocked(false)
    XCTAssertNil(s.windows.active)
    p.setScreenSaver(false)
    p.setScreenSaver(true)
    XCTAssertNil(s.windows.active)
  }

  func testPowerHoldIsBoundedOncePerConfirmedLockAndReleasesOnEarlyExit() {
    let s = Session()
    let p = s.presenter
    s.preferences.lockAwakeMinutes = 30
    p.preview(.demo(options: s.preferences), options: s.preferences)
    XCTAssertTrue(s.console.holds.isEmpty)
    s.windows.placement = .waiting
    p.setLocked(true)
    s.clock.fire(1)
    XCTAssertTrue(s.console.holds.isEmpty)
    s.windows.placement = .grouped
    s.clock.fire(2)
    XCTAssertEqual(s.console.holds, [1800])
    p.refreshDisplays()
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.console.holds, [1800])
    p.setDisplayAvailable(false)
    XCTAssertEqual(s.console.releases, 1)
    p.setDisplayAvailable(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.console.holds, [1800])
    p.setLocked(false)
    s.preferences.lockAwakeMinutes = 1
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.console.holds, [1800, 60])
    p.clearContent()
    XCTAssertEqual(s.console.releases, 2)
    p.stop()
    XCTAssertEqual(s.console.releases, 2)
  }

  func testCurrentConsoleGroupAndAuthorizationAreRequiredOnEveryAction() {
    let s = Session()
    s.preferences.lockPlayer = true
    s.preferences.lockControls = true
    s.preferences.lockVolume = true
    let controls = IslandLockControls.example()
    s.snapshot = .init(playback: .init(title: "Track", controls: controls))
    let request = IslandLockRequest(token: controls.token, action: .volume(0.5))
    let p = s.presenter
    p.setLocked(true)
    XCTAssertFalse(p.accepts(request))
    s.clock.fire(0)
    XCTAssertTrue(p.accepts(request))
    s.console.confirmed = false
    XCTAssertFalse(p.accepts(request))
    s.console.confirmed = true
    s.windows.placement = .unconfirmed
    XCTAssertFalse(p.accepts(request))
    s.windows.placement = .grouped
    XCTAssertFalse(p.accepts(.init(token: UUID(), action: .toggle)))
    s.preferences.lockVolume = false
    XCTAssertFalse(p.accepts(request))
    XCTAssertTrue(p.accepts(.init(token: controls.token, action: .toggle)))
    s.preferences.lockControls = false
    XCTAssertFalse(p.accepts(.init(token: controls.token, action: .toggle)))
    s.preferences.lockControls = true
    p.setDisplayAvailable(false)
    p.setDisplayAvailable(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertNil(s.windows.active?.playback)
    XCTAssertFalse(p.accepts(.init(token: controls.token, action: .toggle)))
  }

  func testBrightnessHintRequestedOnlyForConfirmedLockContentOutsideScreenSaver() {
    let s = Session()
    let p = s.presenter
    p.preview(.demo(options: s.preferences), options: s.preferences)
    XCTAssertEqual(s.windows.backdropRequests, 0)
    s.preferences.lockWidgets = false
    p.setLocked(true)
    p.setLocked(false)
    s.preferences.lockWidgets = true
    s.preferences.lockScreenSaver = true
    p.setScreenSaver(true)
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.windows.backdropRequests, 0)
    p.setLocked(false)
    p.setScreenSaver(false)
    for placement in [IslandLockPlacement.standalone, .unconfirmed, .waiting] {
      s.windows.placement = placement
      p.setLocked(true)
      s.clock.fire(s.clock.calls.count - 1)
      p.setLocked(false)
    }
    s.windows.placement = .grouped
    s.windows.count = 0
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    p.setLocked(false)
    s.windows.count = 1
    s.console.confirmed = false
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    p.setLocked(false)
    s.console.confirmed = true
    s.snapshot = .init()
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    p.setLocked(false)
    XCTAssertEqual(s.windows.backdropRequests, 0)
    s.snapshot = .init(items: [.init(symbol: "battery.100percent", text: "80%")])
    p.setLocked(true)
    s.clock.fire(s.clock.calls.count - 1)
    XCTAssertEqual(s.windows.backdropRequests, 1)
    p.setLocked(false)
  }
}
