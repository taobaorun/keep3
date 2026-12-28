import AppKit
import SwiftUI

/// Browsers can refresh the remote item ID throughout a single video.
/// Keep command revisions out of the cover's SwiftUI identity.
struct MediaArtworkTransitionIdentity: Hashable, Sendable {
  let sessionID: String
  let title: String?
  let artist: String?
  let album: String?
  let artworkRevision: UInt64
}

enum MediaArtworkMotion {
  case dissolve, softFocus

  init(enabled: Bool, reduceMotion: Bool) {
    self = enabled && !reduceMotion ? .softFocus : .dissolve
  }

  var duration: TimeInterval { self == .softFocus ? 0.28 : 0.12 }

  func midpointBlur(size: CGFloat) -> CGFloat {
    self == .softFocus ? size * 0.085 : 0
  }

  func transition(size: CGFloat) -> AnyTransition {
    // At 50% opacity both layers reach the same 1.7 pt blur on a 20 pt cover.
    .modifier(
      active: ArtworkDissolve(radius: 2 * midpointBlur(size: size), opacity: 0),
      identity: ArtworkDissolve(radius: 0, opacity: 1))
  }

  private struct ArtworkDissolve: ViewModifier {
    let radius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
      content
        .blur(radius: radius, opaque: true)
        .opacity(opacity)
        .blendMode(.plusLighter)
    }
  }
}

extension MediaSurfacePayload {
  /// A click from a retiring SwiftUI view must not apply to the new track.
  func matchesItemButton(_ action: MediaSurfaceAction, current: MediaSurfacePayload) -> Bool {
    guard isExpanded, current.isExpanded, areControlsEnabled, current.areControlsEnabled,
      sessionID == current.sessionID, capabilityRevision == current.capabilityRevision,
      contentRevision == current.contentRevision, let session, let latest = current.session,
      session.sourceBundleIdentifier == latest.sourceBundleIdentifier,
      session.title == latest.title, session.artist == latest.artist, session.album == latest.album,
      appearance.secondaryAction == current.appearance.secondaryAction
    else { return false }
    switch action {
    case .favorite:
      return appearance.secondaryAction == .favorite && latest.capabilities.contains(.favorite)
        && session.metadata.isFavorite == latest.metadata.isFavorite
    case .repeatOne:
      return appearance.secondaryAction == .repeatOne && latest.capabilities.contains(.repeatOne)
        && session.metadata.repeatMode == latest.metadata.repeatMode
    default:
      return false
    }
  }
}

struct MediaSurfacePresentation: Equatable, Sendable {
  let sessionID: String
  let contentRevision: UInt64
  let sourceBundleIdentifier: String?
  let playerApplicationName: String?
  let title: String
  let artist: String?
  let album: String?
  let applicationName: String?
  let artworkData: Data?
  let artworkTransitionIdentity: MediaArtworkTransitionIdentity
  let level: SurfaceLevel
  let isPlaying: Bool
  let playbackRate: Double
  let reportedPlaybackRate: Double?
  let playbackRates: [Double]
  let metadata: MediaPlaybackMetadata
  let nativeBackwardInterval: TimeInterval?
  let nativeForwardInterval: TimeInterval?
  let isExpanded: Bool
  let isTemporaryExpansion: Bool
  let areControlsEnabled: Bool
  let progressFraction: Double?
  let progress: TimeInterval?
  let duration: TimeInterval?
  let progressSampleDate: Date?
  let canSeek: Bool
  let elapsedLabel: String?
  let remainingLabel: String?
  let canHideSource: Bool
  let primaryActions: [MediaSurfaceAction]
  let secondaryAction: MediaSurfaceAction?
  let appearance: MediaSurfaceAppearance
  let trackChangeDirection: MediaTrackDirection?
  let trackPeek: MediaTrackPeek?
  let hasMultiplePlayers: Bool
  let isBrowsingPlayer: Bool
  let isLastKnown: Bool
  let commandFailed: Bool

  init(payload: MediaSurfacePayload) {
    let session = payload.session
    hasMultiplePlayers = payload.playerSelection != nil
    isBrowsingPlayer = payload.isBrowsingPlayer
    commandFailed = payload.playerSelection?.commandFailed == true
    isLastKnown = payload.isBrowsingPlayer && payload.playbackState == .unknown
    sessionID = payload.sessionID
    contentRevision = payload.contentRevision
    sourceBundleIdentifier = session?.sourceBundleIdentifier.flatMap {
      MediaPreferences.isPersistableBundleIdentifier($0) ? $0 : nil
    }
    playerApplicationName = session?.applicationName
    title = session?.title ?? session?.applicationName ?? "播放器"
    artist = session?.artist
    album =
      payload.appearance.showsMediaTitleExtras ? session?.album : nil
    applicationName =
      payload.appearance.showsMediaTitleExtras
      ? session?.applicationName : nil
    artworkData = session?.artworkData
    artworkTransitionIdentity = MediaArtworkTransitionIdentity(
      sessionID: payload.sessionID,
      title: session?.title,
      artist: session?.artist,
      album: session?.album,
      artworkRevision: payload.artworkRevision
    )
    level = payload.level
    isPlaying = payload.playbackState == .playing
    playbackRate = session?.playbackRate ?? 1
    reportedPlaybackRate = session?.reportedPlaybackRate
    playbackRates = payload.isBrowsingPlayer ? [] : session?.playbackRates ?? []
    metadata = session?.metadata ?? .init()
    nativeBackwardInterval = payload.isBrowsingPlayer ? nil : session?.skipBackwardInterval
    nativeForwardInterval = payload.isBrowsingPlayer ? nil : session?.skipForwardInterval
    isExpanded = payload.isExpanded
    isTemporaryExpansion = payload.isTemporaryExpansion
    areControlsEnabled = payload.areControlsEnabled
    appearance = payload.appearance
    trackChangeDirection = payload.trackChangeDirection
    trackPeek = payload.trackPeek
    progress = session?.progress
    duration = session?.duration
    progressSampleDate = session?.progressSampleDate
    canSeek = payload.transportCapabilities.contains(.seek)
    canHideSource =
      session?.sourceBundleIdentifier.map(
        MediaPreferences.isPersistableBundleIdentifier
      ) == true

    if let progress,
      let duration,
      duration > 0
    {
      progressFraction = min(max(progress / duration, 0), 1)
      elapsedLabel = Self.timeLabel(progress)
      remainingLabel = "-\(Self.timeLabel(max(0, duration - progress)))"
    } else {
      progressFraction = nil
      elapsedLabel = nil
      remainingLabel = nil
    }

    var actions: [MediaSurfaceAction] = []
    let capabilities = payload.transportCapabilities
    if capabilities.contains(.previous) {
      actions.append(.previous)
    }
    if capabilities.contains(.playPause) {
      actions.append(.togglePlayPause)
    }
    if capabilities.contains(.next) {
      actions.append(.next)
    }
    primaryActions = actions

    switch payload.appearance.secondaryAction {
    case .favorite where capabilities.contains(.favorite):
      secondaryAction = .favorite
    case .shuffle where capabilities.contains(.shuffle):
      secondaryAction = .shuffle
    case .repeatMode where capabilities.contains(.repeatMode):
      secondaryAction = .repeatMode
    case .repeatOne where capabilities.contains(.repeatOne):
      secondaryAction = .repeatOne
    case .copySource:
      if let publicShareURL = session?.publicShareURL {
        secondaryAction = .copySource(publicShareURL)
      } else {
        secondaryAction = nil
      }
    default:
      secondaryAction = nil
    }
  }

