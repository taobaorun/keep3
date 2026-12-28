import Foundation

enum MediaRemotePlayerIdentity {
  case unidentifiedClient
  case registered(bundleID: String?, pid: Int32?)
  case system(pid: Int32, clientBundleID: String?, clientPID: Int32?)

  static func active(
    pid: Int32, client: AnyObject?,
    bundleIdentifier: (AnyObject) -> String?,
    processIdentifier: (AnyObject) -> Int32?
  ) -> Self {
    guard let client else {
      return .system(pid: pid, clientBundleID: nil, clientPID: nil)
    }
    // A missing optional getter also returns nil. Preserve the fact that the
    // system supplied a concrete client, even if both identity fields are absent.
    guard let id = bundleIdentifier(client), !id.isEmpty,
      let actual = processIdentifier(client), actual > 0, actual == pid
    else { return .unidentifiedClient }
    return .system(pid: pid, clientBundleID: id, clientPID: actual)
  }

  /// The system can supply a verified global PID without a client object.
  /// A concrete client with incomplete identity is not a global fallback.
  var systemOnly: Bool {
    if case .system(_, nil, nil) = self { return true }
    return false
  }

  /// A dormant registered player can resume if the system has no target.
  /// Once another process owns transport, even a per-client send can be redirected.
  func permitsTransport(systemPID: Int32) -> Bool {
    guard case .registered(let id, let pid) = self, let id, !id.isEmpty, let pid, pid > 0
    else { return false }
    return systemPID <= 0 || systemPID == pid
  }

  func processIdentifier(for bundleID: String) -> Int32? {
    switch self {
    case .unidentifiedClient: return nil
    case .registered(let clientBundleID, let pid):
      guard clientBundleID == bundleID, let pid, pid > 0 else { return nil }
      return pid
    case .system(let pid, let clientBundleID, let clientPID):
      guard pid > 0, systemOnly || (clientBundleID == bundleID && clientPID == pid)
      else { return nil }
      return pid
    }
  }

  func matches(_ application: MediaRemoteRunningApplication?) -> Bool {
    guard let application else {
      if case .system(let pid, nil, nil) = self { return pid <= 0 }
      return false
    }
    return processIdentifier(for: application.bundleIdentifier) == application.processIdentifier
  }

  /// A workspace can include two instances, or still describe the process
  /// that was running before the screen locked.
  func application(in applications: [MediaRemoteRunningApplication])
    -> MediaRemoteRunningApplication?
  {
    applications.first(where: matches)
  }
}

enum MediaRemoteRoute {
  case client
  case system
}

/// Encodes successive snapshots for one XPC receiver. Only artwork is sent as a delta.
struct MediaRemoteSnapshotEncoder {
  struct ContentIdentity: Equatable, Sendable {
    let sessionID: String
    let uniqueIdentifier: String?
    let title: String?
    let artist: String?
    let album: String?
    let itemIdentifier: String?

    var hasMetadata: Bool {
      uniqueIdentifier != nil || itemIdentifier != nil || title != nil || artist != nil
        || album != nil
    }

    private func validID(_ identifier: String?) -> String? {
      guard let identifier else { return nil }
      let text = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty || text == "0" ? nil : identifier
    }

    var commandItemID: String? { validID(itemIdentifier) }

