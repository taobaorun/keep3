import AppKit
import Foundation

enum IslandLockMaterial: String, Codable, CaseIterable, Sendable {
  case clear, glass, frosted

  var title: String {
    switch self {
    case .clear: "清透"
    case .glass: "玻璃"
    case .frosted: "磨砂"
    }
  }
}

/// Widgets receive display values and an optional opaque control token.
/// URLs, app identifiers, notes and priority text stay out of the view.
struct IslandLockTrack: Equatable, Sendable {
  let title: String
  var artist: String?
  var artwork: Data?
  var duration: TimeInterval?
  var elapsed: TimeInterval?
  var sampledAt: Date = .now
  var rate: Double = 1
  var playing = true
  var example = false
  var controls: IslandLockControls?

  func position(at now: Date) -> TimeInterval? {
    guard let duration, duration.isFinite, duration > 0, duration < 31_536_000,
      let elapsed, elapsed.isFinite, elapsed >= 0
    else { return nil }
    let since = max(0, now.timeIntervalSince(sampledAt))
    let speed = (0.1...8).contains(rate) ? rate : 1
    return min(duration, elapsed + (playing ? since * speed : 0))
  }

  var expectedEnd: Date? {
    guard playing, let duration, let start = position(at: sampledAt) else { return nil }
    let speed = (0.1...8).contains(rate) ? rate : 1
    return sampledAt.addingTimeInterval((duration - start) / speed)
  }

  func redacted(using options: IslandOptions) -> Self? {
    guard options.lockWidgets, options.lockPlayer else { return nil }
    var safe = self
    if !options.lockAllowsControls { safe.controls = nil }
    if !options.lockVolume { safe.controls?.volume = nil }
    if !options.lockArtwork {
      safe.artist = nil
      safe.artwork = nil
      safe.example = false
    }
    return safe
  }

  static func make(
    session: MediaSession, state: MediaPlaybackState, options: IslandOptions, now: Date = .now
  ) -> Self? {
    guard options.lockWidgets, options.lockPlayer, state == .playing || state == .paused,
      let title = session.title, !title.isEmpty
    else { return nil }
    return Self(
      title: String(title.prefix(80)),
      artist: options.lockArtwork ? session.artist.map { String($0.prefix(64)) } : nil,
      artwork: options.lockArtwork ? session.artworkData : nil,
      duration: session.duration, elapsed: session.progress,
      sampledAt: min(session.progressSampleDate ?? now, now), rate: session.playbackRate,
      playing: state == .playing)
  }

  static func demo(at now: Date = .now) -> Self {
    .init(
      title: "沿海公路", artist: "七月乐队", duration: 238, elapsed: 82, sampledAt: now,
      example: true)
  }
}

/// An existing desktop subscription may update this one player. Never
/// start another subscription or follow a different source while locked.
struct IslandLockMediaSource: Equatable {
  let bundleID: String
  let sessionID: String
  let epoch: UInt64
  private let wasFrontmost: Bool

  init?(
    payload: MediaSurfacePayload?, epoch: UInt64?, options: IslandOptions,
    frontmostBundleIdentifier: String? = nil
  ) {
    guard options.lockWidgets, options.lockPlayer, let epoch, let payload,
      payload.playbackState == .playing, let session = payload.session,
      session.sessionID == payload.sessionID,
      session.title?.isEmpty == false, let id = session.sourceBundleIdentifier,
      MediaPreferences.isPersistableBundleIdentifier(id)
    else { return nil }
    bundleID = id
    sessionID = session.sessionID
    self.epoch = epoch
    wasFrontmost = id == frontmostBundleIdentifier
  }

