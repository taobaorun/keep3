import Foundation

enum MediaRemoteSymbolResolver {
  enum Required: String, CaseIterable {
    case getCommand = "MRMediaRemoteCommandInfoGetCommand"
    case getEnabled = "MRMediaRemoteCommandInfoGetEnabled"
    case contentItemArtworkData = "MRContentItemGetArtworkData"
    case contentItemArtworkMIMEType = "MRContentItemGetArtworkMIMEType"
    case copySupportedCommands = "MRMediaRemoteCopySupportedCommands"
    case localOrigin = "MRMediaRemoteGetLocalOrigin"
    case client = "MRMediaRemoteGetNowPlayingClient"
    case clients = "MRMediaRemoteGetNowPlayingClients"
    case information = "MRMediaRemoteGetNowPlayingInfo"
    case informationForClient = "MRMediaRemoteGetNowPlayingInfoForClient"
    case informationForPlayer = "MRMediaRemoteGetNowPlayingInfoForPlayer"
    case playerForClient = "MRMediaRemoteGetNowPlayingPlayerForClient"
    case playing = "MRMediaRemoteGetNowPlayingApplicationIsPlaying"
    case pid = "MRMediaRemoteGetNowPlayingApplicationPID"
    case commandsForClient = "MRMediaRemoteGetSupportedCommandsForClient"
    case commandsForPlayer = "MRMediaRemoteGetSupportedCommandsForPlayer"
    case register = "MRMediaRemoteRegisterForNowPlayingNotifications"
    case requestPlaybackQueue = "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayerSync"
    case unregister = "MRMediaRemoteUnregisterForNowPlayingNotifications"
    case sendCommand = "MRMediaRemoteSendCommand"
    case sendCommandToClient = "MRMediaRemoteSendCommandToClient"
    case createClient = "MRNowPlayingClientCreate"
    case clientBundleIdentifier = "MRNowPlayingClientGetBundleIdentifier"
    case clientParentBundleIdentifier = "MRNowPlayingClientGetParentAppBundleIdentifier"
    case playerPathCreate = "MRNowPlayingPlayerPathCreate"
    case contentItemAtOffset = "MRPlaybackQueueGetContentItemAtOffset"
    case createPlaybackQueueRequest = "MRPlaybackQueueRequestCreateDefault"
    case setPlaybackQueueRequestIncludeArtwork = "MRPlaybackQueueRequestSetIncludeArtwork"
    case setPlaybackQueueRequestReturnAssets =
      "MRPlaybackQueueRequestSetReturnContentItemAssetsInUserCompletion"
  }

  static let mandatorySymbols = Required.allCases.map(\.rawValue)
  static let elapsedTimeSymbol = "MRMediaRemoteSetElapsedTime"

  private static let optionalSymbols: [(String, MediaCapability)] = [
    (elapsedTimeSymbol, .seek),
    ("MRMediaRemoteSetShuffleMode", .shuffle),
    ("MRMediaRemoteSetRepeatMode", .repeatMode),
  ]

  static func resolve(
    using lookup: (String) -> UnsafeMutableRawPointer?
  ) -> MediaCompatibilityReport {
    let missingMandatory = mandatorySymbols.filter { lookup($0) == nil }
    guard missingMandatory.isEmpty else {
      return .init(
        status: .unavailable,
        missingMandatorySymbols: missingMandatory,
        missingOptionalSymbols: [],
        optionalCapabilities: []
      )
    }
    var missingOptional: [String] = []
    var capabilities: Set<MediaCapability> = []
    for (symbol, capability) in optionalSymbols {
      if lookup(symbol) != nil {
        capabilities.insert(capability)
      } else {
        missingOptional.append(symbol)
      }
    }
    return .init(
      status: .available,
      missingMandatorySymbols: [],
      missingOptionalSymbols: missingOptional,
      optionalCapabilities: capabilities
    )
  }
}

enum MediaRemoteClientSelectionPolicy {
  static func orderedClients(
    _ discovered: [AnyObject], systemSelected: AnyObject?, previouslySelected: AnyObject?
  ) -> [AnyObject] {
    var clients = discovered
    if let systemSelected, !clients.contains(where: { $0 === systemSelected }) {
      clients.append(systemSelected)
    }
    func index(of client: AnyObject?) -> Int? {
      guard let client else { return nil }
      return clients.firstIndex { $0 === client }
    }
    return orderedIndices(
      clientCount: clients.count,
      systemSelectedIndex: index(of: systemSelected),
      previouslySelectedIndex: index(of: previouslySelected)
    ).map { clients[$0] }
  }

