import AppKit
import SwiftUI

/// Identity excludes artwork, volume and progress updates. The lock screen
/// uses separate opaque identifiers for display continuity and command access.
struct MediaProgressSample: Equatable {
  enum Source: Hashable {
    case media(session: String, bundle: String?, content: UInt64, capability: UInt64)
    case lock(controlID: UUID, progressID: UUID)
  }

  struct Identity: Hashable {
    let source: Source
    let duration: TimeInterval
    let speed: Double
    let supportsSeek: Bool
    let controlsEnabled: Bool
    var seekable: Bool { supportsSeek && controlsEnabled }

    func sharesTimeline(with previous: Self) -> Bool {
      guard duration == previous.duration else { return false }
      if case .lock(_, let id) = source, case .lock(_, let previousID) = previous.source {
        return id == previousID
      }
      return source == previous.source
    }

    func matches(_ snapshot: MediaSessionSnapshot) -> Bool {
      let session = snapshot.session
      return source
        == .media(
          session: session.sessionID, bundle: session.sourceBundleIdentifier,
          content: snapshot.contentRevision, capability: snapshot.capabilityRevision)
        && duration == session.duration && seekable && session.capabilities.contains(.seek)
        && speed == (snapshot.playbackState == .playing ? session.playbackRate : 0)
    }
  }

  let identity: Identity
  private(set) var elapsed: TimeInterval
  private(set) var sampledAt: Date?

  init?(_ media: MediaSurfacePayload) {
    guard media.isExpanded, let session = media.session, media.sessionID == session.sessionID,
      let duration = session.duration,
      duration > 0, let elapsed = session.progress
    else { return nil }
    identity = .init(
      source: .media(
        session: media.sessionID, bundle: session.sourceBundleIdentifier,
        content: media.contentRevision, capability: media.capabilityRevision),
      duration: duration, speed: media.playbackState == .playing ? session.playbackRate : 0,
      supportsSeek: media.transportCapabilities.contains(.seek),
      controlsEnabled: media.areControlsEnabled)
    self.elapsed = elapsed
    sampledAt = session.progressSampleDate
  }

  init?(_ track: IslandLockTrack) {
    guard let controls = track.controls, let duration = track.duration,
      let elapsed = track.position(at: track.sampledAt)
    else { return nil }
    identity = .init(
      source: .lock(controlID: controls.token, progressID: controls.progressID), duration: duration,
      speed: track.playing ? ((0.1...8).contains(track.rate) ? track.rate : 1) : 0,
      supportsSeek: controls.seek, controlsEnabled: true)
    self.elapsed = elapsed
    sampledAt = track.sampledAt
  }

  /// Busy/ready publications can repeat a delayed snapshot. Take the new
  /// permissions immediately but keep the newest clock on this same track.
  func keepingLatestPosition(from previous: Self?) -> Self {
    guard let previous, identity.sharesTimeline(with: previous.identity),
      let date = sampledAt, let latest = previous.sampledAt, date < latest
    else { return self }
    var updated = self
    updated.elapsed = previous.elapsed
    updated.sampledAt = latest
    return updated
  }

  func position(at date: Date) -> TimeInterval {
    let delta = sampledAt.map { max(0, date.timeIntervalSince($0)) } ?? 0
    return min(identity.duration, elapsed + delta * identity.speed)
  }
}

typealias MediaProgressHandler = @MainActor (
  MediaProgressSample.Identity, MediaSurfaceAction, @MainActor () -> Void
) async -> Bool

/// The slider and both time labels can live in different panels. Only their
/// small progress views observe pointer changes. Authoritative playback data
/// remains untouched, including the lock screen's idle/expiry calculation.
@MainActor
final class MediaScrubState: ObservableObject {
  typealias SendAction = @MainActor () async -> Bool

  private struct Skip {
    let id: UUID
    let target: TimeInterval
    let sentAt: Date
  }

  private struct Seek {
    let id = UUID()
    let target: TimeInterval
    let date: Date
    let send: SendAction
    var anchor: (position: TimeInterval, date: Date)?
    var acceptedSkip: Skip?
    var pendingSkip: Skip?
  }

  @Published private(set) var draft: Double?
  @Published private var prediction: Seek?
  private var inFlight: UUID?
  private var queued: Seek?
  private var pendingSend: Task<Void, Never>?
  private var followingControl: (@MainActor () -> Void)?
  private var timeout: (any AppTimerCancellation)?
  private let scheduler: any AppTimerScheduling
  private(set) var sample: MediaProgressSample?

