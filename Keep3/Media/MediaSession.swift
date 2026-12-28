import Foundation

extension NSNumber {
  var exactUInt64: UInt64? {
    guard CFGetTypeID(self) != CFBooleanGetTypeID(), doubleValue.isFinite else {
      return nil
    }
    var value = decimalValue
    guard !NSDecimalIsNotANumber(&value), value >= 0 else {
      return nil
    }
    var rounded = Decimal()
    NSDecimalRound(&rounded, &value, 0, .down)
    guard rounded == value,
      value <= Decimal(string: "18446744073709551615")!
    else {
      return nil
    }
    return NSDecimalNumber(decimal: value).uint64Value
  }

  var finiteDoubleExcludingBoolean: Double? {
    guard CFGetTypeID(self) != CFBooleanGetTypeID(),
      doubleValue.isFinite
    else {
      return nil
    }
    return doubleValue
  }
}

enum MediaCapability: String, CaseIterable, Codable, Hashable, Sendable {
  case playPause
  case previous
  case next
  case seek
  case playbackRate
  case skipForward
  case skipBackward
  case favorite
  case shuffle
  case repeatMode
  case repeatOne
  case copySource
}

enum MediaRemoteCapabilityPolicy {
  static func capability(forEnabledCommand command: Int32) -> MediaCapability? {
    switch command {
    case 2:
      return .playPause
    case 4:
      return .next
    case 5:
      return .previous
    case 6:
      return .shuffle
    case 7:
      return .repeatMode
    case 24:
      return .seek
    default:
      return nil
    }
  }

  static func capabilities(
    forEnabledCommands commands: [Int32],
    independentTransports: Set<MediaCapability>
  ) -> Set<MediaCapability> {
    Set(commands.compactMap(capability(forEnabledCommand:)))
      .union(independentTransports)
  }
}

enum MediaPlaybackState: String, Codable, Equatable, Sendable {
  case playing
  case paused
  case stopped
  case interrupted
  case unknown
}

enum MediaArtworkWireUpdate: String, Sendable {
  case unchanged
  case replace
  case clear
}

struct MediaArtworkPayload: Equatable, Sendable {
  let data: Data
  let mimeType: String?
}

struct MediaSession: Equatable, Sendable {
  static let maximumArtworkBytes = 5_000_000
  static let maximumDuration: TimeInterval = 31_536_000
  static let maximumSessionIDBytes = 128
  static let maximumBundleIdentifierBytes = 255
  static let maximumMetadataBytes = 512
  static let maximumApplicationNameBytes = 128
  static let maximumMimeTypeBytes = 128

  let sessionID: String
  let sourceBundleIdentifier: String?
  let title: String?
  let artist: String?
  let album: String?
  let applicationName: String?
  let publicShareURL: URL?
  private(set) var artworkData: Data?
  private(set) var artworkMIMEType: String?
  let duration: TimeInterval?
  let progress: TimeInterval?
  let progressSampleDate: Date?
  let reportedPlaybackRate: Double?
  var playbackRate: Double { reportedPlaybackRate ?? 1 }
  let playbackRates: [Double]
  let skipForwardInterval: TimeInterval?
  let skipBackwardInterval: TimeInterval?
  let metadata: MediaPlaybackMetadata
  let capabilities: Set<MediaCapability>

  var processIdentifier: Int32? {
    guard let id = sourceBundleIdentifier, !id.isEmpty,
      let pid = Int32(sessionID.dropFirst(id.count + 1)), pid > 0,
      sessionID == "\(id):\(pid)"
    else { return nil }
    return pid
  }

  // QuickTime frequently publishes a timeline without a title or artwork.
  var hasPlayableItem: Bool {
    title != nil || artist != nil || (duration ?? 0) > 0 || metadata.isLive
  }

  func reusingCover(from previous: Self?) -> Self {
    guard artworkData == nil, let previous, previous.sessionID == sessionID,
      title != nil, previous.title == title, previous.artist == artist, previous.album == album
    else { return self }
    var result = self
    result.artworkData = previous.artworkData
    result.artworkMIMEType = previous.artworkMIMEType
    return result
  }

