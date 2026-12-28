import Foundation

/// A call can displace a music player in the system UI. Its audio is an
/// interruption, never a media card or a destination for transport commands.
enum MediaApplicationRole {
  case player, communication, meeting

  init(_ bundleID: String?) {
    switch bundleID?.lowercased() {
    case "com.apple.facetime", "com.apple.phone", "com.apple.mobilephone",
      "com.apple.avconferenced", "com.apple.telephonyutilities.callservicesd",
      "com.apple.callservicesd", "com.dingtalk.meeting",
      "5zsl2cju2t.com.dingtalk.meeting", "5zsl2cju2t.com.dingtalk.meetingbuddy",
      "us.zoom.xos", "com.tencent.meeting":
      self = .meeting
    case "com.alibaba.dingtalkmac", "dd.work.exclusive4antding",
      "com.microsoft.teams", "com.microsoft.teams2":
      self = .communication
    default:
      self = .player
    }
  }
}

/// Fixed sources are addressed as individual clients even when a different
/// player is currently handling the system transport keys.
enum MediaPlaybackSource: String, CaseIterable, Sendable {
  case automatic, system, music, spotify

  var bundleIdentifier: String? {
    switch self {
    case .automatic, .system: nil
    case .music: "com.apple.Music"
    case .spotify: "com.spotify.client"
    }
  }

  func accepts(_ identifier: String?) -> Bool {
    bundleIdentifier == nil || identifier == bundleIdentifier
  }
}

enum MediaContentKind: String, Sendable {
  case unknown, music, podcast, video, audiobook

  var usesTimeJumps: Bool {
    self == .podcast || self == .video || self == .audiobook
  }
}

enum MediaFormatBadge: String, CaseIterable, Sendable {
  case lossless, dolbyAtmos, explicit
}

/// MediaRemote uses different values from MPRepeatType. Zero means unknown.
enum MediaRepeatMode: UInt64, Sendable {
  case off = 1
  case one = 2
  case all = 3

  static func read(_ value: Any?) -> Self? {
    (value as? NSNumber)?.exactUInt64.flatMap(Self.init(rawValue:))
  }

  var toggledOne: Self { self == .one ? .off : .one }
}

struct MediaPlaybackMetadata: Equatable, Sendable {
  var kind: MediaContentKind = .unknown
  var isLive = false
  var badges: Set<MediaFormatBadge> = []
  var isFavorite: Bool?
  var repeatMode: MediaRepeatMode?

  static func read(
    _ information: NSDictionary, source: String?,
    details: MediaItemDetails? = nil
  ) -> Self {
    let type = information["kMRMediaRemoteNowPlayingInfoMediaType"] as? String
    var result = Self()
    switch type {
    case "MRMediaRemoteMediaTypePodcast": result.kind = .podcast
    case "MRMediaRemoteMediaTypeMusic": result.kind = .music
    case "MRMediaRemoteMediaTypeAudioBook": result.kind = .audiobook
    case "kMRMediaRemoteNowPlayingInfoTypeVideo": result.kind = .video
    default:
      if source == "com.apple.podcasts" { result.kind = .podcast }
      if source == "com.spotify.client",
        let url = MediaSession.validatedPublicHTTPSURL(
          information["kMRMediaRemoteNowPlayingInfoExternalContentIdentifier"] as? String),
        url.host?.lowercased() == "open.spotify.com", url.pathComponents.count == 3,
        url.pathComponents[1] == "episode"
      {
        result.kind = .podcast
      }
    }
    result.isLive = flag(information["kMRMediaRemoteNowPlayingInfoIsAlwaysLive"])
    if flag(information["kMRMediaRemoteNowPlayingInfoIsExplicitTrack"]) {
      result.badges.insert(.explicit)
    }
    if let details, details.matches(information) {
      result.badges.formUnion(details.badges)
      result.isLive = result.isLive || details.isLive
    }
    return result
  }

  static func flag(_ value: Any?) -> Bool {
    optionalFlag(value) == true
  }

  static func optionalFlag(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber else { return nil }
    if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
    switch number.exactUInt64 {
    case 0: return false
    case 1: return true
    default: return nil
    }
  }
}

/// Only active item properties are considered. Alternative encodings, device
/// spatialization, channel count and a service's catalog do not describe playback.
struct MediaItemDetails: Equatable, Sendable {
  let identifier: String?
  let title: String?
  let artist: String?
  let album: String?
  let isLive: Bool
  let badges: Set<MediaFormatBadge>