  init(
    _ sample: MediaProgressSample? = nil,
    scheduler: any AppTimerScheduling = TaskAppTimerScheduler()
  ) {
    self.sample = sample
    self.scheduler = scheduler
  }

  deinit { pendingSend?.cancel() }

  func receive(_ incoming: MediaProgressSample?, local: Bool = false) {
    let next = local ? incoming : incoming?.keepingLatestPosition(from: sample)
    guard next != sample else { return }
    // A pause may disable desktop controls or replace the lock input token
    // before the new position arrives. Only an already accepted position
    // can bridge this transition. An input gesture or queued send never can.
    guard let next, let previous = sample,
      next.identity == previous.identity
        || (prediction != nil && inFlight == nil
          && next.identity.supportsSeek && previous.identity.supportsSeek
          && next.identity.sharesTimeline(with: previous.identity))
    else {
      sample = next
      if draft != nil { draft = nil }
      pendingSend?.cancel()
      pendingSend = nil
      followingControl = nil
      inFlight = nil
      queued = nil
      clearPrediction()
      return
    }
    if next.identity != previous.identity {
      if draft != nil { draft = nil }
      if next.identity.speed != previous.identity.speed, var value = prediction {
        // Freeze/resume where the indicator actually was. Keep the original
        // target for acknowledgement and never extend the original deadline.
        let date = max(value.date, Date.now)
        value.anchor = (predictedPosition(value, at: date, in: previous), date)
        prediction = value
      }
    }
    sample = next
    guard let prediction, queued == nil else { return }
    // A command acknowledgement just means it was dispatched. The next
    // metadata refresh can still carry the old elapsed time. Allow for
    // whole-second reporting and playback since release, in either direction.
    let date = next.sampledAt ?? prediction.date
    guard date >= prediction.date else { return }
    let travel = predictedPosition(prediction, at: date, in: next) - prediction.target
    func matches(_ target: TimeInterval) -> Bool {
      (previous.elapsed != next.elapsed || next.elapsed == target)
        && next.elapsed >= target - 1 && next.elapsed <= target + travel + 1
    }
    func confirms(_ skip: Skip?) -> Bool {
      guard let skip, next.elapsed != previous.elapsed || next.sampledAt != previous.sampledAt,
        next.sampledAt.map({ $0 >= skip.sentAt }) ?? true
      else { return false }
      return matches(skip.target)
    }
    if matches(prediction.target) || confirms(prediction.pendingSkip)
      || confirms(prediction.acceptedSkip)
    {
      clearPrediction()
    }
  }

  func position(for value: MediaProgressSample, at date: Date) -> TimeInterval {
    guard let sample, sample.identity == value.identity else { return value.position(at: date) }
    if let draft { return sample.identity.duration * draft }
    if let prediction { return predictedPosition(prediction, at: date, in: sample) }
    return sample.position(at: date)
  }

  private func predictedPosition(
    _ seek: Seek, at date: Date, in sample: MediaProgressSample
  ) -> TimeInterval {
    let delta = max(0, date.timeIntervalSince(seek.anchor?.date ?? seek.date))
    let start = seek.anchor?.position ?? seek.target
    return min(sample.identity.duration, start + delta * sample.identity.speed)
  }

  func preview(_ fraction: Double?, for identity: MediaProgressSample.Identity) {
    guard identity == sample?.identity, identity.seekable, draft != fraction else { return }
    if let fraction, !(0...1).contains(fraction) { return }
    draft = fraction
  }

  @discardableResult
  func seek(
    to target: TimeInterval, for identity: MediaProgressSample.Identity,
    at date: Date = .now, send: @escaping SendAction
  ) -> Bool {
    guard identity == sample?.identity, identity.seekable, (0...identity.duration).contains(target)
    else { return false }
    let seek = Seek(target: target, date: date, send: send)
    prediction = seek
    if draft != nil { draft = nil }
    if inFlight != nil {
      // Keep only the latest release. No concurrent remote commands, and no
      // replay of intermediate drag positions after a slow reply.
      queued = seek
    } else {
      dispatch(seek)
    }
    return true
  }

  /// Do not let a following transport button overtake a coalesced release.
  /// The callback rechecks its own session and permissions at dispatch.
  func afterSeeks(_ action: @escaping @MainActor () -> Void) {
    if inFlight == nil { action() } else { followingControl = action }
  }