  /// A video player without a timeline or track controls fits one line of controls.
  var usesInlineTransport: Bool {
    progressFraction == nil && !primaryActions.contains(.previous)
      && !primaryActions.contains(.next) && !hasTimeJumps && playbackRates.isEmpty
  }

  func isActive(_ action: MediaSurfaceAction) -> Bool {
    switch action {
    case .favorite: metadata.isFavorite == true
    case .repeatOne: metadata.repeatMode == .one
    default: false
    }
  }

  var favoriteLabel: String { metadata.isFavorite == true ? "取消喜欢" : "喜欢" }
  var repeatOneLabel: String { metadata.repeatMode == .one ? "关闭单曲循环" : "开启单曲循环" }

  var openPlayerLabel: String {
    if appearance.focusesBrowserPlaybackTab, let sourceBundleIdentifier,
      let browser = BrowserPlaybackTarget(rawValue: sourceBundleIdentifier)
    {
      return "在\(browser.name)中定位播放标签页"
    }
    return "打开" + (playerApplicationName ?? "播放器")
  }

  var contentLabel: String? {
    if metadata.isLive { return "直播" }
    switch metadata.kind {
    case .unknown, .music: return nil
    case .podcast: return "播客"
    case .video: return "视频"
    case .audiobook: return "有声书"
    }
  }

  private var usesVideoSubtitle: Bool {
    hasMultiplePlayers && metadata.kind == .video && !metadata.isLive && artist == nil
  }

  var badgeLabels: [String] {
    var labels = usesVideoSubtitle ? [] : [contentLabel].compactMap { $0 }
    if metadata.badges.contains(.lossless) { labels.append("Lossless") }
    if metadata.badges.contains(.dolbyAtmos) { labels.append("Dolby Atmos") }
    return labels
  }

  var hasTimeJumps: Bool { interval(forward: false) != nil || interval(forward: true) != nil }

  func interval(forward: Bool) -> TimeInterval? {
    guard !metadata.isLive else { return nil }
    if let native = forward ? nativeForwardInterval : nativeBackwardInterval { return native }
    guard metadata.kind.usesTimeJumps, canSeek, progressFraction != nil else { return nil }
    return 15
  }

  func jump(forward: Bool, at date: Date, from displayed: TimeInterval? = nil)
    -> MediaSurfaceAction?
  {
    guard areControlsEnabled, let seconds = interval(forward: forward) else { return nil }
    if forward && nativeForwardInterval != nil { return .skipForward(by: seconds) }
    if !forward && nativeBackwardInterval != nil { return .skipBackward(by: seconds) }
    guard let progress = displayed ?? resolvedProgress(at: date), progress.isFinite, let duration
    else { return nil }
    return .seek(to: min(duration, max(0, progress + (forward ? seconds : -seconds))))
  }

  var subtitle: String {
    if isLastKnown { return "最近播放" }
    if usesVideoSubtitle { return isPlaying ? "视频 · 正在播放" : "视频 · 已暂停" }
    if let artist, !artist.isEmpty { return artist }
    if let applicationName, !applicationName.isEmpty, applicationName != title {
      return applicationName
    }
    return isPlaying ? "正在播放" : "已暂停"
  }

  var detailedSubtitle: String {
    if commandFailed { return "暂时无法控制此播放器，请重试" }
    var parts = [subtitle]
    if let album, album != title, !parts.contains(album) { parts.append(album) }
    if let applicationName, applicationName != title, !parts.contains(applicationName) {
      parts.append(applicationName)
    }
    return parts.joined(separator: " · ")
  }

  func resolvedProgress(at date: Date) -> TimeInterval? {
    guard let progress, let duration else {
      return nil
    }
    guard isPlaying, let progressSampleDate else {
      return progress
    }
    let elapsedSinceSample = max(
      0,
      date.timeIntervalSince(progressSampleDate)
    )
    return min(progress + elapsedSinceSample * playbackRate, duration)
  }

  var shouldShowNotchedArtworkOverlay: Bool {
    !isExpanded && (level != .hardware || trackPeek != nil)
  }

  func resolvedProgressFraction(at date: Date) -> Double? {
    guard let progress = resolvedProgress(at: date),
      let duration,
      duration > 0
    else {
      return nil
    }
    return min(max(progress / duration, 0), 1)
  }

  func resolvedElapsedLabel(at date: Date) -> String? {
    resolvedProgress(at: date).map(Self.timeLabel)
  }

  func resolvedRemainingLabel(at date: Date) -> String? {
    guard let progress = resolvedProgress(at: date), let duration else {
      return nil
    }
    return "-\(Self.timeLabel(max(0, duration - progress)))"
  }

  static func timeLabel(_ interval: TimeInterval) -> String {
    guard interval.isFinite, interval >= 0, interval <= MediaSession.maximumDuration else {
      return "0:00"
    }
    let seconds = Int(interval.rounded(.down))
    if seconds >= 3_600 {
      return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
    }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
}

struct MediaExpandedLayoutMetrics: Equatable {
  let surfaceWidth: CGFloat

  let horizontalInset: CGFloat = 22
  let progressSpacing: CGFloat = 9
  let elapsedLabelWidth: CGFloat = 27
  let remainingLabelWidth: CGFloat = 32
  let progressTrackHeight: CGFloat = 4
  let progressHitTargetHeight: CGFloat = 26
  let controlsHorizontalInset: CGFloat = 18
  let bottomInset: CGFloat = 22

  func topInset(camera: CGFloat?) -> CGFloat { camera.map { $0 + 3 } ?? 13 }

  func expandedHeight(player: MediaSurfacePresentation, camera: CGFloat?) -> CGFloat {
    let controls: CGFloat = player.usesInlineTransport ? 0 : 44
    let scrubber: CGFloat = player.progressFraction == nil ? 0 : 24
    return topInset(camera: camera) + 50 + controls + scrubber + bottomInset
  }