  func track(
    for snapshot: MediaSessionSnapshot?, options: IslandOptions, policy: MediaSourcePolicy
  ) -> IslandLockTrack? {
    guard let snapshot, snapshot.subscriptionEpoch == epoch,
      snapshot.session.sessionID == sessionID,
      snapshot.session.sourceBundleIdentifier == bundleID,
      policy.allows(snapshot, frontmostBundleIdentifier: wasFrontmost ? bundleID : nil)
    else { return nil }
    return .make(session: snapshot.session, state: snapshot.playbackState, options: options)
  }
}

struct IslandLockSummary: Equatable {
  struct Item: Equatable, Identifiable {
    let symbol: String
    let text: String
    var field: IslandLockField?
    var id: String { symbol }
  }

  var items: [Item] = []
  var playback: IslandLockTrack?
  // A temporary gap in the original player's metadata may occur during
  // the lock transition. Keep its region available without showing old data.
  var awaitingTrack = false

  static func make(
    options: IslandOptions, status: IslandSystemState, nowPlaying: IslandLockTrack?,
    nextStart: Date?, weather: String?, now: Date = .now
  ) -> Self? {
    guard options.lockWidgets else { return nil }
    var result = Self()
    if options.lockBattery, let battery = status.power, let level = battery.level {
      let symbol =
        battery.external
        ? "battery.100percent.bolt"
        : level < 25 ? "battery.25percent" : level < 75 ? "battery.50percent" : "battery.100percent"
      let remaining = options.showBatteryTime ? battery.remainingLabel : nil
      let title = ["\(level)%", remaining].compactMap { $0 }.joined(separator: " · ")
      result.items.append(.init(symbol: symbol, text: title, field: .battery))
    }
    if options.lockFocus && status.focused {
      result.items.append(
        .init(symbol: status.focusProfile.symbol, text: status.focusProfile.title, field: .focus))
    }
    if options.lockWeather && options.weatherEnabled, let weather, !weather.isEmpty {
      result.items.append(
        .init(symbol: "cloud.sun", text: String(weather.prefix(42)), field: .weather))
    }
    if options.lockDevices, let name = status.output?.name, !name.isEmpty {
      result.items.append(
        .init(symbol: "headphones", text: String(name.prefix(25)), field: .devices))
    }
    if options.lockCalendar, let nextStart, nextStart > now {
      result.items.append(
        .init(
          symbol: "calendar",
          text: nextStart.formatted(
            date: Calendar.current.isDate(nextStart, inSameDayAs: now) ? .omitted : .abbreviated,
            time: .shortened), field: .calendar))
    }
    result.items = ordered(result.items, options: options)
    result.playback = nowPlaying?.redacted(using: options)
    return result.items.isEmpty && result.playback == nil ? nil : result
  }

  private static func ordered(_ items: [Item], options: IslandOptions) -> [Item] {
    options.lockFields.compactMap { field in items.first { $0.field == field } }
  }

  mutating func updateStatus(_ status: IslandSystemState, options: IslandOptions) {
    let dynamic =
      Self.make(
        options: options, status: status, nowPlaying: nil, nextStart: nil, weather: nil)?.items
      ?? []
    let preserved = items.filter { $0.field == .calendar || $0.field == .weather }
    items = Self.ordered(preserved + dynamic, options: options)
  }

  static func demo(options: IslandOptions, at now: Date = .now) -> Self {
    var sample = options
    if !sample.lockWidgets {
      sample.lockFocus = true
      sample.lockBattery = true
      sample.lockPlayer = true
      sample.lockArtwork = true
      sample.lockWeather = true
      sample.weatherEnabled = true
    }
    sample.lockWidgets = true
    let status = IslandSystemState(
      power: .init(level: 86, external: false, lowPower: false),
      output: .init(
        device: 0, name: "无线耳机", volume: nil, muted: false, adjustable: false, wireless: true),
      focused: true)
    return make(
      options: sample, status: status, nowPlaying: .demo(at: now),
      nextStart: now.addingTimeInterval(1200), weather: "21°  多云", now: now)
      ?? .init(items: [.init(symbol: "lock", text: "未选择组件")])
  }
}
