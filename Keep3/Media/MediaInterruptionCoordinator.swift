import Foundation

/// A new stream interrupts the player that was already playing. Starting
/// playback while another app is audible is an explicit choice to mix them.
@MainActor
final class MediaInterruptionCoordinator {
  struct Player: Equatable, Sendable {
    let bundleID: String
    let pid: pid_t
    let epoch: UInt64
    private let item: MediaPlayerCommand.Item
    let target: MediaCommandTarget

    init?(_ snapshot: MediaSessionSnapshot) {
      let session = snapshot.session
      guard snapshot.playbackState == .playing, session.capabilities.contains(.playPause),
        let id = session.sourceBundleIdentifier, let pid = session.processIdentifier
      else { return nil }
      bundleID = id
      self.pid = pid
      epoch = snapshot.subscriptionEpoch
      item = .init(session)
      target = MediaCommandTarget(
        sessionID: session.sessionID, capabilityRevision: snapshot.capabilityRevision,
        contentRevision: snapshot.contentRevision, requiresClient: true)
    }

    func pauseAfterHandoff(to owner: MediaSessionSnapshot, source: MediaPlaybackSource)
      -> MediaPlayerCommand?
    {
      guard source == .automatic, owner.isSystemPlayer, owner.subscriptionEpoch == epoch,
        owner.playbackState == .playing, owner.session.processIdentifier != nil,
        owner.session.sourceBundleIdentifier != bundleID,
        MediaApplicationRole(owner.session.sourceBundleIdentifier) == .player
      else { return nil }
      return MediaPlayerCommand(pausing: item, ownerID: owner.session.sessionID)
    }
  }

  private let observer: any MediaAudioObserving
  private let scheduler: any AppTimerScheduling
  private let pause: (Player) -> Void
  private var player: Player?
  private var active: Set<MediaAudioStream>?
  private var pending: [MediaAudioStream: (token: UUID, timer: any AppTimerCancellation)] = [:]
  private var requestedPause = false

  init(
    observer: any MediaAudioObserving, scheduler: any AppTimerScheduling,
    pause: @escaping (Player) -> Void
  ) {
    self.observer = observer
    self.scheduler = scheduler
    self.pause = pause
  }

  func update(_ snapshot: MediaSessionSnapshot?, policy: MediaSourcePolicy) {
    guard let snapshot, let next = Player(snapshot),
      policy.allows(snapshot.session, frontmostBundleIdentifier: nil)
    else {
      stop()
      return
    }
    if snapshot.isSystemPlayer, let previous = player, previous.epoch == next.epoch,
      previous.bundleID != next.bundleID, policy.source.bundleIdentifier == nil,
      !policy.suppressedBundleIdentifiers.contains(previous.bundleID)
    {
      // A new playing session can arrive before its output stream. Preserve
      // the old target, even if we were waiting for a short sound to finish.
      requestPause()
    }
    if player?.epoch == next.epoch, player?.target.sessionID == next.target.sessionID {
      if player?.target.contentRevision != next.target.contentRevision { requestedPause = false }
      player = next
      return
    }
    stop()
    player = next
    observer.start { [weak self] streams in
      self?.receive(streams)
    }
  }

  func stop() {
    guard player != nil else { return }
    player = nil
    requestedPause = false
    cancelPending()
    observer.stop()
    active = nil
  }

  private func receive(_ streams: Set<MediaAudioStream>) {
    let previous = active
    active = streams
    guard let player, let previous, !requestedPause else { return }
    for stream in previous.subtracting(streams) {
      pending.removeValue(forKey: stream)?.timer.cancel()
    }
    for stream in streams.subtracting(previous) {
      guard
        let delay = stream.interruptionDelay(
          for: player.bundleID, pid: player.pid, frontmostBundleID: observer.frontmostBundleID)
      else {
        continue
      }
      if delay == 0 {
        requestPause()
        break
      }
      let token = UUID()
      let timer = scheduler.schedule(after: delay) { [weak self] in
        guard let self, self.pending[stream]?.token == token else { return }
        self.pending[stream] = nil
        guard self.observer.isActive(stream) else { return }
        self.requestPause()
      }
      pending[stream] = (token, timer)
    }
  }

  private func requestPause() {
    guard let player, !requestedPause else { return }
    requestedPause = true
    cancelPending()
    pause(player)
  }

  func pauseFailed(for original: Player) {
    if player == original { requestedPause = false }
  }

  private func cancelPending() {
    for (_, timer) in pending.values { timer.cancel() }
    pending.removeAll()
  }
}