  var progressTrackLeadingEdge: CGFloat {
    horizontalInset + elapsedLabelWidth + progressSpacing
  }

  // One optional accessory at the leading edge, with transport centered
  // independently of the accessory and any available priority cards.
  var transportSpacing: CGFloat {
    max(0, surfaceWidth - 2 * controlsHorizontalInset) / 5
  }
}

/// Only use an icon the system already associates with this source. Resolving
/// an app URL for every audio-meter tick would block the main thread.
@MainActor
enum MediaSourceIcon {
  private static let icons: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 16
    return cache
  }()

  static func image(for id: String) -> NSImage? {
    if let icon = icons.object(forKey: id as NSString) { return icon }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
      return nil
    }
    let image = NSWorkspace.shared.icon(forFile: url.path)
    icons.setObject(image, forKey: id as NSString)
    return image
  }
}

struct MediaSurfaceView: View {
  let payload: MediaSurfacePayload
  let presentationStyle: TopSurfacePresentationStyle
  let surfaceSize: CGSize
  let onAction: (MediaSurfaceAction) -> Void
  let onActivateSurface: () -> Void
  let onRequestKeyboardNavigation: () -> Void
  let onSurfaceNavigation: (SurfaceGestureIntent) -> Void

  var onLeftHover: (Bool) -> Void = { _ in }
  var onSelectExpanded: (ExpandedSurfaceChoice) -> Void = { _ in }
  var onChangeVolume: (Double) -> Void = { _ in }
  var scrubber: MediaScrubState?
  @Environment(\.islandOptions) private var render
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AccessibilityFocusState private var isCompactMediaAccessibilityFocused: Bool
  @Environment(\.isTopSurfaceKeyboardNavigationActive) private var keyboardNavigation
  @State private var isCompactPlaybackHovered = false

  private var presentation: MediaSurfacePresentation {
    MediaSurfacePresentation(payload: payload)
  }

  var body: some View {
    let artwork = MediaArtworkDecoder.resolve(presentation.artworkData)

    Group {
      if payload.level == .hardware && presentation.trackPeek == nil {
        Color.clear
      } else if presentation.isExpanded {
        expandedContent(
          artwork: artwork.image,
          waveformAccent: artwork.accent
        )
      } else if let trackPeek = presentation.trackPeek {
        trackPeekContent(
          trackPeek,
          artwork: artwork.image,
          waveformAccent: artwork.accent
        )
      } else {
        compactContent(
          artwork: artwork.image,
          waveformAccent: artwork.accent
        )
        .accessibilityFocused($isCompactMediaAccessibilityFocused)
      }
    }
    .frame(width: surfaceSize.width, height: surfaceSize.height)
    .overlay(alignment: .topLeading) {
      notchedArtworkOverlay(artwork: artwork.image)
      if !payload.isExpanded, payload.level != .hardware {
        compactArtworkTarget
        if presentation.trackPeek != nil || presentationStyle.isAttached {
          let notch = presentationStyle.isAttached
          let slot = compactWing
          compactPlaybackControl(
            accent: artwork.accent, style: notch ? .notchedCompact : .regular,
            hitSize: CGSize(width: slot.width, height: slot.height)
          )
          .position(x: surfaceSize.width - slot.midX, y: slot.midY)
        }
      }
    }
    // Exchange the controls inside the view that owns VoiceOver focus, so
    // returning to compact mode can focus its newly mounted play surface.
    .id(presentation.isExpanded ? presentation.sessionID : nil)
    .transition(reduceMotion || keyboardNavigation ? .identity : .islandSwap)
    .foregroundStyle(.white)
    .background { mediaBackground(artwork: artwork.image) }
    .standaloneIsland(
      surfaceShape,
      opacity:
        presentationStyle.isAttached || reduceTransparency
        ? 1 : payload.appearance.backgroundOpacity
    )
    .opacity(payload.areControlsEnabled ? 1 : 0.72)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(accessibilitySummary)
    .modifier(
      SurfaceAccessibilityNavigationModifier(
        component: .media,
        level: payload.level,
        onNavigate: onSurfaceNavigation,
        onActionPerformed: handleAccessibilityNavigationAction
      )
    )
    .onChange(of: presentation.isExpanded) { _, isExpanded in
      if isExpanded {
        isCompactMediaAccessibilityFocused = false
      }
    }
  }

  private var compactWing: CGRect {
    if case .notchAttached(let camera) = presentationStyle {
      return DirectionalMediaNotchLayout(
        surfaceSize: surfaceSize,
        obstructionSize: camera, baseWingWidth: SurfaceMetrics.mediaNotchedWingWidth,
        extensionDirection: presentation.trackChangeDirection
      ).leftWingFrame
    }
    let height = presentation.trackPeek == nil ? 28.0 : 34.0
    return CGRect(
      x: presentation.trackPeek == nil ? 10 : 14,
      y: (surfaceSize.height - height) / 2, width: height, height: height)
  }

  @ViewBuilder
  private var compactArtworkTarget: some View {
    if let source = presentation.sourceBundleIdentifier {
      let area = compactWing
      Button {
        onAction(.openPlayer(bundleIdentifier: source))
      } label: {
        Color.clear.frame(width: area.width, height: area.height).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!presentation.areControlsEnabled)
      .help(presentation.openPlayerLabel)
      .accessibilityLabel(presentation.openPlayerLabel)
      .accessibilityIdentifier("media.compact.openPlayer")
      .onHover { inside in
        if !render.preferences.expandOnHover { onLeftHover(inside) }
      }
      .position(x: area.midX, y: area.midY)
    }
  }

  private func handleAccessibilityNavigationAction(
    _ action: SurfaceAccessibilityNavigationAction
  ) {
    guard action.focusDestination == .compactMedia else {
      return
    }
    Task { @MainActor in
      isCompactMediaAccessibilityFocused = true
      guard let announcement = action.announcement,
        let application = NSApp
      else {
        return
      }
      NSAccessibility.post(
        element: application,
        notification: .announcementRequested,
        userInfo: [
          .announcement: announcement,
          .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ]
      )
    }
  }

  @ViewBuilder
  private func compactContent(
    artwork: CGImage?,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    switch presentationStyle {
    case .floatingCapsule:
      ZStack(alignment: .trailing) {
        Button(action: onActivateSurface) {
          HStack(spacing: 10) {
            artworkView(artwork: artwork, size: 28, cornerRadius: 7)
            compactMetadata
            Spacer(minLength: 4)
            Color.clear
              .frame(width: 34, height: 28)
              .accessibilityHidden(true)
          }
          .padding(.horizontal, 10)
          .contentShape(Rectangle())
        }
        .buttonStyle(SurfacePressButtonStyle())
        .accessibilityIdentifier("media.compact")

        compactPlaybackControl(
          accent: waveformAccent,
          style: .regular,
          hitSize: CGSize(width: 34, height: 28)
        )
        .padding(.trailing, 10)
      }
    case .notchAttached(let notchSize):
      notchedCompactContent(
        notchSize: notchSize,
        waveformAccent: waveformAccent
      )
    }
  }

