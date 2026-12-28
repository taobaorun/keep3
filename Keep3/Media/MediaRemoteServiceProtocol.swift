import Foundation

/// Revisions belong to the snapshot on which a user acted. The helper checks
/// both before dispatch. A successful track change may advance them afterwards.
struct MediaCommandTarget: Equatable, Sendable {
  let sessionID: String
  let capabilityRevision: UInt64
  let contentRevision: UInt64
  let requiresClient: Bool
}

/// A page action or a pause after a handoff. Native command numbers and
/// the bundle chosen for the temporary route are resolved only in the helper.
struct MediaPlayerCommand: Codable, Equatable, Sendable {
  enum Action: String, Codable, CaseIterable, Sendable {
    case play, pause, previous, next

    var capability: MediaCapability {
      switch self {
      case .play, .pause: .playPause
      case .previous: .previous
      case .next: .next
      }
    }
  }

  enum Result: String, Sendable {
    case accepted, rejected
    // Only this outcome permits a process-specific menu fallback. A timeout
    // or negative acknowledgement must never issue a second command.
    case unavailable
  }

  // Never retain or transmit artwork just to verify a previous item.
  struct Item: Codable, Equatable, Sendable {
    let sessionID: String
    private let title: String?
    private let artist: String?
    private let album: String?
    private let duration: TimeInterval?

    init(_ player: MediaSession) {
      sessionID = player.sessionID
      title = player.title
      artist = player.artist
      album = player.album
      duration = player.duration
    }
  }

  let ownerID: String
  private let item: Item
  var sessionID: String { item.sessionID }
  let action: Action
  let isInterruption: Bool

  init(ownerID: String, player: MediaSession, action: Action) {
    self.ownerID = ownerID
    item = Item(player)
    self.action = action
    isInterruption = false
  }

  init(pausing previous: Item, ownerID: String) {
    self.ownerID = ownerID
    item = previous
    action = .pause
    isInterruption = true
  }

  /// The system can keep an empty player selected while Automatic displays
  /// another registered client. Remember the two distinct processes together.
  static func fallbackPlay(
    for displayed: MediaAdapterSnapshot, behind owner: MediaRemoteRunningApplication?,
    source: MediaPlaybackSource
  ) -> Self? {
    guard source == .automatic, !displayed.isSystemPlayer, displayed.playbackState == .paused,
      let owner, owner.processIdentifier > 0, !owner.bundleIdentifier.isEmpty,
      MediaApplicationRole(owner.bundleIdentifier) == .player,
      owner.bundleIdentifier != displayed.session.sourceBundleIdentifier,
      owner.processIdentifier != displayed.session.processIdentifier
    else { return nil }
    let request = Self(ownerID: owner.sessionID, player: displayed.session, action: .play)
    return request.matches(displayed) ? request : nil
  }

  func permitsResume(
    _ command: MediaRemoteCommandName, target: MediaCommandTarget, hasValue: Bool
  ) -> Bool {
    action == .play && !isInterruption && !target.requiresClient && !hasValue
      && command == .togglePlayPause && target.sessionID == sessionID
  }

  func matches(_ live: MediaAdapterSnapshot) -> Bool {
    let session = live.session
    guard !live.isSystemPlayer, sessionID != ownerID, item == Item(session),
      session.processIdentifier != nil, session.hasPlayableItem,
      MediaApplicationRole(session.sourceBundleIdentifier) == .player,
      session.capabilities.contains(action.capability), !isInterruption || action == .pause
    else { return false }
    switch action {
    case .play: return live.playbackState == .paused
    case .pause: return live.playbackState == .playing
    case .previous, .next: return live.playbackState == .playing || live.playbackState == .paused
    }
  }
}

enum MediaRemoteCommandName: String, Sendable {
  case pause
  case togglePlayPause
  case next
  case previous
  case shuffle
  case repeatMode
  case seek
  case playbackRate
  case skipForward
  case skipBackward
  case favorite
  case repeatOne

  var isItemAction: Bool { self == .favorite || self == .repeatOne }

  var requiredCapability: MediaCapability {
    switch self {
    case .pause, .togglePlayPause:
      return .playPause
    case .next:
      return .next
    case .previous:
      return .previous
    case .shuffle:
      return .shuffle
    case .repeatMode:
      return .repeatMode
    case .seek:
      return .seek
    case .playbackRate:
      return .playbackRate
    case .skipForward:
      return .skipForward
    case .skipBackward:
      return .skipBackward
    case .favorite:
      return .favorite
    case .repeatOne:
      return .repeatOne
    }
  }

  var commandValue: Int32 {
    switch self {
    case .pause:
      return 1
    case .togglePlayPause:
      return 2
    case .next:
      return 4
    case .previous:
      return 5
    case .shuffle:
      return 6
    case .repeatMode:
      return 7
    case .seek:
      return 24
    case .playbackRate:
      return 19
    case .skipForward:
      return 17
    case .skipBackward:
      return 18
    case .favorite:
      return 21
    case .repeatOne:
      return 25
    }
  }
}

