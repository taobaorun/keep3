import Foundation

/// Encodes successive snapshots for one XPC receiver. Only artwork is sent as a delta.
struct MediaRemoteSnapshotEncoder {
  private struct ContentIdentity: Equatable {
    let sessionID: String
    let uniqueIdentifier: String?
    let title: String?
    let artist: String?
    let album: String?

    var hasMetadata: Bool {
      uniqueIdentifier != nil || title != nil || artist != nil || album != nil
    }
  }

  private var content: ContentIdentity?
  private var artwork: MediaArtworkPayload?
  private var contentRevision: UInt64 = 0
  private var artworkRevision: UInt64 = 0
  private(set) var currentSourceBundleIdentifier: String?
  private(set) var currentCapabilities: Set<MediaCapability> = []
  private(set) var currentCapabilityRevision: UInt64 = 0

  var currentSessionID: String? { content?.sessionID }
  var hasMetadata: Bool { content?.hasMetadata == true }

  mutating func snapshot(
    information: NSDictionary,
    playbackState: MediaPlaybackState,
    application: MediaRemoteRunningApplication?,
    capabilities: Set<MediaCapability>,
    sampledAt: Date = Date()
  ) -> NSDictionary? {
    let bundleID = MediaSession.bounded(
      application?.bundleIdentifier, maximum: MediaSession.maximumBundleIdentifierBytes
    )
    let uniqueID = metadata(information["kMRMediaRemoteNowPlayingInfoUniqueIdentifier"])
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

    let next = ContentIdentity(
      sessionID: sessionID, uniqueIdentifier: uniqueID,
      title: metadata(information["kMRMediaRemoteNowPlayingInfoTitle"]),
      artist: metadata(information["kMRMediaRemoteNowPlayingInfoArtist"]),
      album: metadata(information["kMRMediaRemoteNowPlayingInfoAlbum"])
    )
    let changed = content != next
    if changed {
      content = next
      contentRevision &+= 1
    }
    currentSourceBundleIdentifier = bundleID
    if capabilities != currentCapabilities {
      currentCapabilities = capabilities
      currentCapabilityRevision &+= 1
    }

    var wire: [String: Any] = [
      "protocolVersion": NSNumber(value: MediaCompatibilityReport.protocolVersion),
      "isPresent": true,
      "sessionID": sessionID,
      "playbackState": playbackState.rawValue,
      "capabilityRevision": NSNumber(value: currentCapabilityRevision),
      "contentRevision": NSNumber(value: contentRevision),
      "capabilities": capabilities.map(\.rawValue).sorted(),
    ]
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
    wire["duration"] = time(information["kMRMediaRemoteNowPlayingInfoDuration"])
    if let progress = time(information["kMRMediaRemoteNowPlayingInfoElapsedTime"]) {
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
    currentSourceBundleIdentifier = nil
    currentCapabilities = []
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