  static func normalize(_ wire: MediaSessionWirePayload) -> MediaSession? {
    guard
      let sessionID = bounded(
        wire.sessionID,
        maximum: maximumSessionIDBytes
      )
    else { return nil }
    let duration =
      wire.metadata.isLive
      ? nil
      : wire.duration.flatMap {
        $0.isFinite && (0...maximumDuration).contains($0) ? $0 : nil
      }
    let progress =
      wire.metadata.isLive
      ? nil
      : wire.progress.flatMap {
        $0.isFinite && $0 >= 0 && (duration == nil || $0 <= duration!) ? $0 : nil
      }
    var capabilities = Set(wire.capabilities.compactMap(MediaCapability.init(rawValue:)))
    let source = bounded(wire.sourceBundleIdentifier, maximum: maximumBundleIdentifierBytes)
    if source == nil { capabilities.subtract([.favorite, .repeatOne]) }
    if wire.metadata.isLive {
      capabilities.subtract([
        .seek, .playbackRate, .skipForward, .skipBackward, .favorite, .repeatOne,
      ])
    }
    if wire.metadata.isFavorite == nil { capabilities.remove(.favorite) }
    if wire.metadata.repeatMode == nil { capabilities.remove(.repeatOne) }
    let rates =
      capabilities.contains(.playbackRate)
      ? MediaRemoteTransport.validRates(wire.playbackRates.map(NSNumber.init(value:))) : []
    let forward =
      capabilities.contains(.skipForward)
      ? MediaSkipCommand.validInterval(wire.skipForwardInterval.map(NSNumber.init(value:))) : nil
    let backward =
      capabilities.contains(.skipBackward)
      ? MediaSkipCommand.validInterval(wire.skipBackwardInterval.map(NSNumber.init(value:))) : nil
    if rates.isEmpty { capabilities.remove(.playbackRate) }
    if forward == nil { capabilities.remove(.skipForward) }
    if backward == nil { capabilities.remove(.skipBackward) }
    let progressSampleDate =
      progress == nil
      ? nil
      : wire.progressSampleDate.flatMap {
        $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil
      }
    return .init(
      sessionID: sessionID,
      sourceBundleIdentifier: source,
      title: bounded(wire.title, maximum: maximumMetadataBytes),
      artist: bounded(wire.artist, maximum: maximumMetadataBytes),
      album: bounded(wire.album, maximum: maximumMetadataBytes),
      applicationName: bounded(
        wire.applicationName,
        maximum: maximumApplicationNameBytes
      ),
      publicShareURL: validatedPublicHTTPSURL(wire.publicShareURL),
      artworkData: wire.artworkData.flatMap {
        $0.isEmpty || $0.count > Self.maximumArtworkBytes ? nil : $0
      },
      artworkMIMEType: bounded(
        wire.artworkMIMEType,
        maximum: maximumMimeTypeBytes
      ),
      duration: duration,
      progress: progress,
      progressSampleDate: progressSampleDate,
      reportedPlaybackRate: wire.playbackRate.flatMap { (0.1...8).contains($0) ? $0 : nil },
      playbackRates: rates, skipForwardInterval: forward, skipBackwardInterval: backward,
      metadata: wire.metadata, capabilities: capabilities
    )
  }

  static func bounded(_ value: String?, maximum: Int) -> String? {
    guard let value else { return nil }
    guard !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
      !value.isEmpty,
      value.utf8.count <= maximum
    else { return nil }
    return value
  }

  static func validatedPublicHTTPSURL(_ value: String?) -> URL? {
    guard let value = bounded(value, maximum: 2_048),
      let components = URLComponents(string: value),
      components.scheme?.lowercased() == "https",
      components.user == nil,
      components.password == nil,
      components.port == nil || components.port == 443,
      let host = components.host?.lowercased(),
      isPublicHost(host),
      let url = components.url
    else {
      return nil
    }
    return url
  }