  init(
    identifier: String?, title: String?, artist: String?, album: String?,
    isLive: Bool, isExplicit: Bool, activeFormat: NSDictionary?
  ) {
    self.identifier = identifier
    self.title = title
    self.artist = artist
    self.album = album
    self.isLive = isLive
    var badges: Set<MediaFormatBadge> = isExplicit ? [.explicit] : []
    let tier = (activeFormat?["tier"] as? NSNumber)?.exactUInt64
    let codec = (activeFormat?["codec"] as? NSNumber)?.exactUInt64
    // MediaRemote active tiers 2 and 3 are lossless and high-resolution lossless.
    // The codec values are the Core Audio identifiers 'alac' and 'flac'.
    if tier == 2 || tier == 3 || codec == 0x616C_6163 || codec == 0x666C_6163 {
      badges.insert(.lossless)
    }
    // Rendering mode 5 is Dolby Atmos. Other spatial formats have separate modes.
    if (activeFormat?["renderingMode"] as? NSNumber)?.exactUInt64 == 5 {
      badges.insert(.dolbyAtmos)
    }
    self.badges = badges
  }

  func matches(_ information: NSDictionary) -> Bool {
    let candidate = information["kMRMediaRemoteNowPlayingInfoContentItemIdentifier"] as? String
    if let candidate, !candidate.isEmpty, let identifier, !identifier.isEmpty,
      candidate != identifier
    {
      return false
    }
    guard let title, !title.isEmpty,
      title == information["kMRMediaRemoteNowPlayingInfoTitle"] as? String
    else { return false }
    if let currentArtist = information["kMRMediaRemoteNowPlayingInfoArtist"] as? String,
      !currentArtist.isEmpty, currentArtist != artist
    {
      return false
    }
    if let currentAlbum = information["kMRMediaRemoteNowPlayingInfoAlbum"] as? String,
      !currentAlbum.isEmpty, currentAlbum != album
    {
      return false
    }
    return true
  }
}

struct MediaSkipCommand: Equatable, Sendable {
  let value: Int32
  let interval: TimeInterval

  static func preferredInterval(in options: NSDictionary?) -> TimeInterval {
    let intervals = options?["kMRMediaRemoteCommandInfoPreferredIntervalsKey"] as? [NSNumber]
    if let preferred = intervals?.lazy.compactMap(validInterval).first { return preferred }
    return validInterval(options?["kMRMediaRemoteCommandInfoSkipInterval"] as? NSNumber) ?? 15
  }

  static func validInterval(_ number: NSNumber?) -> TimeInterval? {
    guard let value = number?.finiteDoubleExcludingBoolean,
      (1...600).contains(value)
    else { return nil }
    return value
  }
}

/// The helper retains the actual transport commands. Only validated choices
/// are exposed to the app, and their revision changes with the available choices.
struct MediaRemoteTransport: Equatable, Sendable {
  var capabilities: Set<MediaCapability> = []
  var rates: [Double] = []
  var forward: MediaSkipCommand?
  var backward: MediaSkipCommand?
  private(set) var isFavorite: Bool?
  private(set) var repeatMode: MediaRepeatMode?
  // Legacy metadata can outlive the player's latest command list.
  private(set) var supportsPlay = false
  private(set) var supportsPause = false
  private(set) var disabledCommands: Set<Int32> = []

  mutating func noteDisabled(_ command: Int32) {
    switch command {
    case 0, 1, 2, 12, 13, 17, 18, 21, 24, 25: disabledCommands.insert(command)
    default: break
    }
  }

