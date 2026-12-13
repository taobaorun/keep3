import XCTest

@testable import Keep3

@MainActor
final class MediaSurfaceInteractionModelTests: XCTestCase {
  func testRepeatedPausedSamplesDoNotDelayIdleReturnOrRemoveResumeControls() {
    let navigation = SurfaceNavigationCoordinator()
    navigation.setAvailability(true, for: .priorities)
    navigation.beginMediaSession("player")
    let scheduler = ManualMediaInteractionTimerScheduler()
    let timer = MediaPauseTimer(scheduler: scheduler)
    var options = IslandOptions()
    options.restingChoice = .player
    for revision: UInt64 in [1, 2, 3] {
      timer.update(
        payload: .init(
          sessionID: "player", contentRevision: revision, isExpanded: false,
          areControlsEnabled: true, playbackState: .paused),
        timeout: .tenSeconds, navigation: navigation.state, pinned: false
      ) { session in
        navigation.retirePausedMedia(session, options: options, calendarActive: false)
      }
    }
    XCTAssertEqual(scheduler.scheduledCount, 1)
    XCTAssertEqual(scheduler.activeDelays, [10])
    scheduler.fireNext()
    XCTAssertEqual(navigation.state.selectedComponent, .priorities)
    XCTAssertTrue(navigation.isAvailable(.media))
    navigation.chooseRestingActivity(options: options, playing: false, calendarActive: false)
    XCTAssertEqual(navigation.state.selectedComponent, .priorities)
    navigation.beginMediaSession("player")
    XCTAssertEqual(navigation.state.selectedComponent, .media)
    navigation.retirePausedMedia("player", options: options, calendarActive: false)
    navigation.select(.media)
    XCTAssertEqual(navigation.state.selectionSource, .manual)
    XCTAssertEqual(navigation.state.selectedComponent, .media)
  }

  func testPausedCountdownRespectsInteractionPreferencesAndRecovery() {
    let navigation = SurfaceNavigationCoordinator()
    navigation.beginMediaSession("player")
    let scheduler = ManualMediaInteractionTimerScheduler()
    let timer = MediaPauseTimer(scheduler: scheduler)
    func update(
      state: MediaPlaybackState = .paused, timeout: MediaPauseTimeout = .oneMinute,
      pinned: Bool = false
    ) {
      timer.update(
        payload: .init(
          sessionID: "player", contentRevision: 1, isExpanded: false,
          areControlsEnabled: true, playbackState: state),
        timeout: timeout, navigation: navigation.state, pinned: pinned
      ) { id in
        navigation.retirePausedMedia(id, options: .init(), calendarActive: false)
      }
    }
    update(timeout: .never)
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
    update()
    XCTAssertEqual(scheduler.activeDelays, [60])
    update(state: .playing)
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
    update(pinned: true)
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
    navigation.setHovering(true)
    update()
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
    navigation.setHovering(false)
    navigation.setLevel(.expanded)
    update()
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
    navigation.dismissExpansion()
    update()
    update(timeout: .fiveMinutes)
    XCTAssertEqual(scheduler.activeDelays, [300])
    scheduler.fireNext()
    XCTAssertEqual(navigation.state.level, .hardware)
    XCTAssertTrue(navigation.isAvailable(.media))
    navigation.beginMediaSession("player")
    XCTAssertEqual(navigation.state.level, .compact)
    navigation.select(.media)
    update()
    XCTAssertTrue(scheduler.activeDelays.isEmpty)
  }

  func testConfirmedTrackChangeShowsMetadataPeekWithoutFullExpansion() {
    let scheduler = ManualMediaInteractionTimerScheduler()
    var peeks: [MediaTrackPeek?] = []
    let model = MediaSurfaceInteractionModel(
      scheduler: scheduler,
      onTrackPeek: { peeks.append($0) }
    )

    model.receiveConfirmedTrackChange(
      .init(direction: .next, snapshot: snapshot(title: "First"))
    )

    XCTAssertEqual(peeks.compactMap { $0 }.last?.title, "First")
    XCTAssertEqual(peeks.compactMap { $0 }.last?.artist, "Artist")
    XCTAssertEqual(peeks.compactMap { $0 }.last?.direction, .next)
    XCTAssertEqual(scheduler.activeDelays, [2])

    scheduler.fireNext()

    XCTAssertNil(peeks.last!)
  }

  func testEachConfirmedTrackChangeRestartsQuickPeek() {
    let scheduler = ManualMediaInteractionTimerScheduler()
    var peeks: [MediaTrackPeek?] = []
    let model = MediaSurfaceInteractionModel(
      scheduler: scheduler,
      onTrackPeek: { peeks.append($0) }
    )

    model.receiveConfirmedTrackChange(
      .init(
        direction: .next,
        snapshot: snapshot(title: "First", contentRevision: 1)
      )
    )
    model.receiveConfirmedTrackChange(
      .init(
        direction: .previous,
        snapshot: snapshot(title: "First", contentRevision: 2)
      )
    )

    XCTAssertEqual(peeks.compactMap { $0 }.count, 2)
    XCTAssertEqual(scheduler.activeTimerCount, 1)
  }

  func testDisablingQuickPeekClearsTemporaryMetadata() {
    let scheduler = ManualMediaInteractionTimerScheduler()
    var peeks: [MediaTrackPeek?] = []
    let model = MediaSurfaceInteractionModel(
      scheduler: scheduler,
      onTrackPeek: { peeks.append($0) }
    )

    model.receiveConfirmedTrackChange(
      .init(direction: .next, snapshot: snapshot(title: "First"))
    )
    model.updatePreferences(
      isQuickPeekEnabled: false,
      quickPeekDuration: 2
    )

    XCTAssertNil(peeks.last!)
    XCTAssertEqual(scheduler.activeTimerCount, 0)
  }

  private func snapshot(
    title: String,
    contentRevision: UInt64 = 1
  ) -> MediaSessionSnapshot {
    MediaSessionSnapshot(
      session: MediaSession.normalize(
        .init(
          sessionID: "session",
          sourceBundleIdentifier: "com.netease.163music",
          title: title,
          artist: "Artist",
          album: "Album",
          duration: 240,
          progress: 12,
          capabilities: MediaCapability.allCases.map(\.rawValue)
        )
      )!,
      playbackState: .playing,
      subscriptionEpoch: 1,
      capabilityRevision: 1,
      contentRevision: contentRevision
    )
  }
}

@MainActor
private final class ManualMediaInteractionTimerScheduler:
  AppTimerScheduling
{
  private final class Timer: AppTimerCancellation {
    let delay: TimeInterval
    let action: () -> Void
    var isCancelled = false

    init(delay: TimeInterval, action: @escaping () -> Void) {
      self.delay = delay
      self.action = action
    }

    func cancel() {
      isCancelled = true
    }
  }

  private var timers: [Timer] = []
  var scheduledCount: Int { timers.count }

  var activeDelays: [TimeInterval] {
    timers.filter { !$0.isCancelled }.map(\.delay)
  }

  var activeTimerCount: Int {
    activeDelays.count
  }

  func schedule(
    after delay: TimeInterval,
    action: @escaping @MainActor () -> Void
  ) -> any AppTimerCancellation {
    let timer = Timer(delay: delay, action: action)
    timers.append(timer)
    return timer
  }

  func fireNext() {
    guard let timer = timers.first(where: { !$0.isCancelled }) else {
      return
    }
    timer.isCancelled = true
    timer.action()
  }
}