  static func orderedIndices(
    clientCount: Int,
    systemSelectedIndex: Int?,
    previouslySelectedIndex: Int?
  ) -> [Int] {
    guard clientCount > 0 else {
      return []
    }

    let indices = 0..<clientCount
    var result: [Int] = []
    result.reserveCapacity(clientCount)
    if let current = systemSelectedIndex, indices.contains(current) {
      result.append(current)
    }
    if let previous = previouslySelectedIndex, indices.contains(previous),
      previous != systemSelectedIndex
    {
      result.append(previous)
    }
    for index in indices where index != systemSelectedIndex && index != previouslySelectedIndex {
      result.append(index)
    }
    return result
  }
}

struct MediaRemoteRunningApplication: Equatable, Sendable {
  let processIdentifier: Int32
  let bundleIdentifier: String
  let applicationName: String?

  init(
    processIdentifier: Int32,
    bundleIdentifier: String,
    applicationName: String?
  ) {
    self.processIdentifier = processIdentifier
    self.bundleIdentifier = bundleIdentifier
    self.applicationName = applicationName
  }

  init?(propertyList: NSDictionary) {
    guard
      let processIdentifierNumber =
        propertyList["processIdentifier"] as? NSNumber,
      let processIdentifier = processIdentifierNumber.exactUInt64,
      processIdentifier > 0,
      processIdentifier <= UInt64(Int32.max),
      let bundleIdentifier = MediaSession.bounded(
        propertyList["bundleIdentifier"] as? String,
        maximum: MediaSession.maximumBundleIdentifierBytes
      ),
      !bundleIdentifier.isEmpty
    else {
      return nil
    }
    self.processIdentifier = Int32(processIdentifier)
    self.bundleIdentifier = bundleIdentifier
    applicationName = MediaSession.bounded(
      propertyList["applicationName"] as? String,
      maximum: MediaSession.maximumApplicationNameBytes
    )
  }

  var propertyList: NSDictionary {
    var result: [String: Any] = [
      "processIdentifier": NSNumber(value: processIdentifier),
      "bundleIdentifier": bundleIdentifier,
    ]
    result["applicationName"] = applicationName
    return result.compactMapValues { $0 } as NSDictionary
  }
}

enum MediaRemoteDormantPlayerPolicy {
  static let upgradeRetryDelays: [TimeInterval] = [0.35, 1.2, 2.5]

  static func select(
    from applications: [MediaRemoteRunningApplication],
    discoveredBundleIdentifiers: Set<String>,
    frontmostBundleIdentifier: String?,
    previouslySelectedBundleIdentifier: String?,
    registeredClients: [MediaRemotePlayerIdentity] = []
  ) -> MediaRemoteRunningApplication? {
    // A registered player supersedes any dormant copy of that bundle. Do
    // not construct a synthetic client from a stale PID after a restart.
    let eligible = applications.filter { app in
      guard discoveredBundleIdentifiers.contains(app.bundleIdentifier) else { return false }
      let clients = registeredClients.filter {
        guard case .registered(let bundleID, _) = $0 else { return false }
        return bundleID == app.bundleIdentifier
      }
      return clients.isEmpty || clients.contains { $0.matches(app) }
    }
    for bundleIdentifier in [
      frontmostBundleIdentifier,
      previouslySelectedBundleIdentifier,
    ].compactMap({ $0 }) {
      if let application = eligible.first(where: {
        $0.bundleIdentifier == bundleIdentifier
      }) {
        return application
      }
    }
    return eligible.first
  }

  static func playbackState(
    forPlaybackRate playbackRate: Double?
  ) -> MediaPlaybackState {
    playbackRate.map { $0 > 0 ? .playing : .paused } ?? .paused
  }

  static func resolvedCapabilities(
    reported: Set<MediaCapability>
  ) -> Set<MediaCapability> {
    reported.contains(.playPause) ? reported : reported.union([.playPause])
  }
}

struct MediaRemoteAvailabilityRecoveryPolicy {
  private static let retryDelays: [TimeInterval] = [0.5, 2, 5, 15, 30]
  private var retryAttempt = 0

  mutating func nextRetryDelay(
    hasDiscoveredPlayerRunning: Bool
  ) -> TimeInterval? {
    guard hasDiscoveredPlayerRunning else {
      reset()
      return nil
    }
    let delay = Self.retryDelays[
      min(retryAttempt, Self.retryDelays.count - 1)
    ]
    retryAttempt = min(retryAttempt + 1, Self.retryDelays.count - 1)
    return delay
  }

  mutating func reset() {
    retryAttempt = 0
  }
}

enum MediaRemoteClientCommandStatus {
  static func isAccepted(_ status: UInt8) -> Bool {
    status == 0
  }
}