  private func notchedCompactContent(
    notchSize: CGSize,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    let layout = DirectionalMediaNotchLayout(
      surfaceSize: surfaceSize,
      obstructionSize: notchSize,
      baseWingWidth: SurfaceMetrics.mediaNotchedWingWidth,
      extensionDirection: presentation.trackChangeDirection
    )
    return ZStack(alignment: .topLeading) {
      Button(action: onActivateSurface) {
        HStack(spacing: 0) {
          Color.clear
            .frame(
              width: layout.leftWingFrame.width,
              height: layout.leftWingFrame.height
            )
            .accessibilityHidden(true)
          Color.clear
            .frame(width: layout.obstructionFrame.width)
            .accessibilityHidden(true)
          Color.clear
            .frame(width: layout.rightWingFrame.width)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(SurfacePressButtonStyle())
      .accessibilityIdentifier("media.compact")

    }
  }

  @ViewBuilder
  private func trackPeekContent(
    _ peek: MediaTrackPeek,
    artwork: CGImage?,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    switch presentationStyle {
    case .floatingCapsule:
      trackPeekButton(
        peek,
        artwork: artwork,
        waveformAccent: waveformAccent
      )
    case .notchAttached(let notchSize):
      notchedTrackPeekContent(
        peek,
        notchSize: notchSize,
        waveformAccent: waveformAccent
      )
    }
  }

  private func trackPeekButton(
    _ peek: MediaTrackPeek,
    artwork: CGImage?,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    Button(action: onActivateSurface) {
      HStack(spacing: 9) {
        if artwork != nil {
          artworkView(artwork: artwork, size: 34, cornerRadius: 9)
        }
        trackPeekMetadata(peek)
        Spacer(minLength: 4)
        Color.clear.frame(width: 34)
      }
      .padding(.horizontal, 14)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .accessibilityIdentifier("media.track-peek")
  }

  private func notchedTrackPeekContent(
    _ peek: MediaTrackPeek,
    notchSize: CGSize,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    let layout = MediaNotchQuickPeekLayout(
      surfaceSize: surfaceSize,
      obstructionSize: notchSize
    )

    return Button(action: onActivateSurface) {
      ZStack(alignment: .topLeading) {
        Color.clear
          .frame(
            width: layout.leftWingFrame.width,
            height: layout.leftWingFrame.height
          )
          .accessibilityHidden(true)
          .clipped()
          .position(
            x: layout.leftWingFrame.midX,
            y: layout.leftWingFrame.midY
          )
        notchedTrackPeekMetadata(peek)
          .frame(
            width: max(layout.metadataFrame.width, surfaceSize.width - 56),
            height: layout.metadataFrame.height,
            alignment: .center
          )
          .position(
            x: layout.metadataFrame.midX,
            y: layout.metadataFrame.midY
          )
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .accessibilityIdentifier("media.track-peek")
  }

  @ViewBuilder
  private func notchedArtworkOverlay(artwork: CGImage?) -> some View {
    if case .notchAttached(let notchSize) = presentationStyle,
      presentation.shouldShowNotchedArtworkOverlay
    {
      let layout = DirectionalMediaNotchLayout(
        surfaceSize: surfaceSize,
        obstructionSize: notchSize,
        baseWingWidth: SurfaceMetrics.mediaNotchedWingWidth,
        extensionDirection: presentation.trackChangeDirection
      )
      let frame = layout.artworkFrame
      let offset = DirectionalMediaNotchLayout.contentOffset(in: frame.size)
      artworkView(artwork: artwork, size: DirectionalMediaNotchLayout.artworkSize, cornerRadius: 6)
        .offset(offset)
        .frame(width: frame.width, height: frame.height)
        .clipped()
        .position(x: frame.midX, y: frame.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  private func trackPeekMetadata(
    _ peek: MediaTrackPeek
  ) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      MediaScrollingLabel(text: peek.title, enabled: presentation.appearance.scrollsLongTitles)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
        .truncationMode(.tail)
      if let artist = peek.artist {
        MediaScrollingLabel(text: artist, enabled: presentation.appearance.scrollsLongTitles)
          .font(.system(size: 10.5))
          .foregroundStyle(.white.opacity(0.58))
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .id(peek)
    .transition(trackPeekTextTransition)
  }

  private func notchedTrackPeekMetadata(
    _ peek: MediaTrackPeek
  ) -> some View {
    HStack(spacing: 4) {
      Image(systemName: "music.note")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.white.opacity(0.38))
      Group {
        if presentation.appearance.scrollsLongTitles && !reduceMotion {
          ViewThatFits(in: .horizontal) {
            notchedTrackPeekLabel(peek).fixedSize()
            MediaScrollingLabel(
              text: [peek.title, peek.artist].compactMap { $0 }.joined(separator: " · "),
              enabled: true)
          }
        } else {
          notchedTrackPeekLabel(peek)
        }
      }
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.white.opacity(0.82))
      .lineLimit(1)
      .truncationMode(.tail)
    }
    .id(peek)
    .transition(trackPeekTextTransition)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [peek.title, peek.artist].compactMap { $0 }.joined(separator: "，")
    )
  }

  private func notchedTrackPeekLabel(_ peek: MediaTrackPeek) -> Text {
    guard let artist = peek.artist, !artist.isEmpty else {
      return Text(peek.title)
    }
    return Text(peek.title)
      + Text(" · ").foregroundColor(.white.opacity(0.34))
      + Text(artist).foregroundColor(.white.opacity(0.58))
  }

  private func artworkView(
    artwork: CGImage?,
    size: CGFloat,
    cornerRadius: CGFloat
  ) -> some View {
    let identity = presentation.artworkTransitionIdentity
    let motion = MediaArtworkMotion(
      enabled: presentation.appearance.usesSoftArtworkTransition, reduceMotion: reduceMotion)
    return ZStack {
      artworkContent(artwork: artwork, size: size)
        .frame(width: size, height: size)
        .clipped()
        .id(identity)
        .transition(motion.transition(size: size))
    }
    // Add the two fading covers inside their own layer so the black island
    // doesn't show through at the midpoint.
    .compositingGroup()
    .animation(.easeInOut(duration: motion.duration), value: identity)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
  }

  private func artworkContent(artwork: CGImage?, size: CGFloat) -> some View {
    Group {
      if let artwork,
        presentation.appearance.artworkTreatment != .gradient
      {
        Image(decorative: artwork, scale: 1)
          .resizable()
          .scaledToFill()
          .grayscale(
            presentation.appearance.artworkTreatment == .monochrome ? 1 : 0
          )
      } else if artwork == nil, presentation.appearance.artworkTreatment != .gradient,
        let id = presentation.sourceBundleIdentifier,
        let icon = MediaSourceIcon.image(for: id)
      {
        Image(nsImage: icon).resizable().scaledToFit()
          .grayscale(presentation.appearance.artworkTreatment == .monochrome ? 1 : 0)
      } else {
        Image(systemName: "music.note")
          .font(.system(size: max(8, size * 0.42), weight: .semibold))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.white.opacity(0.1))
      }
    }
  }

  private var compactMetadata: some View {
    VStack(alignment: .leading, spacing: 1) {
      MediaScrollingLabel(
        text: presentation.title, enabled: presentation.appearance.scrollsLongTitles
      )
      .font(.caption.weight(.semibold))
      .lineLimit(1)
      if let artist = presentation.artist {
        MediaScrollingLabel(
          text: [artist, presentation.album]
            .compactMap { $0 }
            .joined(separator: " · "),
          enabled: presentation.appearance.scrollsLongTitles
        )
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.58))
        .lineLimit(1)
      }
    }
  }

  private func compactPlaybackControl(
    accent: MediaArtworkAccent,
    style: MediaWaveformStyle,
    hitSize: CGSize
  ) -> some View {
    let supportsPlayPause =
      presentation.primaryActions.contains(.togglePlayPause)
    let isEnabled = supportsPlayPause && presentation.areControlsEnabled
    let isNotched = style == .notchedCompact
    let offset = isNotched ? DirectionalMediaNotchLayout.contentOffset(in: hitSize) : .zero

    return Button {
      onAction(.togglePlayPause)
    } label: {
      ZStack {
        if render.focused && render.preferences.focusInsteadOfWaveform && !isCompactPlaybackHovered
        {
          Image(systemName: render.focusProfile.symbol).font(.system(size: 13)).foregroundStyle(
            render.focusProfile.color)
        } else if presentation.appearance.showsWaveform {
          MediaWaveformView(
            seed: presentation.sessionID,
            isPlaying: presentation.isPlaying,
            style: style,
            accent: accent
          )
          .frame(
            width: style.intrinsicWidth,
            height: style.maximumHeight
          )
          .opacity(isCompactPlaybackHovered ? 0 : 1)
        }

        Image(
          systemName: presentation.isPlaying ? "pause.fill" : "play.fill"
        )
        .font(
          .system(
            size: isNotched ? 9 : 10,
            weight: .bold
          )
        )
        .opacity(
          (presentation.appearance.showsWaveform
            || (render.focused && render.preferences.focusInsteadOfWaveform))
            && !isCompactPlaybackHovered
            ? 0 : 1
        )
      }
      .offset(x: -offset.width, y: offset.height)
      .frame(width: hitSize.width, height: hitSize.height)
      .contentShape(Rectangle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.55)
    .onHover { isHovered in
      isCompactPlaybackHovered = isHovered && isEnabled && !render.preferences.expandOnHover
    }
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.12),
      value: isCompactPlaybackHovered
    )
    .help(presentation.isPlaying ? "暂停" : "播放")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(presentation.isPlaying ? "暂停" : "播放")
    .accessibilityIdentifier("media.compact.playPause")
  }

  private func expandedContent(
    artwork: CGImage?,
    waveformAccent: MediaArtworkAccent
  ) -> some View {
    let metrics = MediaExpandedLayoutMetrics(
      surfaceWidth: surfaceSize.width
    )
    let contentInset = metrics.horizontalInset + (presentationStyle.isAttached ? 8 : 0)

    return VStack(spacing: 0) {
      HStack(alignment: .center, spacing: presentation.usesInlineTransport ? 9 : 12) {
        expandedArtwork(artwork: artwork)
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 5) {
            MediaScrollingLabel(
              text: presentation.title, enabled: presentation.appearance.scrollsLongTitles
            )
            .font(.system(size: presentation.usesInlineTransport ? 14 : 15, weight: .semibold))
            if presentation.metadata.badges.contains(.explicit) {
              Text("E").font(.system(size: 9, weight: .bold))
                .foregroundStyle(.black).frame(width: 12, height: 12)
                .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("Explicit，含成人内容").help("Explicit · 含成人内容")
            }
            if presentation.appearance.showsMediaTitleExtras && presentation.playbackRate != 1
              && presentation.playbackRates.isEmpty
            {
              Text(
                presentation.playbackRate.formatted(.number.precision(.fractionLength(0...2))) + "×"
              )
              .font(.system(size: 9, weight: .semibold)).monospacedDigit()
              .padding(.horizontal, 4).padding(.vertical, 2)
              .background(.white.opacity(0.15), in: Capsule())
            }
          }
          MediaScrollingLabel(
            text: presentation.detailedSubtitle, enabled: presentation.appearance.scrollsLongTitles
          )
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.62))
          if !presentation.badgeLabels.isEmpty {
            MediaBadges(player: presentation)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !presentation.usesInlineTransport && presentation.appearance.showsWaveform {
          MediaWaveformView(
            seed: presentation.sessionID,
            isPlaying: presentation.isPlaying,
            style: .expanded,
            accent: waveformAccent
          )
          // A compact panel on another display may still be metering the
          // primary. Never animate this page with a different player's audio.
          .transformEnvironment(\.islandOptions) { options in
            if payload.isBrowsingPlayer { options.meter = nil }
          }
          .frame(
            width: MediaWaveformStyle.expanded.intrinsicWidth,
            height: MediaWaveformStyle.expanded.maximumHeight
          )
        }
        if presentation.usesInlineTransport { inlineTransport }
      }
      .frame(height: 50)
      .padding(.horizontal, contentInset)

      if let sample = MediaProgressSample(payload) {
        MediaProgressRow(
          sample: sample, scrubber: scrubber ?? MediaScrubState(sample),
          metrics: metrics, onAction: onAction
        )
        .padding(.top, 4)
        .padding(.horizontal, contentInset)
      }

      if !presentation.usesInlineTransport {
        expandedControls(spacing: metrics.transportSpacing)
          .padding(.horizontal, metrics.controlsHorizontalInset)
          .freezeOnIslandTransition(
            .controls, size: CGSize(width: surfaceSize.width, height: 32),
            revision: payload.contentRevision, signature: controlsSignature
          )
          .padding(.top, presentation.progressFraction == nil ? 12 : 6)
      }
      if render.preferences.showOutputSlider, let output = render.outputLevel {
        HStack(spacing: 8) {
          Image(systemName: "speaker.fill")
          Slider(
            value: Binding(get: { output }, set: { value in onChangeVolume(value) }), in: 0...1
          )
          .controlSize(.small).tint(.white).accessibilityLabel("输出音量")
          Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption2).foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, 24).frame(height: 32)
        .help(render.outputName ?? "系统音量")
      }
    }
    .padding(.top, metrics.topInset(camera: cameraHeight))
    .padding(.bottom, metrics.bottomInset)
    .frame(maxHeight: .infinity, alignment: .top)
  }

  private var cameraHeight: CGFloat? {
    if case .notchAttached(let size) = presentationStyle { return size.height }
    return nil
  }

  private func expandedArtwork(artwork: CGImage?) -> some View {
    Group {
      if let sourceBundleIdentifier = presentation.sourceBundleIdentifier {
        Button {
          onAction(
            .openPlayer(bundleIdentifier: sourceBundleIdentifier)
          )
        } label: {
          artworkView(artwork: artwork, size: 50, cornerRadius: 12)
        }
        .buttonStyle(SurfacePressButtonStyle())
        .disabled(!presentation.areControlsEnabled)
        .contentShape(
          RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .help(
          [presentation.openPlayerLabel, playerPageDescription].compactMap { $0 }.joined(
            separator: " · ")
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.openPlayerLabel)
        .accessibilityIdentifier("media.expanded.openPlayer")
      } else {
        artworkView(artwork: artwork, size: 50, cornerRadius: 12)
      }
    }
  }

  private var controlsSignature: Int {
    var hash = Hasher()
    hash.combine(payload.sessionID)
    hash.combine(payload.capabilityRevision)
    hash.combine(presentation.isPlaying)
    hash.combine(presentation.isBrowsingPlayer)
    hash.combine(presentation.reportedPlaybackRate)
    hash.combine(presentation.playbackRates)
    hash.combine(presentation.interval(forward: true))
    hash.combine(presentation.interval(forward: false))
    hash.combine(presentation.areControlsEnabled)
    hash.combine(presentation.appearance.secondaryAction.rawValue)
    hash.combine(presentation.metadata.isFavorite)
    hash.combine(presentation.metadata.repeatMode)
    hash.combine(render.canPair)
    return hash.finalize()
  }

  @ViewBuilder
  private var leadingControl: some View {
    if render.canPair && presentation.secondaryAction == nil {
      Button {
        onSelectExpanded(.pair)
      } label: {
        Image(systemName: "rectangle.split.2x1").frame(width: 32, height: 30)
      }
      .buttonStyle(SurfacePressButtonStyle())
      .help("同时查看播放与日历")
      .accessibilityLabel("显示双栏")
      .accessibilityIdentifier("media.pair")
    } else if let action = presentation.secondaryAction {
      controlButton(for: action)
    } else {
      EmptyView()
    }
  }

  private var inlineTransport: some View {
    HStack(spacing: 9) {
      leadingControl
      if presentation.primaryActions.contains(.togglePlayPause) {
        Button {
          onAction(.togglePlayPause)
        } label: {
          Image(systemName: symbol(for: .togglePlayPause))
            .font(.system(size: 15, weight: .bold))
            .offset(x: presentation.isPlaying ? 0 : 1)
            .frame(width: 36, height: 36)
            .foregroundStyle(.black)
            .background(.white, in: Circle())
        }
        .buttonStyle(SurfacePressButtonStyle())
        .disabled(!presentation.areControlsEnabled)
        .accessibilityLabel(label(for: .togglePlayPause))
        .accessibilityIdentifier("media.action." + identifier(for: .togglePlayPause))
      }
    }
    .fixedSize()
  }

  private func expandedControls(spacing: CGFloat) -> some View {
    let player = presentation
    let fullRow =
      player.hasTimeJumps
      && (player.primaryActions.contains(.previous) || player.primaryActions.contains(.next))
    let menuInset: CGFloat = presentationStyle.isAttached && !player.playbackRates.isEmpty ? 10 : 0
    let slot = (spacing * 5 - menuInset * 2) / (fullRow ? 7 : 5)
    return HStack(spacing: 0) {
      if fullRow || !player.hasTimeJumps {
        actionSlot(player.primaryActions.contains(.previous) ? .previous : nil)
      }
      if player.hasTimeJumps {
        MediaJumpControl(player: player, forward: false, onAction: onAction, scrubber: scrubber)
          .frame(maxWidth: .infinity)
      }
      actionSlot(
        player.primaryActions.contains(.togglePlayPause)
          ? .togglePlayPause : nil
      )
      if player.hasTimeJumps {
        MediaJumpControl(player: player, forward: true, onAction: onAction, scrubber: scrubber)
          .frame(maxWidth: .infinity)
      }
      if fullRow || !player.hasTimeJumps {
        actionSlot(player.primaryActions.contains(.next) ? .next : nil)
      }
    }
    .frame(width: slot * (fullRow ? 5 : 3), height: 32)
    .frame(maxWidth: .infinity)
    .overlay(alignment: .leading) {
      leadingControl.frame(width: slot, height: 32)
    }
    .overlay(alignment: .trailing) {
      if !player.playbackRates.isEmpty {
        MediaPlaybackRateMenu(player: player, onAction: onAction)
          .frame(width: slot, height: 32)
      }
    }
    .padding(.horizontal, menuInset)
  }

  @ViewBuilder
  private func actionSlot(_ action: MediaSurfaceAction?) -> some View {
    Group {
      if let action {
        controlButton(for: action)
      } else {
        Color.clear.accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func controlButton(for action: MediaSurfaceAction) -> some View {
    let active = presentation.isActive(action)
    return Button {
      onAction(action)
    } label: {
      Image(systemName: symbol(for: action))
        .font(
          .system(
            size: controlSymbolSize(for: action),
            weight: .semibold
          )
        )
        .frame(width: 32, height: 32)
        .foregroundStyle(active && action == .favorite ? Color.pink : .white)
        .background(.white.opacity(active ? 0.16 : 0), in: Circle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .disabled(!presentation.areControlsEnabled)
    .help(label(for: action))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label(for: action))
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityIdentifier("media.action.\(identifier(for: action))")
  }

  private func symbol(for action: MediaSurfaceAction) -> String {
    switch action {
    case .openPlayer: "macwindow"
    case .previous: "backward.end.fill"
    case .togglePlayPause: presentation.isPlaying ? "pause.fill" : "play.fill"
    case .next: "forward.end.fill"
    case .seek: "slider.horizontal.3"
    case .setPlaybackRate: "gauge.with.dots.needle.50percent"
    case .skipForward: "goforward"
    case .skipBackward: "gobackward"
    case .hideSource: "xmark"
    case .favorite: presentation.isActive(action) ? "heart.fill" : "heart"
    case .shuffle: "shuffle"
    case .repeatMode: "repeat"
    case .repeatOne: "repeat.1"
    case .copySource: "doc.on.doc"
    }
  }

  private func controlSymbolSize(for action: MediaSurfaceAction) -> CGFloat {
    switch action {
    case .previous, .next:
      22
    case .togglePlayPause:
      25
    default:
      13
    }
  }

  private func label(for action: MediaSurfaceAction) -> String {
    switch action {
    case .openPlayer: "打开播放器"
    case .previous: presentation.metadata.kind.usesTimeJumps ? "上一集" : "上一首"
    case .togglePlayPause: presentation.isPlaying ? "暂停" : "播放"
    case .next: presentation.metadata.kind.usesTimeJumps ? "下一集" : "下一首"
    case .seek: "调整播放进度"
    case .setPlaybackRate: "播放速度"
    case .skipForward: "快进"
    case .skipBackward: "快退"
    case .hideSource: "隐藏来源"
    case .favorite: presentation.favoriteLabel
    case .shuffle: "随机播放"
    case .repeatMode: "循环模式"
    case .repeatOne: presentation.repeatOneLabel
    case .copySource: "复制来源链接"
    }
  }

  private func identifier(for action: MediaSurfaceAction) -> String {
    switch action {
    case .openPlayer: "openPlayer"
    case .previous: "previous"
    case .togglePlayPause: "playPause"
    case .next: "next"
    case .seek: "seek"
    case .setPlaybackRate: "playbackRate"
    case .skipForward: "skipForward"
    case .skipBackward: "skipBackward"
    case .hideSource: "hideSource"
    case .favorite: "favorite"
    case .shuffle: "shuffle"
    case .repeatMode: "repeat"
    case .repeatOne: "repeatOne"
    case .copySource: "copySource"
    }
  }

  @ViewBuilder
  private func mediaBackground(artwork: CGImage?) -> some View {
    switch presentationStyle {
    case .notchAttached:
      Color.clear
    case .floatingCapsule:
      ZStack {
        if payload.appearance.artworkTreatment == .gradient {
          LinearGradient(
            colors: [.purple.opacity(0.42), .blue.opacity(0.2), .clear],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        } else if let artwork {
          Image(decorative: artwork, scale: 1)
            .resizable()
            .scaledToFill()
            .grayscale(
              payload.appearance.artworkTreatment == .monochrome ? 1 : 0
            )
            .blur(radius: 28)
            .opacity(reduceTransparency ? 0 : 0.28)
        }
        LinearGradient(
          colors: [.black.opacity(0.06), .black.opacity(0.58)],
          startPoint: .top,
          endPoint: .bottom
        )
      }
    }
  }

  private var surfaceShape: TopSurfaceShape {
    TopSurfaceShape(
      presentationStyle: presentationStyle,
      isExpanded: presentation.isExpanded,
      isQuickPeek: presentation.trackPeek != nil
    )
  }

  private var trackPeekTextTransition: AnyTransition {
    guard !reduceMotion else {
      return .opacity
    }
    return .asymmetric(
      insertion: .offset(x: 34).combined(with: .opacity),
      removal: .offset(x: -34).combined(with: .opacity)
    )
  }

  private var playerPageDescription: String? {
    guard let selection = payload.playerSelection,
      let index = selection.pageIDs.firstIndex(of: payload.sessionID)
    else { return nil }
    let position = "第 \(index + 1) 个播放器，共 \(selection.pageIDs.count) 个"
    return selection.displayed.isSystemPlayer ? position + "，系统控制" : position
  }

  private var accessibilitySummary: String {
    var parts = [presentation.title, presentation.artist, presentation.applicationName]
      .compactMap { $0 }
    if let playerPageDescription {
      if let name = presentation.playerApplicationName, !parts.contains(name) { parts.append(name) }
      parts.append(playerPageDescription)
    }
    return parts.joined(separator: "，")
  }
}

struct DirectionalMediaNotchLayout: Equatable {
  static let artworkSize: CGFloat = 20

  // Center the graphics between the curved shoulder and the camera, keeping
  // the entire wing tappable. Lift both by one Retina pixel for the lower curve.
  static func contentOffset(in wing: CGSize) -> CGSize {
    let inset = min(TopSurfaceShape.compactShoulder, max(0, wing.width - artworkSize))
    let lift = min(0.5, max(0, wing.height - artworkSize) / 2)
    return CGSize(width: inset / 2, height: -lift)
  }

  let surfaceSize: CGSize
  let obstructionSize: CGSize
  let baseWingWidth: CGFloat
  let extensionDirection: MediaTrackDirection?

  var leftWingFrame: CGRect {
    CGRect(
      x: 0,
      y: 0,
      width: leftWingWidth,
      height: topRowHeight
    )
  }

  var obstructionFrame: CGRect {
    CGRect(
      x: leftWingFrame.maxX,
      y: 0,
      width: obstructionWidth,
      height: min(obstructionSize.height, surfaceSize.height)
    )
  }

  var rightWingFrame: CGRect {
    CGRect(
      x: obstructionFrame.maxX,
      y: 0,
      width: rightWingWidth,
      height: topRowHeight
    )
  }

  var artworkFrame: CGRect {
    let width = min(resolvedBaseWingWidth, leftWingFrame.width)
    return CGRect(
      x: obstructionFrame.minX - width,
      y: leftWingFrame.minY,
      width: width,
      height: leftWingFrame.height
    )
  }

  var oppositeWingFrame: CGRect {
    switch extensionDirection {
    case .previous:
      rightWingFrame
    case .next:
      leftWingFrame
    case nil:
      .zero
    }
  }

  var changingWingFrame: CGRect {
    switch extensionDirection {
    case .previous:
      leftWingFrame
    case .next:
      rightWingFrame
    case nil:
      .zero
    }
  }

  private var topRowHeight: CGFloat {
    min(max(0, obstructionSize.height), surfaceSize.height)
  }

  private var obstructionWidth: CGFloat {
    min(max(0, obstructionSize.width), surfaceSize.width)
  }

  private var availableWingWidth: CGFloat {
    max(0, surfaceSize.width - obstructionWidth)
  }

  private var resolvedBaseWingWidth: CGFloat {
    min(max(0, baseWingWidth), availableWingWidth / 2)
  }

  private var directionalExtensionWidth: CGFloat {
    max(0, availableWingWidth - (2 * resolvedBaseWingWidth))
  }

  private var leftWingWidth: CGFloat {
    switch extensionDirection {
    case .previous:
      resolvedBaseWingWidth + directionalExtensionWidth
    case .next:
      resolvedBaseWingWidth
    case nil:
      availableWingWidth / 2
    }
  }

  private var rightWingWidth: CGFloat {
    max(0, availableWingWidth - leftWingWidth)
  }
}

struct MediaNotchQuickPeekLayout: Equatable {
  private static let metadataHorizontalInset: CGFloat = 8

  let surfaceSize: CGSize
  let obstructionSize: CGSize

  var leftWingFrame: CGRect {
    CGRect(x: 0, y: 0, width: wingWidth, height: topRowHeight)
  }

  var obstructionFrame: CGRect {
    CGRect(
      x: leftWingFrame.maxX,
      y: 0,
      width: obstructionWidth,
      height: topRowHeight
    )
  }

  var rightWingFrame: CGRect {
    CGRect(
      x: obstructionFrame.maxX,
      y: 0,
      width: wingWidth,
      height: topRowHeight
    )
  }

  var metadataFrame: CGRect {
    let inset = min(
      Self.metadataHorizontalInset,
      max(0, obstructionFrame.width / 2)
    )
    return CGRect(
      x: obstructionFrame.minX + inset,
      y: topRowHeight,
      width: max(0, obstructionFrame.width - (2 * inset)),
      height: max(0, surfaceSize.height - topRowHeight)
    )
  }

  private var topRowHeight: CGFloat {
    min(max(0, obstructionSize.height), surfaceSize.height)
  }

  private var obstructionWidth: CGFloat {
    min(max(0, obstructionSize.width), surfaceSize.width)
  }

  private var wingWidth: CGFloat {
    max(0, (surfaceSize.width - obstructionWidth) / 2)
  }
}

struct MediaBadges: View {
  let player: MediaSurfacePresentation

  var body: some View {
    HStack(spacing: 4) {
      ForEach(player.badgeLabels, id: \.self) { label in
        HStack(spacing: 2) {
          if player.metadata.isLive && label == player.contentLabel {
            Circle().fill(.red).frame(width: 5, height: 5)
          }
          Text(label).font(.system(size: 9, weight: .medium)).lineLimit(1)
            .minimumScaleFactor(0.78)
        }
        .foregroundStyle(.white.opacity(0.83))
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
      }
    }
    .accessibilityElement(children: .combine)
  }
}

struct MediaJumpControl: View {
  let player: MediaSurfacePresentation
  let forward: Bool
  let onAction: (MediaSurfaceAction) -> Void
  var size: CGFloat = 19
  var scrubber: MediaScrubState?

  func action(at date: Date) -> MediaSurfaceAction? {
    let position = scrubber.flatMap { state in
      state.sample.map { state.position(for: $0, at: date) }
    }
    return player.jump(forward: forward, at: date, from: position)
  }

  var body: some View {
    if let seconds = player.interval(forward: forward) {
      let label = (forward ? "快进 " : "快退 ") + seconds.formatted() + " 秒"
      let hasNumber = [5.0, 10, 15, 30, 45, 60, 90].contains(seconds)
      let icon = (forward ? "goforward" : "gobackward") + (hasNumber ? ".\(Int(seconds))" : "")
      Button {
        if let action = action(at: .now) { onAction(action) }
      } label: {
        Image(systemName: icon)
          .font(.system(size: size, weight: .medium))
          .frame(maxWidth: .infinity, minHeight: 30)
          .contentShape(Rectangle())
      }
      .buttonStyle(SurfacePressButtonStyle())
      .disabled(!player.areControlsEnabled)
      .help(label).accessibilityLabel(label)
      .accessibilityIdentifier(forward ? "media.action.skipForward" : "media.action.skipBackward")
    } else {
      Color.clear.accessibilityHidden(true)
    }
  }
}

/// Draw the button in SwiftUI so the same label is available to the island's
/// cached transition image. Only an explicit click opens the native menu.
struct MediaPlaybackRateMenu: View {
  let player: MediaSurfacePresentation
  let onAction: (MediaSurfaceAction) -> Void
  @State private var activeMenu: NSMenu?
  private static weak var trackingMenu: RateMenu?

  /// Moving from the island into its pop-up menu is still one interaction.
  static func deferPointerExit(_ reconcile: @escaping @MainActor () -> Void) -> Bool {
    guard let trackingMenu else { return false }
    trackingMenu.onDismiss = reconcile
    return true
  }

  private func speed(_ rate: Double) -> String {
    rate.formatted(.number.precision(.fractionLength(0...3))) + "×"
  }

  var body: some View {
    let selected = player.reportedPlaybackRate.map(speed) ?? "倍速"
    Button(action: chooseRate) {
      Text(selected)
        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: 43, minHeight: 21)
        .background(.white.opacity(0.14), in: Capsule())
        .frame(maxWidth: .infinity, minHeight: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .disabled(!player.areControlsEnabled)
    .help("播放速度")
    .accessibilityLabel("播放速度")
    .accessibilityValue(selected)
    .accessibilityIdentifier("media.action.playbackRate")
    .onDisappear { cancelMenu() }
    .onChange(of: player.sessionID) { cancelMenu() }
    .onChange(of: player.contentRevision) { cancelMenu() }
    .onChange(of: player.playbackRates) { cancelMenu() }
    .onChange(of: player.areControlsEnabled) { cancelMenu() }
  }

  private func cancelMenu() {
    activeMenu?.cancelTracking()
    activeMenu = nil
  }

  private func chooseRate() {
    guard player.areControlsEnabled, !player.playbackRates.isEmpty, activeMenu == nil else {
      return
    }
    let menu = RateMenu(title: "播放速度")
    for rate in player.playbackRates {
      let item = menu.addItem(
        withTitle: speed(rate), action: #selector(RateMenu.pick(_:)), keyEquivalent: "")
      item.target = menu
      item.representedObject = NSNumber(value: rate)
      item.state = rate == player.reportedPlaybackRate ? .on : .off
    }
    activeMenu = menu
    Self.trackingMenu = menu
    defer {
      activeMenu = nil
      Self.trackingMenu = nil
      menu.onDismiss?()
    }
    var location = NSEvent.mouseLocation
    if NSApp.currentEvent?.type == .keyDown, let window = NSApp.keyWindow {
      location = NSPoint(x: window.frame.midX, y: window.frame.midY)
    }
    if menu.popUp(positioning: nil, at: location, in: nil),
      activeMenu === menu, let rate = menu.rate
    {
      onAction(.setPlaybackRate(rate))
    }
  }

  @MainActor private final class RateMenu: NSMenu {
    private(set) var rate: Double?
    var onDismiss: (@MainActor () -> Void)?

    @objc func pick(_ item: NSMenuItem) {
      rate = (item.representedObject as? NSNumber)?.doubleValue
    }
  }
}