  // A player may report only the combined seek + native skip position. Count
  // a step only at actual dispatch, after the busy-state publication. If the
  // command fails, keep the last accepted step without resetting expiry.
  func sendFollowingSkip(
    _ action: MediaSurfaceAction, for identity: MediaProgressSample.Identity,
    send: @escaping MediaProgressHandler
  ) -> Bool {
    guard let value = prediction, inFlight == nil, identity == sample?.identity,
      identity.seekable
    else { return false }
    let delta: TimeInterval
    switch action {
    case .skipForward(let seconds): delta = seconds
    case .skipBackward(let seconds): delta = -seconds
    default: return false
    }
    let target = min(
      identity.duration, max(0, (value.acceptedSkip?.target ?? value.target) + delta))
    let ticket = UUID()
    pendingSend = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.sample?.identity == identity else { return }
      let accepted = await send(identity, action) { [weak self] in
        guard self?.prediction?.id == value.id else { return }
        self?.prediction?.pendingSkip = Skip(id: ticket, target: target, sentAt: .now)
      }
      guard var latest = self?.prediction, latest.pendingSkip?.id == ticket else { return }
      if accepted { latest.acceptedSkip = latest.pendingSkip }
      latest.pendingSkip = nil
      self?.prediction = latest
    }
    return true
  }

  private func dispatch(_ seek: Seek) {
    inFlight = seek.id
    // Give each dispatched release a bounded window, including time for the
    // adapter's two-second reply timeout and a subsequent metadata refresh.
    timeout?.cancel()
    timeout = scheduler.schedule(after: 2.5) { [weak self, id = seek.id] in
      guard let self else { return }
      if inFlight == id {
        pendingSend?.cancel()
        finishDispatch(id, accepted: false)
      } else if prediction?.id == id {
        clearPrediction()
      }
    }
    pendingSend = Task { @MainActor [weak self] in
      guard self?.inFlight == seek.id else { return }
      let accepted = await seek.send()
      self?.finishDispatch(seek.id, accepted: accepted)
    }
  }

  private func finishDispatch(_ id: UUID, accepted: Bool) {
    guard inFlight == id else { return }
    pendingSend = nil
    inFlight = nil
    if let next = queued {
      queued = nil
      dispatch(next)
      return
    }
    if !accepted || prediction == nil { clearPrediction() }
    let action = followingControl
    followingControl = nil
    action?()
  }

  private func clearPrediction() {
    if prediction != nil { prediction = nil }
    // A matching sample may arrive before the sender returns.
    guard inFlight == nil else { return }
    timeout?.cancel()
    timeout = nil
  }
}

struct MediaProgressClock<Content: View>: View {
  let sample: MediaProgressSample
  @ObservedObject var scrubber: MediaScrubState
  @ViewBuilder let content: (TimeInterval, Bool) -> Content

  @ViewBuilder var body: some View {
    if sample.identity.speed > 0, let start = sample.sampledAt {
      TimelineView(.periodic(from: start, by: 1)) { _ in
        display
      }
    } else {
      display
    }
  }

  private var display: some View {
    content(scrubber.position(for: sample, at: .now), scrubber.draft != nil)
      .transaction { $0.animation = nil }
  }
}

/// AppKit delivers a down event even in an inactive panel and keeps routing
/// the drag to its original view outside the slider's bounds. Capture the
/// original control's callbacks, so replacing a track cannot retarget a drag.
struct MediaScrubInput: NSViewRepresentable {
  let preview: (Double?) -> Void
  let submit: (Double) -> Void
  @Environment(\.layoutDirection) private var direction

  init(preview: @escaping (Double?) -> Void, submit: @escaping (Double) -> Void) {
    self.preview = preview
    self.submit = submit
  }

  func makeNSView(context: Context) -> Input {
    let input = Input()
    input.setAccessibilityElement(false)
    return input
  }

  func updateNSView(_ view: Input, context: Context) {
    view.input = self
  }

  static func dismantleNSView(_ view: Input, coordinator: ()) {
    view.cancelOperation(nil)
    view.input = nil
  }

  final class Input: NSView {
    fileprivate var input: MediaScrubInput?
    private var active: MediaScrubInput?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func fraction(_ event: NSEvent) -> Double? {
      let x = convert(event.locationInWindow, from: nil).x
      guard x.isFinite, bounds.width > 0 else { return nil }
      let value = min(1, max(0, x / bounds.width))
      return active?.direction == .rightToLeft ? 1 - value : value
    }

