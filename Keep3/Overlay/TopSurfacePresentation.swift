import Foundation

enum SurfaceExpansionReason: Equatable, Sendable {
  case none
  case hover
  case click
  case quickPeek
  case manual
}

struct FocusSurfacePayload: Equatable, Sendable {
  let visibleItemID: UUID?
  let isExpanded: Bool
  let level: SurfaceLevel
  let revision: UInt64
  let expansionReason: SurfaceExpansionReason
  let isHovered: Bool
  let navigationContext: SurfaceNavigationContext

  init(
    visibleItemID: UUID?,
    isExpanded: Bool,
    level: SurfaceLevel? = nil,
    revision: UInt64,
    expansionReason: SurfaceExpansionReason,
    isHovered: Bool = false,
    navigationContext: SurfaceNavigationContext? = nil
  ) {
    self.visibleItemID = visibleItemID
    self.isExpanded = isExpanded
    self.level = level ?? (isExpanded ? .expanded : .compact)
    self.revision = revision
    self.expansionReason = expansionReason
    self.isHovered = isHovered
    self.navigationContext = navigationContext ?? .isolated(.priorities)
  }
}

enum MediaArtworkTreatment: String, CaseIterable, Codable, Equatable, Sendable {
  case artwork
  case monochrome
  case gradient
}

enum MediaSecondaryAction: String, CaseIterable, Codable, Equatable, Sendable {
  case none
  case favorite
  case shuffle
  case repeatMode
  case repeatOne
  case copySource
}

enum MediaSurfaceAction: Equatable, Sendable {
  case openPlayer(bundleIdentifier: String)
  case previous
  case togglePlayPause
  case next
  case seek(to: TimeInterval)
  case setPlaybackRate(Double)
  case skipForward(by: TimeInterval)
  case skipBackward(by: TimeInterval)
  case hideSource
  case favorite
  case shuffle
  case repeatMode
  case repeatOne
  case copySource(URL)
}

struct MediaSurfaceAppearance: Equatable, Sendable {
  let artworkTreatment: MediaArtworkTreatment
  let showsWaveform: Bool
  let usesSoftArtworkTransition: Bool
  let showsMediaTitleExtras: Bool
  let secondaryAction: MediaSecondaryAction
  let backgroundOpacity: Double
  var scrollsLongTitles = true
  var focusesBrowserPlaybackTab = false

  static let standard = MediaSurfaceAppearance(
    artworkTreatment: .artwork,
    showsWaveform: true,
    usesSoftArtworkTransition: false,
    showsMediaTitleExtras: false,
    secondaryAction: .none,
    backgroundOpacity: 0.94
  )
}

struct MediaTrackPeek: Hashable, Sendable {
  let direction: MediaTrackDirection
  let title: String
  let artist: String?
}

struct MediaSurfacePayload: Equatable, Sendable {
  let sessionID: String
  let contentRevision: UInt64
  let artworkRevision: UInt64
  let isExpanded: Bool
  let level: SurfaceLevel
  let areControlsEnabled: Bool
  let session: MediaSession?
  let playbackState: MediaPlaybackState
  let capabilityRevision: UInt64
  let expansionReason: SurfaceExpansionReason
  let appearance: MediaSurfaceAppearance
  let trackChangeDirection: MediaTrackDirection?
  let trackPeek: MediaTrackPeek?
  let isHovered: Bool
  let navigationContext: SurfaceNavigationContext
  let playerSelection: MediaPlayerSelection?

  var isBrowsingPlayer: Bool { playerSelection?.isBrowsing == true }

  var transportCapabilities: Set<MediaCapability> {
    if let playerSelection, playerSelection.isBrowsing { return playerSelection.controls }
    return session?.capabilities ?? []
  }