/// Validates both ends of the XPC request against the most recent player.
/// No option keys or native command numbers are accepted from the app.
struct MediaRemoteDispatch: Equatable, Sendable {
  let command: Int32
  let options: [String: Double]
  private(set) var contentItemIdentifier: String?
  private(set) var undoLike: Bool?
  private(set) var selectedRepeatMode: MediaRepeatMode?

  var nativeOptions: NSDictionary? {
    var result: [String: Any] = options
    if let undoLike { result["kMRMediaRemoteOptionIsNegative"] = undoLike }
    if let selectedRepeatMode {
      result["kMRMediaRemoteOptionRepeatMode"] = NSNumber(value: selectedRepeatMode.rawValue)
    }
    if let contentItemIdentifier {
      result["kMRMediaRemoteOptionContentItemID"] = contentItemIdentifier
    }
    return result.isEmpty ? nil : result as NSDictionary
  }

  // Prefer an idempotent play/pause after the live item and state have
  // been checked. Some players advertise only the combined command.
  init?(playerAction: MediaPlayerCommand.Action, transport: MediaRemoteTransport) {
    guard transport.capabilities.contains(playerAction.capability) else { return nil }
    switch playerAction {
    case .play:
      command = transport.supportsPlay ? 0 : MediaRemoteCommandName.togglePlayPause.commandValue
    case .pause:
      command = transport.supportsPause ? 1 : MediaRemoteCommandName.togglePlayPause.commandValue
    case .previous: command = MediaRemoteCommandName.previous.commandValue
    case .next: command = MediaRemoteCommandName.next.commandValue
    }
    guard !transport.disabledCommands.contains(command) else { return nil }
    options = [:]
  }

  init?(
    action: MediaRemoteCommandName, value: NSNumber?, transport: MediaRemoteTransport,
    duration: TimeInterval?, contentItemIdentifier: String? = nil
  ) {
    guard transport.capabilities.contains(action.requiredCapability) else { return nil }
    if action == .pause, transport.disabledCommands.contains(action.commandValue) { return nil }
    let number = value?.finiteDoubleExcludingBoolean
    switch action {
    case .favorite, .repeatOne:
      guard value == nil else { return nil }
      self.contentItemIdentifier = contentItemIdentifier
      command = action.commandValue
      options = [:]
      if action == .favorite {
        guard let current = transport.isFavorite else { return nil }
        // Removing a like is a negative LikeTrack, never DislikeTrack.
        undoLike = current
      } else {
        guard let current = transport.repeatMode else { return nil }
        selectedRepeatMode = current.toggledOne
      }
    case .seek:
      guard let number, number >= 0, let duration, duration > 0, number <= duration else {
        return nil
      }
      command = action.commandValue
      options = ["kMRMediaRemoteOptionPlaybackPosition": number]
    case .playbackRate:
      guard let number, transport.rates.contains(number) else { return nil }
      command = action.commandValue
      options = ["kMRMediaRemoteOptionPlaybackRate": number]
    case .skipForward, .skipBackward:
      guard let skip = action == .skipForward ? transport.forward : transport.backward,
        number == skip.interval
      else { return nil }
      command = skip.value
      options =
        skip.value == action.commandValue
        ? ["kMRMediaRemoteOptionSkipInterval": skip.interval] : [:]
    default:
      guard value == nil else { return nil }
      command = action.commandValue
      options = [:]
    }
  }
}

@objc(MediaRemoteClientProtocol)
protocol MediaRemoteClientProtocol: AnyObject {
  func mediaRemoteDidUpdate(_ propertyList: NSDictionary)
}

@objc(MediaRemoteServiceProtocol)
protocol MediaRemoteServiceProtocol: AnyObject {
  func compatibilityReport(
    reply: @escaping @Sendable (NSDictionary) -> Void
  )
  func startMonitoring(
    runningApplications: NSArray,
    frontmostBundleIdentifier: String?,
    source: String,
    reply: @escaping @Sendable (Bool) -> Void
  )
  func updateWorkspaceContext(
    runningApplications: NSArray,
    frontmostBundleIdentifier: String?
  )
  func stopMonitoring()
  func otherPlayers(
    for sessionID: String,
    reply: @escaping @Sendable (NSArray?) -> Void
  )
  func sendPlayerCommand(_ request: Data, reply: @escaping @Sendable (String) -> Void)
  func sendCommand(
    _ action: String,
    sessionID: String,
    capabilityRevision: NSNumber,
    contentRevision: NSNumber,
    requiresClient: Bool,
    value: NSNumber?,
    reply: @escaping @Sendable (Bool) -> Void
  )
}

enum MediaRemoteXPCInterface {
  static func service() -> NSXPCInterface {
    NSXPCInterface(
      with: MediaRemoteServiceProtocol.self
    )
  }

  static func client() -> NSXPCInterface {
    NSXPCInterface(
      with: MediaRemoteClientProtocol.self
    )
  }
}