  private static func isPublicHost(_ host: String) -> Bool {
    guard !host.isEmpty,
      host != "localhost",
      !host.hasSuffix(".localhost"),
      !host.hasSuffix(".local"),
      !host.hasSuffix(".internal"),
      !host.hasSuffix(".home"),
      !host.hasSuffix(".lan")
    else {
      return false
    }

    if host.contains(":") {
      return false
    }

    let hostParts = host.split(
      separator: ".",
      omittingEmptySubsequences: false
    )
    let octets = hostParts.compactMap { UInt8($0) }
    if octets.count == 4 {
      let first = octets[0]
      let second = octets[1]
      return first != 0
        && first != 10
        && first != 127
        && first < 224
        && !(first == 100 && (64...127).contains(second))
        && !(first == 169 && second == 254)
        && !(first == 172 && (16...31).contains(second))
        && !(first == 192 && second == 168)
        && !(first == 198 && (second == 18 || second == 19))
        && !(first == 192 && second == 0 && octets[2] == 2)
        && !(first == 198 && second == 51 && octets[2] == 100)
        && !(first == 203 && second == 0 && octets[2] == 113)
    }
    if host.unicodeScalars.allSatisfy({
      CharacterSet.decimalDigits.contains($0) || $0 == "."
    }) {
      return false
    }

    return host.contains(".")
  }
}

struct MediaSessionSnapshot: Equatable, Sendable {
  let session: MediaSession
  let playbackState: MediaPlaybackState
  let isSystemPlayer: Bool
  let subscriptionEpoch: UInt64
  let capabilityRevision: UInt64
  let contentRevision: UInt64
  let artworkRevision: UInt64

  init(
    session: MediaSession,
    playbackState: MediaPlaybackState,
    subscriptionEpoch: UInt64,
    capabilityRevision: UInt64,
    contentRevision: UInt64,
    artworkRevision: UInt64? = nil, isSystemPlayer: Bool = true
  ) {
    self.session = session
    self.playbackState = playbackState
    self.isSystemPlayer = isSystemPlayer
    self.subscriptionEpoch = subscriptionEpoch
    self.capabilityRevision = capabilityRevision
    self.contentRevision = contentRevision
    self.artworkRevision = artworkRevision ?? contentRevision
  }
}

struct MediaAdapterSnapshot: Equatable, Sendable {
  let session: MediaSession
  let playbackState: MediaPlaybackState
  let isSystemPlayer: Bool
  let capabilityRevision: UInt64
  let contentRevision: UInt64
  let artworkRevision: UInt64

  init(
    session: MediaSession,
    playbackState: MediaPlaybackState,
    capabilityRevision: UInt64,
    contentRevision: UInt64,
    artworkRevision: UInt64? = nil, isSystemPlayer: Bool = true
  ) {
    self.session = session
    self.playbackState = playbackState
    self.isSystemPlayer = isSystemPlayer
    self.capabilityRevision = capabilityRevision
    self.contentRevision = contentRevision
    self.artworkRevision = artworkRevision ?? contentRevision
  }

