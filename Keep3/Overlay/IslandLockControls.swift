import Foundation

/// Fractions never leave the panel without validation. This list has no way to
/// launch apps, expose a link, write the clipboard or change a media policy.
enum IslandLockAction: Equatable, Sendable {
  case previous, toggle, next
  case seek(Double)
  case volume(Double)
}

struct IslandLockRequest: Equatable, Sendable {
  let token: UUID
  let action: IslandLockAction
}

typealias IslandLockCommandHandler = @MainActor (IslandLockRequest) async -> Bool

struct IslandLockControls: Equatable, Sendable {
  let token: UUID
  /// Display continuity only. This value is never accepted for commands.
  let progressID: UUID
  var previous: Bool
  var next: Bool
  var seek: Bool
  var volume: Double?

  static func example(volume: Double? = 0.58) -> Self {
    .init(token: UUID(), progressID: UUID(), previous: true, next: true, seek: true, volume: volume)
  }

  func permits(_ action: IslandLockAction) -> Bool {
    switch action {
    case .previous: previous
    case .toggle: true
    case .next: next
    case .seek(let value): seek && (0...1).contains(value)
    case .volume(let value): volume != nil && (0...1).contains(value)
    }
  }
}

/// The only owner of lock-screen command state. All commands pass through
/// the same session/capability-checked sender as desktop playback, using a
/// separate coordinator so there are no desktop selection or peek callbacks.
@MainActor
final class IslandLockTransport {
  private let coordinator: MediaCommandCoordinator
  private var snapshot: MediaSessionSnapshot?
  private var controls: IslandLockControls?
  private var device: UInt32?

  init(sender: any MediaCommandSending) {
    coordinator = MediaCommandCoordinator(sender: sender, requiresClient: true)
  }

  func cancel() {
    coordinator.cancel()
    snapshot = nil
    controls = nil
    device = nil
  }

  func receive(
    _ next: MediaSessionSnapshot?, from source: IslandLockMediaSource?,
    epoch: UInt64?, options: IslandOptions, policy: MediaSourcePolicy, output: IslandOutputReading?
  ) -> IslandLockTrack? {
    guard let source, let next, source.epoch == epoch,
      var track = source.track(for: next, options: options, policy: policy)
    else {
      cancel()
      return nil
    }
    guard options.lockAllowsControls, next.session.capabilities.contains(.playPause) else {
      cancel()
      return track
    }
    let volume: Double?
    if options.lockVolume, let output, output.adjustable, let level = output.volume,
      (0...1).contains(level)
    {
      volume = output.muted ? 0 : Double(level)
    } else {
      volume = nil
    }
    let currentDevice = volume == nil ? nil : output?.device
    let sameTrack =
      snapshot?.subscriptionEpoch == next.subscriptionEpoch
      && snapshot?.session.sessionID == next.session.sessionID
      && snapshot?.session.sourceBundleIdentifier == next.session.sourceBundleIdentifier
      && snapshot?.capabilityRevision == next.capabilityRevision
      && snapshot?.contentRevision == next.contentRevision
      && snapshot?.session.title == next.session.title
      && snapshot?.session.capabilities == next.session.capabilities
      && snapshot?.session.duration == next.session.duration && currentDevice == device
    let unchanged =
      sameTrack && snapshot?.playbackState == next.playbackState
      && snapshot?.session.playbackRate == next.session.playbackRate
    let permissions = IslandLockControls(
      token: unchanged ? (controls?.token ?? UUID()) : UUID(),
      progressID: sameTrack ? (controls?.progressID ?? UUID()) : UUID(),
      previous: next.session.capabilities.contains(.previous),
      next: next.session.capabilities.contains(.next),
      seek: next.session.capabilities.contains(.seek) && track.position(at: .now) != nil,
      volume: volume)
    snapshot = next
    controls = permissions
    device = currentDevice
    coordinator.receive(next)
    coordinator.updateContext(snapshot: next, isMediaActive: true)
    track.controls = permissions
    return track
  }

