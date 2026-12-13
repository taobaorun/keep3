import Foundation

@MainActor
final class MediaSurfaceInteractionModel {
  private let scheduler: any AppTimerScheduling
  private let onTrackPeek: (MediaTrackPeek?) -> Void

  private var isQuickPeekEnabled = true
  private var quickPeekDuration: TimeInterval = 2
  private var peekGeneration: UInt64 = 0
  private var trackPeekTimer: (any AppTimerCancellation)?
  private var trackPeek: MediaTrackPeek?
  private var contentIdentity: ContentIdentity?

  init(
    scheduler: any AppTimerScheduling =
      TaskAppTimerScheduler(),
    onTrackPeek: @escaping (MediaTrackPeek?) -> Void = { _ in }
  ) {
    self.scheduler = scheduler
    self.onTrackPeek = onTrackPeek
  }

  func updatePreferences(
    isQuickPeekEnabled: Bool,
    quickPeekDuration: TimeInterval
  ) {
    self.quickPeekDuration = quickPeekDuration
    guard self.isQuickPeekEnabled != isQuickPeekEnabled else {
      return
    }
    self.isQuickPeekEnabled = isQuickPeekEnabled
    if !isQuickPeekEnabled {
      clearTrackPeek()
    }
  }

  func receiveConfirmedTrackChange(_ change: ConfirmedMediaTrackChange) {
    let snapshot = change.snapshot
    guard snapshot.playbackState == .playing else {
      clearTrackPeek()
      return
    }
    let identity = ContentIdentity(
      sessionID: snapshot.session.sessionID,
      title: snapshot.session.title,
      artist: snapshot.session.artist,
      album: snapshot.session.album
    )
    contentIdentity = identity
    guard isQuickPeekEnabled else {
      return
    }
    beginTrackPeek(
      MediaTrackPeek(
        direction: change.direction,
        title: snapshot.session.title ?? "正在播放",
        artist: snapshot.session.artist
      )
    )
  }

  func previewCurrentTrack(_ snapshot: MediaSessionSnapshot) {
    guard isQuickPeekEnabled, snapshot.session.title != nil else { return }
    contentIdentity = ContentIdentity(
      sessionID: snapshot.session.sessionID, title: snapshot.session.title,
      artist: snapshot.session.artist, album: snapshot.session.album)
    beginTrackPeek(
      MediaTrackPeek(
        direction: .next,
        title: snapshot.session.title ?? "正在播放", artist: snapshot.session.artist))
  }

  func reset() {
    contentIdentity = nil
    clearTrackPeek()
  }

  private func beginTrackPeek(_ peek: MediaTrackPeek) {
    peekGeneration &+= 1
    trackPeekTimer?.cancel()
    trackPeek = peek
    onTrackPeek(peek)
    let generation = peekGeneration
    let identity = contentIdentity
    trackPeekTimer = scheduler.schedule(after: quickPeekDuration) {
      [weak self] in
      guard let self, self.peekGeneration == generation, self.contentIdentity == identity else {
        return
      }
      self.trackPeekTimer = nil
      self.trackPeek = nil
      self.onTrackPeek(nil)
    }
  }

  private func clearTrackPeek() {
    peekGeneration &+= 1
    trackPeekTimer?.cancel()
    trackPeekTimer = nil
    guard trackPeek != nil else {
      return
    }
    trackPeek = nil
    onTrackPeek(nil)
  }
}

private struct ContentIdentity: Equatable {
  let sessionID: String
  let title: String?
  let artist: String?
  let album: String?
}

/// The source stays subscribed while an idle player gives up the compact
/// surface. Repeated progress/cover updates must not extend this countdown.
@MainActor
final class MediaPauseTimer {
  private struct Countdown: Equatable {
    let sessionID: String
    let timeout: MediaPauseTimeout
  }

  private let scheduler: any AppTimerScheduling
  private var countdown: Countdown?
  private var timer: (any AppTimerCancellation)?
  private var generation: UInt64 = 0

  init(scheduler: any AppTimerScheduling = TaskAppTimerScheduler()) {
    self.scheduler = scheduler
  }

  func update(
    payload: MediaSurfacePayload?, timeout: MediaPauseTimeout,
    navigation: SurfaceNavigationState, pinned: Bool,
    onTimeout: @escaping @MainActor (String) -> Void
  ) {
    guard !pinned, timeout != .never, let payload, payload.playbackState == .paused,
      payload.areControlsEnabled, navigation.isPresented,
      navigation.selectedComponent == .media, navigation.selectionSource != .manual,
      navigation.level == .compact, !navigation.isHovering
    else {
      cancel()
      return
    }
    let next = Countdown(sessionID: payload.sessionID, timeout: timeout)
    guard countdown != next else { return }
    cancel()
    countdown = next
    let generation = generation
    timer = scheduler.schedule(after: TimeInterval(timeout.rawValue)) { [weak self] in
      guard let self, self.generation == generation, self.countdown == next else { return }
      self.countdown = nil
      self.timer = nil
      onTimeout(next.sessionID)
    }
  }

  func cancel() {
    generation &+= 1
    countdown = nil
    timer?.cancel()
    timer = nil
  }
}