    var identifiesItem: Bool {
      guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return false }
      return commandItemID != nil || validID(uniqueIdentifier) != nil
    }
  }

  private var content: ContentIdentity?
  private var lastToggle: ContinuousClock.Instant?
  private var isPlaying = false
  private var artwork: MediaArtworkPayload?
  private var contentRevision: UInt64 = 0
  private var artworkRevision: UInt64 = 0
  private(set) var currentSourceBundleIdentifier: String?
  private(set) var currentTransport = MediaRemoteTransport()
  private(set) var currentDuration: TimeInterval?
  var currentCapabilities: Set<MediaCapability> { currentTransport.capabilities }
  private(set) var currentCapabilityRevision: UInt64 = 0

  var currentSessionID: String? { content?.sessionID }
  var hasMetadata: Bool { content?.hasMetadata == true }

  /// A command acknowledgement can precede the new state by a full refresh.
  /// Coalesce clicks on the unchanged button, but never withhold a retry
  /// indefinitely if the player accepts a command without updating its state.
  mutating func reserveToggle(at now: ContinuousClock.Instant) -> Bool {
    if let lastToggle, lastToggle.duration(to: now) < .milliseconds(400) { return false }
    lastToggle = now
    return true
  }

  mutating func rejectToggle(sentAt: ContinuousClock.Instant) {
    if lastToggle == sentAt { lastToggle = nil }
  }

  func accepts(
    _ target: MediaCommandTarget, source: MediaPlaybackSource,
    applications: [MediaRemoteRunningApplication]
  ) -> Bool {
    guard currentSessionID == target.sessionID,
      currentCapabilityRevision == target.capabilityRevision,
      contentRevision == target.contentRevision, source.accepts(currentSourceBundleIdentifier)
    else { return false }
    guard let bundleID = currentSourceBundleIdentifier else { return !target.requiresClient }
    return applications.contains {
      $0.bundleIdentifier == bundleID && "\(bundleID):\($0.processIdentifier)" == target.sessionID
    }
  }

  /// Check live identity again immediately before a command. The previous
  /// notification can still be queued while a different player takes over.
  func route(
    for target: MediaCommandTarget, player: MediaRemotePlayerIdentity,
    information: NSDictionary?, useSystemSeek: Bool
  ) -> MediaRemoteRoute? {
    guard currentSessionID == target.sessionID, contentRevision == target.contentRevision,
      currentCapabilityRevision == target.capabilityRevision,
      content == identity(for: target.sessionID, information: information ?? [:])
    else { return nil }
    guard let bundleID = currentSourceBundleIdentifier else {
      guard player.matches(nil), !target.requiresClient, hasMetadata else { return nil }
      return .system
    }
    guard let pid = player.processIdentifier(for: bundleID),
      "\(bundleID):\(pid)" == target.sessionID
    else { return nil }
    if player.systemOnly { return target.requiresClient ? nil : .system }
    if case .system = player, useSystemSeek, !target.requiresClient { return .system }
    return .client
  }

  /// On macOS even a command sent to an inactive client can reach the
  /// foreground player. Require a fresh system client and an exact item match.
  func interruptionDispatch(
    for target: MediaCommandTarget, player: MediaRemotePlayerIdentity, information: NSDictionary?
  ) -> MediaRemoteDispatch? {
    guard target.requiresClient, isPlaying, case .system = player, let information,
      route(for: target, player: player, information: information, useSystemSeek: false) == .client
    else { return nil }
    if let rate = information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber,
      (rate.finiteDoubleExcludingBoolean ?? 0) <= 0
    {
      return nil
    }
    return MediaRemoteDispatch(
      action: .pause, value: nil, transport: currentTransport, duration: nil)
  }

  /// Item changes require a concrete client and another read of its commands.
  /// A stale click cannot toggle a different item, process, or updated state.
  func itemDispatch(
    action: MediaRemoteCommandName, value: NSNumber?, target: MediaCommandTarget,
    bundleID: String?, pid: Int32?, information: NSDictionary?,
    liveTransport: MediaRemoteTransport?
  ) -> MediaRemoteDispatch? {
    guard action.isItemAction, !target.requiresClient, let bundleID, let pid, pid > 0,
      target.sessionID == "\(bundleID):\(pid)", let content, content.identifiesItem,
      let information, let liveTransport,
      route(
        for: target, player: .registered(bundleID: bundleID, pid: pid), information: information,
        useSystemSeek: false) == .client
    else { return nil }
    let live = liveTransport.resolved(
      in: information, metadata: .read(information, source: bundleID))
    guard currentTransport.capabilities.contains(action.requiredCapability),
      live.capabilities.contains(action.requiredCapability),
      action == .favorite
        ? live.isFavorite == currentTransport.isFavorite
        : live.repeatMode == currentTransport.repeatMode
    else { return nil }
    return MediaRemoteDispatch(
      action: action, value: value, transport: live, duration: nil,
      contentItemIdentifier: content.commandItemID)
  }

  func identity(for sessionID: String, information: NSDictionary) -> ContentIdentity {
    ContentIdentity(
      sessionID: sessionID, uniqueIdentifier: uniqueIdentifier(in: information),
      title: metadata(information["kMRMediaRemoteNowPlayingInfoTitle"]),
      artist: metadata(information["kMRMediaRemoteNowPlayingInfoArtist"]),
      album: metadata(information["kMRMediaRemoteNowPlayingInfoAlbum"]),
      itemIdentifier: metadata(information["kMRMediaRemoteNowPlayingInfoContentItemIdentifier"]))
  }

  private func uniqueIdentifier(in information: NSDictionary) -> String? {
    let value = information["kMRMediaRemoteNowPlayingInfoUniqueIdentifier"]
    if let numeric = (value as? NSNumber)?.exactUInt64 { return String(numeric) }
    return metadata(value)
  }

  mutating func snapshot(
    information: NSDictionary,
    playbackState: MediaPlaybackState,
    application: MediaRemoteRunningApplication?,
    capabilities: Set<MediaCapability>,
    sampledAt: Date = Date()
  ) -> NSDictionary? {
    snapshot(
      information: information, playbackState: playbackState, application: application,
      transport: .init(capabilities: capabilities), sampledAt: sampledAt)
  }

  mutating func snapshot(
    information: NSDictionary,
    playbackState: MediaPlaybackState,
    application: MediaRemoteRunningApplication?,
    transport: MediaRemoteTransport,
    isSystemPlayer: Bool = true,
    details: MediaItemDetails? = nil,
    sampledAt: Date = Date()
  ) -> NSDictionary? {
    let bundleID = MediaSession.bounded(
      application?.bundleIdentifier, maximum: MediaSession.maximumBundleIdentifierBytes
    )
    let uniqueID = uniqueIdentifier(in: information)
    let candidate: String
    if let bundleID, let application {
      candidate = "\(bundleID):\(application.processIdentifier)"
    } else if let uniqueID {
      candidate = "media:\(uniqueID)"
    } else {
      candidate = "media:global"
    }
    guard
      let sessionID = MediaSession.bounded(
        candidate, maximum: MediaSession.maximumSessionIDBytes
      )
    else { return nil }

    let next = identity(for: sessionID, information: information)
    let changed = content != next
    if changed {
      content = next
      contentRevision &+= 1
    }
    currentSourceBundleIdentifier = bundleID
    let playback = MediaPlaybackMetadata.read(information, source: bundleID, details: details)
    var resolved = transport.resolved(in: information, metadata: playback)
    if bundleID == nil || !next.identifiesItem { resolved.removeItemActions() }
    // A new track may have a different favorite state. Preserve track-change
    // confirmation when the set of controls is unchanged. Within one item,
    // changes invalidate any in-flight toggle for the former state.
    if !resolved.sameControls(as: currentTransport) || (!changed && resolved != currentTransport) {
      currentCapabilityRevision &+= 1
    }
    currentTransport = resolved
    if changed || isPlaying != (playbackState == .playing) { lastToggle = nil }
    isPlaying = playbackState == .playing

    var wire: [String: Any] = [
      "protocolVersion": NSNumber(value: MediaCompatibilityReport.protocolVersion),
      "isPresent": true,
      "isSystemPlayer": isSystemPlayer,
      "sessionID": sessionID,
      "playbackState": playbackState.rawValue,
      "capabilityRevision": NSNumber(value: currentCapabilityRevision),
      "contentRevision": NSNumber(value: contentRevision),
      "capabilities": resolved.capabilities.map(\.rawValue).sorted(),
      "contentKind": playback.kind.rawValue,
      "isLive": playback.isLive,
      "badges": playback.badges.map(\.rawValue).sorted(),
    ]
    if !resolved.rates.isEmpty { wire["playbackRates"] = resolved.rates }
    wire["isFavorite"] = resolved.isFavorite
    wire["repeatMode"] = resolved.repeatMode?.rawValue
    wire["skipForwardInterval"] = resolved.forward?.interval
    wire["skipBackwardInterval"] = resolved.backward?.interval
    wire["title"] = next.title
    wire["artist"] = next.artist
    wire["album"] = next.album
    wire["sourceBundleIdentifier"] = bundleID
    wire["applicationName"] = MediaSession.bounded(
      application?.applicationName, maximum: MediaSession.maximumApplicationNameBytes
    )
    wire["publicShareURL"] = MediaSession.bounded(
      information["kMRMediaRemoteNowPlayingInfoExternalContentIdentifier"] as? String,
      maximum: 2_048
    )
    // A paused player's zero rate is not a selected speed.
    if let rate = (information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?
      .finiteDoubleExcludingBoolean, (0.1...8).contains(rate)
    {
      wire["playbackRate"] = rate
    }
    currentDuration =
      playback.isLive
      ? nil
      : time(information["kMRMediaRemoteNowPlayingInfoDuration"]).flatMap {
        $0.doubleValue <= MediaSession.maximumDuration ? $0.doubleValue : nil
      }
    wire["duration"] = currentDuration
    if !playback.isLive, let progress = time(information["kMRMediaRemoteNowPlayingInfoElapsedTime"])
    {
      wire["progress"] = progress
      wire["progressSampleTimestamp"] = NSNumber(value: sampledAt.timeIntervalSince1970)
    }

    let update = updateArtwork(from: information, contentChanged: changed)
    wire["artworkUpdate"] = update.rawValue
    wire["artworkRevision"] = NSNumber(value: artworkRevision)
    if update == .replace {
      wire["artworkData"] = artwork?.data
      wire["artworkMIMEType"] = artwork?.mimeType
    }
    return wire as NSDictionary
  }

  mutating func unavailable() -> NSDictionary {
    clearSession()
    return [
      "protocolVersion": NSNumber(value: MediaCompatibilityReport.protocolVersion),
      "isPresent": false,
      "contentRevision": NSNumber(value: contentRevision),
      "artworkRevision": NSNumber(value: artworkRevision),
    ]
  }

  mutating func resetMonitoring() {
    clearSession()
    currentCapabilityRevision = 0
  }

  private mutating func clearSession() {
    content = nil
    lastToggle = nil
    isPlaying = false
    currentSourceBundleIdentifier = nil
    currentTransport = .init()
    currentDuration = nil
    // The receiver also drops its cached cover on an unavailable snapshot.
    artwork = nil
  }

  private mutating func updateArtwork(
    from information: NSDictionary, contentChanged: Bool
  ) -> MediaArtworkWireUpdate {
    guard let data = information["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data,
      !data.isEmpty, data.count <= MediaSession.maximumArtworkBytes
    else {
      guard contentChanged else { return .unchanged }
      if artwork != nil { artworkRevision &+= 1 }
      artwork = nil
      return .clear
    }
    let next = MediaArtworkPayload(
      data: data,
      mimeType: MediaSession.bounded(
        information["kMRMediaRemoteNowPlayingInfoArtworkMIMEType"] as? String,
        maximum: MediaSession.maximumMimeTypeBytes
      )
    )
    guard artwork != next else { return .unchanged }
    artwork = next
    artworkRevision &+= 1
    return .replace
  }

  private func metadata(_ value: Any?) -> String? {
    MediaSession.bounded(value as? String, maximum: MediaSession.maximumMetadataBytes)
  }

  private func time(_ value: Any?) -> NSNumber? {
    guard let seconds = (value as? NSNumber)?.finiteDoubleExcludingBoolean, seconds >= 0
    else { return nil }
    return NSNumber(value: seconds)
  }
}
