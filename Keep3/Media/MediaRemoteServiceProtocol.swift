import Foundation

/// Revisions belong to the snapshot on which a user acted. The helper checks
/// both before dispatch. A successful track change may advance them afterwards.
struct MediaCommandTarget: Equatable, Sendable {
  let sessionID: String
  let capabilityRevision: UInt64
  let contentRevision: UInt64
  let requiresClient: Bool
}

enum MediaRemoteCommandName: String, Sendable {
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
    case .togglePlayPause:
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

  init?(
    action: MediaRemoteCommandName, value: NSNumber?, transport: MediaRemoteTransport,
    duration: TimeInterval?, contentItemIdentifier: String? = nil
  ) {
    guard transport.capabilities.contains(action.requiredCapability) else { return nil }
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