  @discardableResult
  func perform(
    _ request: IslandLockRequest, confirmed: Bool, from source: IslandLockMediaSource?,
    epoch: UInt64?, options: IslandOptions, policy: MediaSourcePolicy, output: IslandOutputReading?,
    revalidate: () -> Bool = { true }, setVolume: (Double) -> Void
  ) async -> Bool {
    guard confirmed, !Task.isCancelled, options.lockAllowsControls, let source,
      source.epoch == epoch,
      let controls, request.token == controls.token, controls.permits(request.action),
      let snapshot, let track = source.track(for: snapshot, options: options, policy: policy)
    else { return false }
    let action: MediaSurfaceAction
    switch request.action {
    case .previous: action = .previous
    case .toggle: action = .togglePlayPause
    case .next: action = .next
    case .seek(let fraction):
      guard let duration = track.duration, track.position(at: .now) != nil else { return false }
      action = .seek(to: duration * fraction)
    case .volume(let level):
      guard options.lockVolume, let output, output.adjustable, device == output.device,
        let value = output.volume, (0...1).contains(value)
      else { return false }
      setVolume(level)
      return true
    }
    return await coordinator.perform(
      action,
      revalidate: {
        self.controls?.token == request.token && self.controls?.permits(request.action) == true
          && revalidate()
      })
  }
}

/// The demo never holds a real sender, volume writer or player identifier.
@MainActor
final class IslandLockTrackFeed: ObservableObject {
  @Published private(set) var track: IslandLockTrack?
  let scrubber: MediaScrubState
  private let send: IslandLockCommandHandler?
  private var sampleIndex = 0
  private var sample = false
  var onSampleChange: (() -> Void)?

  init(_ track: IslandLockTrack?, send: IslandLockCommandHandler? = nil) {
    scrubber = MediaScrubState(track.flatMap(MediaProgressSample.init))
    self.track = track
    self.send = send
  }

  static func demo(
    _ example: IslandLockTrack = .demo(), volume: Bool = true
  ) -> IslandLockTrackFeed {
    var safe = example
    safe.controls = .example(volume: volume ? 0.58 : nil)
    let feed = IslandLockTrackFeed(safe)
    feed.sample = true
    return feed
  }

  func replace(_ next: IslandLockTrack?) {
    guard track != next else { return }
    scrubber.receive(next.flatMap(MediaProgressSample.init), local: sample)
    track = next
  }

  @discardableResult
  func submit(_ request: IslandLockRequest, at now: Date = .now) -> Bool {
    guard var next = track, let controls = next.controls, request.token == controls.token,
      controls.permits(request.action)
    else { return false }
    guard sample else {
      guard let send else { return false }
      let dispatch: MediaScrubState.SendAction = { [weak self] in
        guard let latest = self?.track?.controls, latest.token == request.token,
          latest.permits(request.action)
        else { return false }
        return await send(request)
      }
      if case .seek(let fraction) = request.action {
        guard let sample = MediaProgressSample(next) else { return false }
        return scrubber.seek(
          to: sample.identity.duration * fraction, for: sample.identity, at: now, send: dispatch)
      }
      if case .volume = request.action {
        Task { await dispatch() }
      } else {
        scrubber.afterSeeks { Task { await dispatch() } }
      }
      return true
    }
    switch request.action {
    case .previous, .next:
      let titles = ["沿海公路", "来信", "晚风吹过山谷"]
      sampleIndex = (sampleIndex + (request.action == .next ? 1 : titles.count - 1)) % titles.count
      next = IslandLockTrack(
        title: titles[sampleIndex], artist: next.artist, duration: [238, 191, 265][sampleIndex],
        elapsed: 0, sampledAt: now, playing: next.playing, example: next.example,
        controls: .example(volume: controls.volume))
    case .toggle:
      next.elapsed = next.position(at: now)
      next.sampledAt = now
      next.playing.toggle()
    case .seek(let value):
      guard let total = next.duration, next.position(at: now) != nil else { return false }
      next.elapsed = total * value
      next.sampledAt = now
    case .volume(let value):
      next.controls?.volume = value
    }
    replace(next)
    onSampleChange?()
    return true
  }
}