    override func mouseDown(with event: NSEvent) {
      active = input
      mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let active, let value = fraction(event) else { return }
      active.preview(value)
    }

    override func mouseUp(with event: NSEvent) {
      guard let active else { return }
      let value = fraction(event)
      self.active = nil
      if let value { active.submit(value) }
      active.preview(nil)
    }

    override func cancelOperation(_ sender: Any?) {
      active?.preview(nil)
      active = nil
    }
  }
}

struct MediaScrubBar: View {
  enum Style { case single, pair, lock }
  let style: Style
  var restingHeight: CGFloat = 4
  let fraction: Double
  let editing: Bool
  let enabled: Bool
  let preview: (Double?) -> Void
  let submit: (Double) -> Void
  @State private var hovering = false

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let active = enabled && (editing || hovering)
      let height: CGFloat = active ? 6 : restingHeight
      let opacity: Double = active || style == .lock ? 0.96 : style == .pair ? 0.86 : 0.65
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(style == .lock ? 0.29 : 0.22))
          .frame(height: height)
        Capsule().fill(.white.opacity(opacity))
          .frame(width: width * fraction, height: height)
        if active || (enabled && style == .lock) {
          let diameter: CGFloat = editing ? 12 : 10
          Circle().fill(.white).frame(width: diameter, height: diameter)
            .frame(
              width: min(width, max(diameter, width * fraction + diameter / 2)),
              alignment: .trailing)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        if enabled {
          MediaScrubInput(preview: preview, submit: submit)
            .onHover { hovering = $0 }
        }
      }
    }
    .allowsHitTesting(enabled)
  }
}

struct MediaProgressRow: View {
  let sample: MediaProgressSample
  let scrubber: MediaScrubState
  let metrics: MediaExpandedLayoutMetrics?
  let onAction: (MediaSurfaceAction) -> Void

  var body: some View {
    MediaProgressClock(sample: sample, scrubber: scrubber) { position, editing in
      let duration = sample.identity.duration
      let displayed = position.rounded(.down)
      let elapsed = MediaSurfacePresentation.timeLabel(displayed)
      let remaining = MediaSurfacePresentation.timeLabel(max(0, duration - displayed))
      HStack(spacing: metrics?.progressSpacing ?? 0) {
        if let metrics {
          // Reserve the longest time on both sides. Crossing 10:00 or 1:00:00
          // during a drag must not move the track under the pointer.
          time(elapsed, remaining: false, metrics: metrics)
        }
        MediaScrubBar(
          style: metrics == nil ? .pair : .single,
          restingHeight: metrics?.progressTrackHeight ?? 3.5,
          fraction: position / duration, editing: editing,
          enabled: sample.identity.seekable,
          preview: { scrubber.preview($0, for: sample.identity) },
          submit: { seek(to: duration * $0) })
        if let metrics { time("-" + remaining, remaining: true, metrics: metrics) }
      }
      .font(.caption2.monospacedDigit())
      .foregroundStyle(.white.opacity(0.48))
      .accessibilityRepresentation {
        Slider(
          value: Binding(
            get: { position },
            set: { value in
              guard value.isFinite else { return }
              seek(to: min(duration, max(0, value)))
            }),
          in: 0...duration, step: min(10, duration)
        ) { Text("播放进度") }
        .disabled(!sample.identity.seekable)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(elapsed)，剩余 \(remaining)")
      }
      .accessibilityIdentifier("media.progress")
      .disabled(!sample.identity.seekable)
    }
    .frame(height: metrics?.progressHitTargetHeight ?? 24)
    .id(sample.identity)
  }

  private func time(_ text: String, remaining: Bool, metrics: MediaExpandedLayoutMetrics)
    -> some View
  {
    Text((remaining ? "-" : "") + MediaSurfacePresentation.timeLabel(sample.identity.duration))
      .fixedSize()
      .hidden()
      .frame(minWidth: remaining ? metrics.remainingLabelWidth : metrics.elapsedLabelWidth)
      .overlay(alignment: remaining ? .leading : .trailing) { Text(text).fixedSize() }
  }

  private func seek(to seconds: TimeInterval) {
    guard sample.identity.seekable else { return }
    onAction(.seek(to: seconds))
  }
}