  mutating func include(command: Int32, options: NSDictionary?) {
    switch command {
    case 0: supportsPlay = true
    case 1: supportsPause = true
    case 21:
      let active = options?["kMRMediaRemoteCommandInfoIsActiveKey"]
      isFavorite = MediaPlaybackMetadata.optionalFlag(active)
      if active != nil && isFavorite == nil {
        noteDisabled(command)
        return
      }
      capabilities.insert(.favorite)
    case 25:
      if let advertised = options?["kMRMediaRemoteCommandInfoSupportedRepeatModes"] {
        guard let modes = advertised as? [NSNumber], modes.count <= 16,
          Set(modes.compactMap(MediaRepeatMode.read)).isSuperset(of: [.off, .one])
        else {
          noteDisabled(command)
          return
        }
      }
      let current = options?["kMRMediaRemoteCommandInfoRepeatMode"]
      repeatMode = MediaRepeatMode.read(current)
      if current != nil && repeatMode == nil {
        noteDisabled(command)
        return
      }
      capabilities.insert(.repeatOne)
    case 19:
      let values = options?["kMRMediaRemoteCommandInfoSupportedPlaybackRates"] as? [NSNumber]
      rates = Self.validRates(values ?? [])
      if !rates.isEmpty { capabilities.insert(.playbackRate) }
    case 17, 18:
      let skip = MediaSkipCommand(
        value: command, interval: MediaSkipCommand.preferredInterval(in: options))
      if command == 17 { forward = skip } else { backward = skip }
    case 12, 14:
      if backward == nil {
        backward = .init(value: command, interval: command == 12 ? 15 : 30)
      }
    case 13, 15:
      if forward == nil {
        forward = .init(value: command, interval: command == 13 ? 15 : 30)
      }
    default:
      if let capability = MediaRemoteCapabilityPolicy.capability(forEnabledCommand: command) {
        capabilities.insert(capability)
      }
    }
  }

  static func validRates(_ values: [NSNumber]) -> [Double] {
    guard values.count <= 32 else { return [] }
    return Set(
      values.compactMap(\.finiteDoubleExcludingBoolean).filter {
        (0.1...8).contains($0)
      }
    ).sorted()
  }

  func resolved(in information: NSDictionary, metadata: MediaPlaybackMetadata) -> Self {
    var result = self
    result.resolveItemActions(in: information, metadata: metadata)
    if metadata.isLive
      || MediaPlaybackMetadata.flag(
        information["kMRMediaRemoteNowPlayingInfoProhibitsSkip"])
    {
      result.forward = nil
      result.backward = nil
      result.capabilities.subtract([.seek, .skipForward, .skipBackward])
    } else {
      if forward == nil, disabledCommands.isDisjoint(with: [13, 17]),
        MediaPlaybackMetadata.flag(
          information["kMRMediaRemoteNowPlayingInfoSupportsFastForward15Seconds"])
      {
        result.forward = .init(value: 13, interval: 15)
      }
      if backward == nil, disabledCommands.isDisjoint(with: [12, 18]),
        MediaPlaybackMetadata.flag(
          information["kMRMediaRemoteNowPlayingInfoSupportsRewind15Seconds"])
      {
        result.backward = .init(value: 12, interval: 15)
      }
      if result.forward != nil { result.capabilities.insert(.skipForward) }
      if result.backward != nil { result.capabilities.insert(.skipBackward) }
    }
    if metadata.isLive || rates.isEmpty {
      result.rates = []
      result.capabilities.remove(.playbackRate)
    }
    return result
  }

  mutating func removeItemActions() {
    capabilities.subtract([.favorite, .repeatOne])
    isFavorite = nil
    repeatMode = nil
  }

  private mutating func resolveItemActions(
    in information: NSDictionary, metadata: MediaPlaybackMetadata
  ) {
    guard !metadata.isLive,
      !MediaPlaybackMetadata.flag(information["kMRMediaRemoteNowPlayingInfoIsAdvertisement"])
    else {
      removeItemActions()
      return
    }
    // An enabled command is necessary. Older metadata may supply a missing
    // state, but cannot enable an action or override contradictory evidence.
    let supported = information["kMRMediaRemoteNowPlayingInfoSupportsIsLiked"]
    let liked = information["kMRMediaRemoteNowPlayingInfoIsLiked"]
    let current = information["kMRMediaRemoteNowPlayingInfoRepeatMode"]
    if capabilities.contains(.favorite), !disabledCommands.contains(21),
      supported == nil || MediaPlaybackMetadata.optionalFlag(supported) == true,
      let state = isFavorite ?? MediaPlaybackMetadata.optionalFlag(liked),
      liked == nil || MediaPlaybackMetadata.optionalFlag(liked) == state
    {
      isFavorite = state
    } else {
      capabilities.remove(.favorite)
      isFavorite = nil
    }
    if capabilities.contains(.repeatOne), !disabledCommands.contains(25),
      let mode = repeatMode ?? MediaRepeatMode.read(current),
      current == nil || MediaRepeatMode.read(current) == mode
    {
      repeatMode = mode
    } else {
      capabilities.remove(.repeatOne)
      repeatMode = nil
    }
  }

  func sameControls(as other: Self) -> Bool {
    var comparable = self
    comparable.isFavorite = other.isFavorite
    comparable.repeatMode = other.repeatMode
    return comparable == other
  }
}