  init?(
    propertyList: NSDictionary,
    retainedArtwork: MediaArtworkPayload? = nil
  ) {
    let artworkUpdate =
      (propertyList["artworkUpdate"] as? String)
      .flatMap(MediaArtworkWireUpdate.init(rawValue:))
      ?? (propertyList["artworkData"] is Data ? .replace : .clear)
    let artwork: MediaArtworkPayload?
    switch artworkUpdate {
    case .unchanged:
      artwork = retainedArtwork
    case .replace:
      artwork = (propertyList["artworkData"] as? Data).map {
        MediaArtworkPayload(
          data: $0,
          mimeType: propertyList["artworkMIMEType"] as? String
        )
      }
    case .clear:
      artwork = nil
    }

    guard
      let protocolVersion = propertyList["protocolVersion"] as? NSNumber,
      protocolVersion.exactUInt64
        == UInt64(MediaCompatibilityReport.protocolVersion),
      propertyList["isPresent"] as? Bool == true,
      let sessionID = propertyList["sessionID"] as? String,
      let playbackValue = propertyList["playbackState"] as? String,
      let playbackState = MediaPlaybackState(rawValue: playbackValue),
      let capabilityNumber = propertyList["capabilityRevision"] as? NSNumber,
      let capabilityRevision = capabilityNumber.exactUInt64,
      let contentNumber = propertyList["contentRevision"] as? NSNumber,
      let contentRevision = contentNumber.exactUInt64,
      let capabilities = propertyList["capabilities"] as? [String],
      let session = MediaSession.normalize(
        .init(
          sessionID: sessionID,
          sourceBundleIdentifier:
            propertyList["sourceBundleIdentifier"] as? String,
          title: propertyList["title"] as? String,
          artist: propertyList["artist"] as? String,
          album: propertyList["album"] as? String,
          applicationName: propertyList["applicationName"] as? String,
          publicShareURL: propertyList["publicShareURL"] as? String,
          artworkData: artwork?.data,
          artworkMIMEType: artwork?.mimeType,
          duration: (propertyList["duration"] as? NSNumber)?
            .finiteDoubleExcludingBoolean,
          progress: (propertyList["progress"] as? NSNumber)?
            .finiteDoubleExcludingBoolean,
          progressSampleDate: (propertyList["progressSampleTimestamp"] as? NSNumber)?
            .finiteDoubleExcludingBoolean.map {
              Date(timeIntervalSince1970: $0)
            },
          capabilities: capabilities,
          playbackRate: (propertyList["playbackRate"] as? NSNumber)?.finiteDoubleExcludingBoolean,
          playbackRates: MediaRemoteTransport.validRates(
            propertyList["playbackRates"] as? [NSNumber] ?? []),
          skipForwardInterval: MediaSkipCommand.validInterval(
            propertyList["skipForwardInterval"] as? NSNumber),
          skipBackwardInterval: MediaSkipCommand.validInterval(
            propertyList["skipBackwardInterval"] as? NSNumber),
          metadata: MediaPlaybackMetadata(
            kind: (propertyList["contentKind"] as? String)
              .flatMap(MediaContentKind.init(rawValue:)) ?? .unknown,
            isLive: MediaPlaybackMetadata.flag(propertyList["isLive"]),
            badges: Set(
              (propertyList["badges"] as? [String] ?? [])
                .compactMap(MediaFormatBadge.init(rawValue:))),
            isFavorite: MediaPlaybackMetadata.optionalFlag(propertyList["isFavorite"]),
            repeatMode: MediaRepeatMode.read(propertyList["repeatMode"])
          )
        )
      )
    else {
      return nil
    }

    self.session = session
    self.playbackState = playbackState
    isSystemPlayer = propertyList["isSystemPlayer"] as? Bool ?? false
    self.capabilityRevision = capabilityRevision
    self.contentRevision = contentRevision
    if let artworkRevisionValue = propertyList["artworkRevision"] {
      guard
        let artworkNumber = artworkRevisionValue as? NSNumber,
        let artworkRevision = artworkNumber.exactUInt64
      else {
        return nil
      }
      self.artworkRevision = artworkRevision
    } else {
      self.artworkRevision = contentRevision
    }
  }
}

struct MediaSessionWirePayload: Equatable, Sendable {
  let sessionID: String
  let sourceBundleIdentifier: String?
  let title: String?
  let artist: String?
  let album: String?
  let applicationName: String?
  let publicShareURL: String?
  let artworkData: Data?
  let artworkMIMEType: String?
  let duration: TimeInterval?
  let progress: TimeInterval?
  let progressSampleDate: Date?
  let capabilities: [String]
  let playbackRate: Double?
  let playbackRates: [Double]
  let skipForwardInterval: TimeInterval?
  let skipBackwardInterval: TimeInterval?
  let metadata: MediaPlaybackMetadata

  init(
    sessionID: String,
    sourceBundleIdentifier: String?,
    title: String?,
    artist: String?,
    album: String? = nil,
    applicationName: String? = nil,
    publicShareURL: String? = nil,
    artworkData: Data? = nil,
    artworkMIMEType: String? = nil,
    duration: TimeInterval?,
    progress: TimeInterval?,
    progressSampleDate: Date? = nil,
    capabilities: [String],
    playbackRate: Double? = nil,
    playbackRates: [Double] = [],
    skipForwardInterval: TimeInterval? = nil,
    skipBackwardInterval: TimeInterval? = nil,
    metadata: MediaPlaybackMetadata = .init()
  ) {
    self.sessionID = sessionID
    self.playbackRate = playbackRate
    self.playbackRates = playbackRates
    self.skipForwardInterval = skipForwardInterval
    self.skipBackwardInterval = skipBackwardInterval
    self.metadata = metadata
    self.sourceBundleIdentifier = sourceBundleIdentifier
    self.title = title
    self.artist = artist
    self.album = album
    self.applicationName = applicationName
    self.publicShareURL = publicShareURL
    self.artworkData = artworkData
    self.artworkMIMEType = artworkMIMEType
    self.duration = duration
    self.progress = progress
    self.progressSampleDate = progressSampleDate
    self.capabilities = capabilities
  }
}