  init(
    sessionID: String,
    contentRevision: UInt64,
    artworkRevision: UInt64? = nil,
    isExpanded: Bool,
    level: SurfaceLevel? = nil,
    areControlsEnabled: Bool,
    session: MediaSession? = nil,
    playbackState: MediaPlaybackState = .unknown,
    capabilityRevision: UInt64 = 0,
    expansionReason: SurfaceExpansionReason = .none,
    appearance: MediaSurfaceAppearance = .standard,
    trackChangeDirection: MediaTrackDirection? = nil,
    trackPeek: MediaTrackPeek? = nil,
    isHovered: Bool = false,
    navigationContext: SurfaceNavigationContext? = nil,
    playerSelection: MediaPlayerSelection? = nil
  ) {
    let picker = playerSelection.flatMap { selection -> MediaPlayerSelection? in
      guard isExpanded, selection.pageIDs.count > 1,
        sessionID == selection.primary.session.sessionID,
        capabilityRevision == selection.primary.capabilityRevision,
        contentRevision == selection.primary.contentRevision
      else { return nil }
      return selection
    }
    let alternate = picker?.alternate
    self.playerSelection = picker
    self.sessionID = alternate?.session.sessionID ?? sessionID
    self.contentRevision = alternate?.contentRevision ?? contentRevision
    self.artworkRevision = alternate?.artworkRevision ?? artworkRevision ?? contentRevision
    self.isExpanded = isExpanded
    self.level = level ?? (isExpanded ? .expanded : .compact)
    self.areControlsEnabled = areControlsEnabled && picker?.isBusy != true
    self.session = alternate?.session ?? session
    self.playbackState = alternate?.playbackState ?? playbackState
    self.capabilityRevision = alternate?.capabilityRevision ?? capabilityRevision
    self.expansionReason = expansionReason
    self.appearance = appearance
    self.trackChangeDirection = alternate == nil ? trackChangeDirection : nil
    self.trackPeek = alternate == nil ? trackPeek : nil
    self.isHovered = isHovered
    self.navigationContext = navigationContext ?? .isolated(.media)
  }

  var isTemporaryExpansion: Bool {
    expansionReason == .quickPeek
  }

  /// Actions can arrive from a retiring SwiftUI view after a player switch.
  func matchesPlayer(_ current: MediaSessionSnapshot, browsing: Bool) -> Bool {
    areControlsEnabled && isBrowsingPlayer == browsing && sessionID == current.session.sessionID
      && session?.sourceBundleIdentifier == current.session.sourceBundleIdentifier
      && session?.title == current.session.title && session?.artist == current.session.artist
      && contentRevision == current.contentRevision
      && capabilityRevision == current.capabilityRevision
      && playbackState == current.playbackState
      && (playerSelection == nil
        || playerSelection?.primary.subscriptionEpoch == current.subscriptionEpoch)
  }
}

struct CalendarSurfacePayload: Equatable, Sendable {
  let state: CalendarSessionState
  let level: SurfaceLevel
  let agenda: CalendarAgendaSnapshot
  let revision: UInt64
  let isHovered: Bool
  let navigationContext: SurfaceNavigationContext

  init(
    state: CalendarSessionState,
    level: SurfaceLevel,
    revision: UInt64,
    isHovered: Bool = false,
    navigationContext: SurfaceNavigationContext? = nil,
    agenda: CalendarAgendaSnapshot = .init()
  ) {
    self.state = state
    self.level = level
    self.agenda = agenda
    self.revision = revision
    self.isHovered = isHovered
    self.navigationContext = navigationContext ?? .isolated(.calendar)
  }

  var isExpanded: Bool {
    level == .expanded
  }
}

enum TopSurfacePresentation: Equatable, Sendable {
  case hidden
  case focus(FocusSurfacePayload)
  case media(MediaSurfacePayload)
  case calendar(CalendarSurfacePayload)
}

extension TopSurfacePresentation {
  var componentID: SurfaceComponentID? {
    switch self {
    case .hidden:
      nil
    case .focus:
      .priorities
    case .media:
      .media
    case .calendar:
      .calendar
    }
  }
}

enum TopSurfaceInteractionIntent: Equatable, Sendable {
  case focus(visibleItemID: UUID?, isExpanded: Bool)
}
