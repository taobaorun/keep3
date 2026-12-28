import SwiftUI
import Testing
import XCTest

@testable import Keep3

private let musicID = "com.netease.163music"
private let movieID = "com.apple.QuickTimePlayerX"

private func player(
  _ id: String, pid: Int32, title: String? = "Snowfall", state: MediaPlaybackState = .paused,
  system: Bool = false, epoch: UInt64 = 1, artwork: Data? = nil, duration: Double? = 180
) -> MediaSessionSnapshot {
  let names = [musicID: "网易云音乐", movieID: "QuickTime Player", "com.apple.Safari": "Safari"]
  let session = MediaSession.normalize(
    .init(
      sessionID: "\(id):\(pid)", sourceBundleIdentifier: id, title: title,
      artist: id == musicID ? "冬夜电台" : nil, applicationName: names[id] ?? "播放器",
      artworkData: artwork, duration: duration, progress: duration == nil ? nil : 36,
      capabilities: id == movieID
        ? ["playPause", "seek"] : ["playPause", "previous", "next", "seek", "playbackRate"],
      playbackRates: [1, 1.5, 2], metadata: .init(kind: id == movieID ? .video : .music)))!
  return .init(
    session: session, playbackState: state, subscriptionEpoch: epoch,
    capabilityRevision: 1, contentRevision: 1, isSystemPlayer: system)
}

private func wire(_ item: MediaSessionSnapshot) -> MediaAdapterSnapshot {
  .init(
    session: item.session, playbackState: item.playbackState,
    capabilityRevision: item.capabilityRevision,
    contentRevision: item.contentRevision, isSystemPlayer: item.isSystemPlayer)
}

private func card(
  _ value: MediaPlayerSelection, expanded: Bool = true,
  appearance: MediaSurfaceAppearance = .standard
) -> MediaSurfacePayload {
  let primary = value.primary
  return MediaSurfacePayload(
    sessionID: primary.session.sessionID, contentRevision: primary.contentRevision,
    isExpanded: expanded, areControlsEnabled: true, session: primary.session,
    playbackState: primary.playbackState, capabilityRevision: primary.capabilityRevision,
    appearance: appearance, playerSelection: value)
}

extension MediaPlayerCatalog {
  fileprivate mutating func receiveOthers(
    _ snapshots: [MediaSessionSnapshot], policy: MediaSourcePolicy = .init()
  ) {
    guard let primary else { return }
    merge(
      snapshots.map(wire), for: primary.session.sessionID, epoch: primary.subscriptionEpoch,
      policy: policy, frontmost: nil, running: { _ in true })
  }
}

struct MediaPlayerCatalogTests {
  private let music = player(musicID, pid: 101, state: .playing, system: true)
  private let movie = player(movieID, pid: 102, title: nil, state: .playing, system: true)

  @Test func coldStartFindsPausedMusicAndSwitchingDoesNotChangeSystemOwner() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    #expect(catalog.selection == nil)
    let paused = player(musicID, pid: 101)
    catalog.receiveOthers([paused, paused, movie])
    #expect(catalog.select(paused.session.sessionID) == true)
    let selection = try #require(catalog.selection)
    #expect(selection.pageIDs == [movie.session.sessionID, music.session.sessionID])
    #expect(selection.primary.isSystemPlayer && !selection.displayed.isSystemPlayer)
    #expect(selection.displayed.playbackState == .paused)
    #expect(selection.displayed.session.applicationName == "网易云音乐")
    #expect(catalog.primary == movie)
    catalog.collapse()
    #expect(catalog.selection?.displayed == movie)
  }

  @Test func titlelessVideoRetainsTimelineAndPreviousCoverIsNeverReusedAcrossTracks() throws {
    var catalog = MediaPlayerCatalog()
    let art = Data([1, 2, 3])
    catalog.follow(player(musicID, pid: 101, state: .playing, system: true, artwork: art))
    catalog.follow(movie)
    #expect(catalog.select(music.session.sessionID) == true)
    #expect(catalog.alternate?.playbackState == .unknown)
    #expect(catalog.alternate?.session.artworkData == art)
    catalog.receiveOthers([player(musicID, pid: 101)])
    let old = try #require(catalog.alternate)
    #expect(old.session.artworkData == art)
    catalog.receiveOthers([player(musicID, pid: 101, title: "Different")])
    #expect(catalog.alternate?.session.artworkData == nil)
    #expect(catalog.alternate?.contentRevision != old.contentRevision)
    catalog.follow(music)
    #expect(catalog.alternate == nil)
    catalog.receiveOthers([player(movieID, pid: 102, title: nil)])
    #expect(catalog.select(movie.session.sessionID) == true)
    #expect(catalog.alternate?.session.duration == 180)
    #expect(catalog.alternate?.playbackState == .paused)
  }

  @Test func lateRefreshCannotCrossAnOwnerChangeEpochOrProcessRestart() {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    catalog.merge(
      [wire(player(musicID, pid: 101))], for: music.session.sessionID,
      epoch: 1, policy: .init(), frontmost: nil, running: { _ in true })
    catalog.merge(
      [wire(player(musicID, pid: 101))], for: movie.session.sessionID,
      epoch: 0, policy: .init(), frontmost: nil, running: { _ in true })
    #expect(catalog.selection == nil)
    catalog.receiveOthers([player(musicID, pid: 101)])
    #expect(catalog.select(music.session.sessionID) == true)
    catalog.prune(policy: .init(), frontmost: nil, running: { $0.processIdentifier == 222 })
    #expect(catalog.selection == nil)
    catalog.receiveOthers([player(musicID, pid: 222)])
    #expect(catalog.select(music.session.sessionID) == false)
    #expect(catalog.selection?.displayed == movie)
    catalog.follow(player(musicID, pid: 222, system: true, epoch: 2))
    #expect(catalog.selection == nil)
    catalog.follow(nil)
    #expect(catalog.primary == nil)
  }

  @Test func switchingToBackgroundThenClosingTheMovieReturnsPausedMusicWithoutPlaying() {
    var catalog = MediaPlayerCatalog()
    catalog.follow(music)
    catalog.follow(movie)
    let paused = player(musicID, pid: 101)
    catalog.receiveOthers([paused])
    #expect(catalog.select(paused.session.sessionID) == true)
    catalog.follow(paused)
    catalog.prune(policy: .init(), frontmost: nil, running: { $0.processIdentifier == 101 })
    #expect(catalog.primary?.playbackState == .paused)
    #expect(catalog.selection == nil)
  }

  @Test(arguments: [
    "com.apple.FaceTime", "com.apple.Phone", "dd.work.exclusive4antding",
    "5ZSL2CJU2T.com.dingtalk.meeting", "com.apple.avconferenced", "us.zoom.xos",
  ])
  func callsCanInterruptButNeverBecomePlaybackChoices(_ id: String) {
    let call = player(id, pid: 221, state: .playing)
    var catalog = MediaPlayerCatalog()
    catalog.follow(music)
    catalog.receiveOthers([call])
    #expect(catalog.selection == nil)
    #expect(!MediaSourcePolicy().allows(call, frontmostBundleIdentifier: nil))
    #expect(
      MediaAudioStream(pid: 221, bundleID: id, direction: .input).interruptionDelay(
        for: musicID, pid: 101) != nil)
  }

  @Test func respectsSourceAndPrivacySettings() {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    let paused = player(musicID, pid: 101)
    catalog.receiveOthers([paused], policy: .init(suppressedBundleIdentifiers: [musicID]))
    #expect(catalog.selection == nil)
    catalog.receiveOthers([paused])
    catalog.prune(
      policy: .init(hidesFrontmostSource: true), frontmost: musicID, running: { _ in true })
    #expect(catalog.selection == nil)
    for mode in [MediaPlaybackSource.music, .spotify, .system] {
      catalog.receiveOthers([paused], policy: .init(source: mode))
      #expect(catalog.selection == nil)
    }
    catalog.receiveOthers([player("com.apple.Safari", pid: 45, title: nil, duration: nil)])
    #expect(catalog.selection == nil)
  }

  @Test func fallbackPrefersTheSystemThenTheMostRecentSurvivingPlayer() {
    let apps = [musicID, movieID, "com.apple.Safari", "com.apple.FaceTime"].enumerated().map {
      MediaRemoteRunningApplication(
        processIdentifier: Int32($0.offset + 1), bundleIdentifier: $0.element, applicationName: nil)
    }
    var history = MediaPlayerHistory()
    history.record(apps[0])
    history.record(apps[1])
    history.record(apps[3])
    history.record(apps[1])
    let clients = [apps[2], apps[0], apps[1], apps[0], apps[3]].map {
      MediaRemotePlayerIdentity.registered(bundleID: $0.bundleIdentifier, pid: $0.processIdentifier)
    }
    #expect(history.candidates(clients, in: apps, preferred: apps[2].sessionID) == [0, 2, 1])
    #expect(history.candidates(clients, in: apps, excluding: apps[1].sessionID) == [1, 0])
    let remaining = [apps[0], apps[2]]
    history.prune(remaining)
    #expect(history.recent == [apps[0].sessionID])
    #expect(history.candidates(clients, in: remaining) == [1, 0])
  }

  @Test func browsingCannotSendSeeksOrRouteActionsToAReplacementPlayer() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    catalog.receiveOthers([player(musicID, pid: 101)])
    let main = try #require(catalog.selection)
    #expect(catalog.select(music.session.sessionID) == true)
    let selection = try #require(catalog.selection)
    let secondary = card(selection)
    let foreground = card(main)
    #expect(secondary.isBrowsingPlayer)
    #expect(!secondary.matchesPlayer(movie, browsing: false))
    #expect(!foreground.matchesPlayer(selection.displayed, browsing: true))
    #expect(!secondary.matchesPlayer(selection.displayed, browsing: false))
    #expect(secondary.matchesPlayer(selection.displayed, browsing: true))
    #expect(MediaProgressSample(secondary)?.identity.seekable == false)
    #expect(MediaProgressSample(foreground)?.identity.seekable == true)
    #expect(selection.command(for: .togglePlayPause)?.action == .play)
    #expect(selection.command(for: .previous)?.action == .previous)
    #expect(selection.command(for: .next)?.action == .next)
    #expect(selection.command(for: .seek(to: 15)) == nil)
    #expect(selection.command(for: .favorite) == nil)
    #expect(
      MediaSurfacePresentation(payload: card(selection)).primaryActions == [
        .previous, .togglePlayPause, .next,
      ])
    #expect(MediaSurfacePresentation(payload: card(selection)).playbackRates.isEmpty)
    #expect(card(selection, expanded: false).sessionID == movie.session.sessionID)
    #expect(card(selection, expanded: false).playerSelection == nil)
    guard
      case .media(let mirror) = TopSurfacePanelContent.media(secondary).atRest(
        calendar: .disabled, showsFocusTitle: true)
    else {
      Issue.record("Lost the compact mirror")
      return
    }
    #expect(mirror.sessionID == movie.session.sessionID)
    #expect(mirror.playerSelection == nil)
  }

  @Test func pausedFallbackCanResumeOnlyTheVisibleRegisteredItem() throws {
    // QuickTime can still be the media-key owner after its last window closes.
    // The only visible player is then a registered, paused music client.
    let owner = MediaRemoteRunningApplication(
      processIdentifier: 102, bundleIdentifier: movieID, applicationName: "QuickTime")
    let paused = player(musicID, pid: 101)
    let play = try #require(
      MediaPlayerCommand.fallbackPlay(
        for: wire(paused), behind: owner, source: .automatic))
    #expect(play.sessionID == paused.session.sessionID)
    #expect(play.ownerID == owner.sessionID)
    #expect(play.action == .play)
    #expect(play.matches(wire(paused)))
    #expect(!play.matches(wire(player(musicID, pid: 101, state: .playing))))
    #expect(!play.matches(wire(player(musicID, pid: 101, title: "New item"))))
    #expect(!play.matches(wire(player(musicID, pid: 103))))
    func target(_ id: String, locked: Bool = false) -> MediaCommandTarget {
      .init(sessionID: id, capabilityRevision: 1, contentRevision: 1, requiresClient: locked)
    }
    let card = target(paused.session.sessionID)
    #expect(play.permitsResume(.togglePlayPause, target: card, hasValue: false))
    #expect(!play.permitsResume(.togglePlayPause, target: card, hasValue: true))
    #expect(!play.permitsResume(.togglePlayPause, target: target(owner.sessionID), hasValue: false))
    #expect(
      !play.permitsResume(
        .togglePlayPause, target: target(paused.session.sessionID, locked: true), hasValue: false))
    for action: MediaRemoteCommandName in [.pause, .seek, .next, .previous, .favorite] {
      #expect(!play.permitsResume(action, target: card, hasValue: false))
    }
  }

  @Test func aStaleOrAmbiguousSourceCannotTakeOverPlayback() {
    let paused = player(musicID, pid: 101)
    let owner = MediaRemoteRunningApplication(
      processIdentifier: 102, bundleIdentifier: movieID, applicationName: nil)
    for source: MediaPlaybackSource in [.system, .music, .spotify] {
      #expect(
        MediaPlayerCommand.fallbackPlay(
          for: wire(paused), behind: owner, source: source) == nil)
    }
    for source in [
      player(musicID, pid: 101, state: .playing), player(musicID, pid: 101, state: .unknown),
      player(musicID, pid: 101, system: true), player(musicID, pid: 102),
      player(movieID, pid: 303), player("com.apple.Safari", pid: 105, title: nil, duration: nil),
    ] {
      #expect(
        MediaPlayerCommand.fallbackPlay(
          for: wire(source), behind: owner, source: .automatic) == nil)
    }
    let call = MediaRemoteRunningApplication(
      processIdentifier: 304, bundleIdentifier: "com.apple.FaceTime", applicationName: nil)
    #expect(
      MediaPlayerCommand.fallbackPlay(for: wire(paused), behind: call, source: .automatic) == nil)
    #expect(
      MediaPlayerCommand.fallbackPlay(for: wire(paused), behind: nil, source: .automatic) == nil)
  }

  @Test func pageCommandValidatesTheExactSessionItemAndLiveState() throws {
    let item = player(musicID, pid: 101)
    let command = MediaPlayerCommand(
      ownerID: movie.session.sessionID, player: item.session, action: .play)
    let data = try PropertyListEncoder().encode(command)
    let decoded = try PropertyListDecoder().decode(MediaPlayerCommand.self, from: data)
    #expect(decoded == command)
    #expect(decoded.matches(wire(item)))
    for invalid in [
      player(musicID, pid: 102), player(musicID, pid: 101, title: "Changed"),
      player(musicID, pid: 101, duration: 250), player(musicID, pid: 101, system: true),
      player(musicID, pid: 101, state: .playing), player(musicID, pid: 101, state: .unknown),
      player("com.apple.Safari", pid: 101),
    ] { #expect(!decoded.matches(wire(invalid))) }
    let pause = MediaPlayerCommand(
      ownerID: movie.session.sessionID, player: item.session, action: .pause)
    #expect(!pause.matches(wire(item)))
    #expect(pause.matches(wire(player(musicID, pid: 101, state: .playing))))
    #expect(
      !MediaPlayerCommand(ownerID: item.session.sessionID, player: item.session, action: .play)
        .matches(wire(item)))
  }

  @Test func pageCommandPrefersExplicitPlayAndPauseAndOnlyAdvertisedTransport() {
    var supported = MediaRemoteTransport()
    for action in MediaPlayerCommand.Action.allCases {
      #expect(MediaRemoteDispatch(playerAction: action, transport: supported) == nil)
    }
    supported.include(command: 2, options: nil)
    #expect(MediaRemoteDispatch(playerAction: .play, transport: supported)?.command == 2)
    #expect(MediaRemoteDispatch(playerAction: .previous, transport: supported) == nil)
    for number: Int32 in [0, 1, 4, 5] { supported.include(command: number, options: nil) }
    #expect(MediaRemoteDispatch(playerAction: .play, transport: supported)?.command == 0)
    #expect(MediaRemoteDispatch(playerAction: .pause, transport: supported)?.command == 1)
    #expect(MediaRemoteDispatch(playerAction: .next, transport: supported)?.command == 4)
    #expect(MediaRemoteDispatch(playerAction: .previous, transport: supported)?.command == 5)
    supported.noteDisabled(0)
    #expect(MediaRemoteDispatch(playerAction: .play, transport: supported) == nil)
  }

  @Test func explicitCommandsCannotInvertThePlayersState() {
    typealias Command = PlayerPlaybackMenu.Command
    #expect(Command(action: .togglePlayPause, state: .paused) == .play)
    #expect(Command(action: .togglePlayPause, state: .playing) == .pause)
    #expect(Command(action: .togglePlayPause, state: .unknown) == nil)
    #expect(Command("播放/暂停") == nil)
    #expect(Command("暂停") == .pause)
    #expect(Command("播放") == .play)
    #expect(Command("上一首") == .previous)
    #expect(Command("Next Track") == .next)
    #expect(Command(action: .setPlaybackRate(2), state: .playing) == nil)
  }

  @Test func tenPlayersAreAdjacentAndSurviveAReorderedRefresh() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(music)
    let background = (1...9).map { player("test.music.player\($0)", pid: Int32(200 + $0)) }
    catalog.receiveOthers(background)
    let ids = background.map(\.session.sessionID)
    let expected = [music.session.sessionID] + ids
    let pages = ExpandedSurfaceChoice.choices(
      available: [.priorities, .media, .calendar], pairing: .automatic, calendarAuthorized: true,
      applicationsEnabled: true, players: catalog.selection)
    #expect(
      pages == [.priorities, .player] + ids.map(ExpandedSurfaceChoice.otherPlayer) + [
        .pair, .calendar, .applications,
      ])
    var page = ExpandedSurfaceChoice.player
    for id in ids {
      page = try #require(page.neighbour(.next, in: pages))
      #expect(page.owner == .media)
      #expect(page.preferredMediaPage == .player)
      #expect(catalog.select(page.otherPlayerID) == true)
      catalog.receiveOthers(background.reversed())
      let selected = try #require(catalog.selection)
      #expect(selected.displayed.session.sessionID == id)
      #expect(selected.primary == music)
      #expect(selected.pageIDs == expected)
    }
    #expect(page.neighbour(.next, in: pages) == .pair)
    #expect(catalog.select(nil) == true)
    #expect(catalog.selection?.displayed == music)
    #expect(catalog.selection?.alternate == nil)
    let withoutMedia = ExpandedSurfaceChoice.choices(
      available: [.priorities], pairing: .always, calendarAuthorized: true,
      players: catalog.selection)
    #expect(withoutMedia == [.priorities])
  }

  @Test func serviceBudgetIncludesTenRegisteredPlayersWithoutMultiplyingArtworkMemory() {
    let apps = (0..<10).map { index in
      MediaRemoteRunningApplication(
        processIdentifier: Int32(index + 1), bundleIdentifier: "test.audio.player\(index)",
        applicationName: nil)
    }
    var history = MediaPlayerHistory()
    for app in apps { history.record(app) }
    let registered = apps.map {
      MediaRemotePlayerIdentity.registered(bundleID: $0.bundleIdentifier, pid: $0.processIdentifier)
    }
    let candidates = history.candidates(registered, in: apps, excluding: apps[0].sessionID)
      .prefix(MediaPlayerHistory.limit)
    #expect(candidates.count == 9)
    #expect(Set(candidates) == Set(1...9))
    for count in [1, 8, 9, MediaPlayerHistory.limit] {
      let limit = MediaPlayerHistory.artworkLimit(for: count)
      #expect(limit <= 512 * 1024)
      #expect(count * limit <= 4 * 1024 * 1024)
    }
  }

  @Test func independentPagesPreserveHeightAndOnlyCaptureTheDisplayedPrimary() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(music)
    catalog.receiveOthers([player(movieID, pid: 102)])
    let selected = try #require(catalog.selection)
    let single = MediaSurfacePayload(
      sessionID: music.session.sessionID, contentRevision: 1, isExpanded: true,
      areControlsEnabled: true, session: music.session, playbackState: .playing)
    let metrics = MediaExpandedLayoutMetrics(surfaceWidth: 344)
    for camera: CGFloat? in [nil, 32] {
      #expect(
        metrics.expandedHeight(player: .init(payload: card(selected)), camera: camera)
          == metrics.expandedHeight(player: .init(payload: single), camera: camera))
    }
    catalog.select(movie.session.sessionID)
    let browsing = try #require(catalog.selection)
    let content = TopSurfacePanelContent.media(card(browsing))
    var render = IslandRenderOptions()
    render.preferences.useLiveAudio = true
    let primary = TopSurfacePanelContent.media(card(selected))
    #expect(primary.audioSource(render: render, visible: true, reducedMotion: false) == musicID)
    #expect(primary.transitionIdentity != content.transitionIdentity)
    #expect(primary.containerIdentity == content.containerIdentity)
    #expect(content.keyboardNavigationGuidance.accessibilityInstructions.contains("↓"))
    #expect(content.audioSource(render: render, visible: true, reducedMotion: false) == nil)
    #expect(content.audioSource(render: render, visible: false, reducedMotion: false) == nil)
    #expect(content.audioSource(render: render, visible: true, reducedMotion: true) == nil)
    render.preferences.useLiveAudio = false
    #expect(content.audioSource(render: render, visible: true, reducedMotion: false) == nil)
  }

  @Test func switchingSystemOwnerDoesNotReorderPages() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    catalog.receiveOthers([player(musicID, pid: 101)])
    let before = try #require(catalog.selection)
    catalog.select(music.session.sessionID)
    catalog.follow(music)
    let after = try #require(catalog.selection)
    #expect(before.pageIDs == after.pageIDs)
    #expect(after.primary == music)
    #expect(catalog.select(music.session.sessionID) == false)
    #expect(after.displayed == music)
    catalog.collapse()
    #expect(catalog.selection?.pageIDs.first == music.session.sessionID)
    catalog.receiveOthers([])
    #expect(catalog.selection == nil)
  }

  @Test func aRegisteredClientCannotSendACommandToAnotherSystemOwner() {
    let inactive = MediaRemotePlayerIdentity.registered(bundleID: musicID, pid: 101)
    #expect(!inactive.permitsTransport(systemPID: 102))
    #expect(inactive.permitsTransport(systemPID: 101))
    #expect(inactive.permitsTransport(systemPID: 0))
    #expect(
      !MediaRemotePlayerIdentity.registered(bundleID: nil, pid: 101).permitsTransport(
        systemPID: 101))
    #expect(!MediaRemotePlayerIdentity.unidentifiedClient.permitsTransport(systemPID: 0))
  }

  @MainActor
  @Test func pairedAndExpandedActionsCarryTheCardThatInitiatedThem() throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(movie)
    catalog.receiveOthers([player(musicID, pid: 101)])
    catalog.select(music.session.sessionID)
    let selection = try #require(catalog.selection)
    let payload = card(selection)
    var seen = [String]()
    let actions = TopSurfaceActions(
      onMediaAction: { _ in Issue.record("Unexpected global transport") },
      onCardAction: { origin, _ in seen.append(origin.sessionID) },
      onProgressCommand: { _, _, _ in
        Issue.record("Unexpected system seek")
        return false
      })
    let scrubber = MediaScrubState(MediaProgressSample(payload))
    for content: TopSurfacePanelContent in [
      .media(payload), .pair(payload, .init(state: .loading, level: .expanded, revision: 1)),
    ] {
      let routed = actions.routingSeeks(for: content, through: scrubber)
      routed.onMediaAction(.togglePlayPause)
    }
    #expect(seen == [music.session.sessionID, music.session.sessionID])
  }
}

@MainActor
final class MediaPlayerPageRenderingTests: XCTestCase {
  private func cover() throws -> Data {
    let art = ZStack {
      LinearGradient(
        colors: [
          Color(red: 0.09, green: 0.17, blue: 0.26), Color(red: 0.62, green: 0.48, blue: 0.45),
          Color(red: 1, green: 0.61, blue: 0.4),
        ],
        startPoint: .top, endPoint: .bottom)
      Circle().fill(.white.opacity(0.9)).frame(width: 39).offset(x: 26, y: 7)
      Path { path in
        path.move(to: .init(x: 0, y: 90))
        path.addLine(to: .init(x: 79, y: 124))
        path.addLine(to: .init(x: 160, y: 98))
        path.addLine(to: .init(x: 160, y: 160))
        path.addLine(to: .init(x: 0, y: 160))
        path.closeSubpath()
      }.fill(Color(red: 0.07, green: 0.1, blue: 0.14))
    }.frame(width: 160, height: 160)
    let image = try XCTUnwrap(ImageRenderer(content: art).cgImage)
    return try XCTUnwrap(
      NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
  }

  func testMiddleClicksAndDownwardSwipesVisitTenPlayersAndWrap() throws {
    let music = player(musicID, pid: 101, state: .playing, system: true)
    let rest = (1...9).map { player("test.audio.source\($0)", pid: Int32(101 + $0)) }
    var catalog = MediaPlayerCatalog()
    catalog.follow(music)
    catalog.receiveOthers(rest)
    var page = ExpandedSurfaceChoice.player
    var visited = [music.session.sessionID]
    let cycle = {
      let choices = ExpandedSurfaceChoice.choices(
        available: [.media], pairing: .off, calendarAuthorized: false, players: catalog.selection)
      guard let next = page.neighbour(.next, in: choices),
        catalog.select(next.otherPlayerID), let selection = catalog.selection
      else { return XCTFail("The next player page was unavailable") }
      page = next
      visited.append(selection.displayed.session.sessionID)
      XCTAssertEqual(selection.primary, music)
    }
    let display = DisplayDescriptor(
      frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
      visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
      safeAreaInsets: .zero, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
    let layout = DisplayGeometry(descriptor: display).layout(level: .expanded)
    let panel = TopSurfacePanel(
      layout: layout, content: .media(card(try XCTUnwrap(catalog.selection))),
      actions: .init(
        onMediaAction: { _ in XCTFail("Paging sent a playback action") }, onCycle: cycle))
    defer { panel.retire() }
    let point = CGPoint(x: layout.surfaceFrameInScreen.midX, y: layout.surfaceFrameInScreen.midY)
    let raw = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .otherMouseDown,
        mouseCursorPosition: point, mouseButton: .center))
    let middle = try XCTUnwrap(NSEvent(cgEvent: raw))
    var recognizer = SurfaceGestureRecognizer()
    for index in 0..<10 {
      if index.isMultiple(of: 2) {
        XCTAssertTrue(panel.handlePointerEvent(middle, inScreen: point))
      } else {
        recognizer.updateContext(
          .init(
            component: .media, level: .expanded,
            generation: UInt64(index), mediaSessionID: visited.last, swipeUpCloses: true))
        XCTAssertNil(
          recognizer.handle(
            .init(
              deltaX: 0, deltaY: 32, isPrecise: true, physicalPhase: .began, momentumPhase: .none)))
        let intent = recognizer.handle(
          .init(
            deltaX: 0, deltaY: 0, isPrecise: true, physicalPhase: .ended, momentumPhase: .none))
        XCTAssertEqual(intent, .nextComponent)
        if intent == .nextComponent { cycle() }
      }
      panel.update(layout: layout, content: .media(card(try XCTUnwrap(catalog.selection))))
    }
    XCTAssertEqual(visited, ([music] + rest + [music]).map(\.session.sessionID))
    XCTAssertEqual(page, .player)
  }

  func testCompactWaveformExpandedButtonAndSpaceTargetTheSamePausedFallback() async throws {
    let item = player(musicID, pid: 101)
    let camera = CGSize(width: 185, height: 32)
    var sent: [MediaSurfaceAction] = []
    let actions = TopSurfaceActions(
      onMediaAction: { _ in XCTFail("Lost playback identity") },
      onCardAction: { origin, action in
        XCTAssertTrue(origin.matchesPlayer(item, browsing: false))
        sent.append(action)
      },
      onProgressCommand: { _, _, _ in
        XCTFail("Unexpected seek")
        return false
      })
    for expanded in [false, true] {
      let payload = MediaSurfacePayload(
        sessionID: item.session.sessionID, contentRevision: item.contentRevision,
        isExpanded: expanded, areControlsEnabled: true, session: item.session,
        playbackState: .paused, capabilityRevision: item.capabilityRevision)
      let content = TopSurfacePanelContent.media(payload)
      let scrubber = MediaScrubState(MediaProgressSample(payload))
      let routed = actions.routingSeeks(for: content, through: scrubber)
      let metrics = MediaExpandedLayoutMetrics(surfaceWidth: 380)
      let wing = SurfaceMetrics.mediaNotchedWingWidth
      let size =
        expanded
        ? CGSize(
          width: 380,
          height: metrics.expandedHeight(
            player: .init(payload: payload), camera: camera.height))
        : CGSize(width: camera.width + 2 * wing, height: camera.height)
      let point =
        expanded
        ? CGPoint(x: size.width / 2, y: metrics.bottomInset + 16)
        : CGPoint(x: size.width - wing / 2, y: size.height / 2)
      try await clickPlayer(
        payload, camera: camera, size: size, points: [point], onAction: routed.onMediaAction)
      if expanded { actions.togglePlayback(in: content, through: scrubber) }
    }
    XCTAssertEqual(sent, [.togglePlayPause, .togglePlayPause, .togglePlayPause])
  }

  func testPausedBackgroundMusicRespondsToTheThreeVisibleTransportButtons() async throws {
    var catalog = MediaPlayerCatalog()
    catalog.follow(player(movieID, pid: 102, title: nil, system: true))
    let music = player(musicID, pid: 101)
    catalog.receiveOthers([music])
    XCTAssertTrue(catalog.select(music.session.sessionID))
    let selection = try XCTUnwrap(catalog.selection)
    let payload = card(selection)
    let metrics = MediaExpandedLayoutMetrics(surfaceWidth: 380)
    let camera = CGSize(width: 185, height: 32)
    let size = CGSize(
      width: 380,
      height: metrics.expandedHeight(
        player: .init(payload: payload), camera: camera.height))
    var actions = [MediaSurfaceAction]()
    let points = [CGFloat(-1), 0, 1].map { slot in
      CGPoint(x: size.width / 2 + metrics.transportSpacing * slot, y: metrics.bottomInset + 16)
    }
    try await clickPlayer(payload, camera: camera, size: size, points: points) {
      actions.append($0)
    }
    XCTAssertEqual(actions, [.previous, .togglePlayPause, .next])
    let commands = actions.compactMap { selection.command(for: $0) }
    XCTAssertEqual(commands.map(\.action), [.previous, .play, .next])
    XCTAssertTrue(commands.allSatisfy { $0.sessionID == music.session.sessionID })
  }

  private func clickPlayer(
    _ payload: MediaSurfacePayload, camera: CGSize, size: CGSize, points: [CGPoint],
    onAction: @escaping (MediaSurfaceAction) -> Void
  ) async throws {
    let host = NSHostingView(
      rootView: MediaSurfaceView(
        payload: payload, presentationStyle: .notchAttached(notchSize: camera), surfaceSize: size,
        onAction: onAction, onActivateSurface: {}, onRequestKeyboardNavigation: {},
        onSurfaceNavigation: { _ in }
      ).frame(width: size.width, height: size.height))
    let panel = NSPanel(
      contentRect: .init(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    panel.contentView = host
    panel.alphaValue = 0
    panel.orderFront(nil)
    defer {
      panel.orderOut(nil)
      panel.contentView = nil
    }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    await Task.yield()
    // Deliver window-local clicks without sending any input to the desktop.
    for point in points {
      for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        panel.sendEvent(event)
        await Task.yield()
      }
    }
  }

  func testMusicAndQuickTimeEachHaveOnePage() throws {
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "\(musicID):101", sourceBundleIdentifier: musicID,
          title: "凌晨两点的海岸线", artist: "冬夜电台", applicationName: "网易云音乐",
          artworkData: try cover(), duration: 268, progress: 93,
          capabilities: ["previous", "playPause", "next"])))
    var catalog = MediaPlayerCatalog()
    catalog.follow(
      .init(
        session: session, playbackState: .playing, subscriptionEpoch: 1, capabilityRevision: 1,
        contentRevision: 1))
    catalog.receiveOthers([player(movieID, pid: 102, title: nil)])
    let first = try XCTUnwrap(catalog.selection)
    XCTAssertTrue(catalog.select("\(movieID):102"))
    let second = try XCTUnwrap(catalog.selection)
    catalog.follow(player(movieID, pid: 102, title: nil, system: true))
    catalog.receiveOthers([
      .init(
        session: session, playbackState: .paused, subscriptionEpoch: 1,
        capabilityRevision: 1, contentRevision: 1, isSystemPlayer: false)
    ])
    XCTAssertTrue(catalog.select(session.sessionID))
    let background = try XCTUnwrap(catalog.selection)
    XCTAssertEqual(
      MediaSurfacePresentation(payload: card(background)).primaryActions,
      [.previous, .togglePlayPause, .next])
    let appearance = MediaSurfaceAppearance(
      artworkTreatment: .artwork, showsWaveform: true, usesSoftArtworkTransition: true,
      showsMediaTitleExtras: true, secondaryAction: .none, backgroundOpacity: 1)
    let width: CGFloat = 380
    for (name, selection) in [("Music", first), ("QuickTime", second), ("PausedMusic", background)]
    {
      let payload = card(selection, appearance: appearance)
      let height = MediaExpandedLayoutMetrics(surfaceWidth: width).expandedHeight(
        player: .init(payload: payload), camera: 32)
      XCTAssertEqual(height, 175)
      let preview = MediaSurfaceView(
        payload: payload,
        presentationStyle: .notchAttached(notchSize: .init(width: 185, height: 32)),
        surfaceSize: .init(width: width, height: height), onAction: { _ in }, onActivateSurface: {},
        onRequestKeyboardNavigation: {}, onSurfaceNavigation: { _ in }
      )
      .frame(width: width, height: height)
      .padding(.horizontal, 55).padding(.bottom, 36)
      .background(
        LinearGradient(
          colors: [
            Color(red: 0.30, green: 0.35, blue: 0.42),
            Color(red: 0.60, green: 0.52, blue: 0.49),
          ], startPoint: .topLeading, endPoint: .bottomTrailing)
      )
      .environment(\.displayScale, 2)
      .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
      let renderer = ImageRenderer(content: preview)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.width, 980)
      let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
      attachment.name = "Keep3-Player-\(name)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  func testPlayerSwitchesInExpandedAndPairedLayouts() throws {
    var catalog = MediaPlayerCatalog()
    let movie = player(movieID, pid: 102, title: nil, state: .playing, system: true)
    catalog.follow(movie)
    let music = player(musicID, pid: 101, title: "凌晨两点的海岸线", artwork: try cover())
    catalog.receiveOthers([music])
    let main = try XCTUnwrap(catalog.selection)
    XCTAssertTrue(catalog.select(music.session.sessionID))
    let alternate = try XCTUnwrap(catalog.selection)
    var failed = alternate
    failed.commandFailed = true
    catalog.receiveOthers([music, player("com.apple.Safari", pid: 103)])
    let three = try XCTUnwrap(catalog.selection)
    catalog.receiveOthers([
      music, player("com.apple.Safari", pid: 103), player("com.apple.Music", pid: 104),
    ])
    let many = try XCTUnwrap(catalog.selection)
    catalog = .init()
    catalog.follow(
      player(
        musicID, pid: 101, title: "凌晨两点的海岸线", state: .playing,
        system: true, artwork: try cover()))
    catalog.receiveOthers([player(movieID, pid: 102, title: nil)])
    let nowPlaying = try XCTUnwrap(catalog.selection)
    catalog.follow(
      player(
        musicID, pid: 101, title: "一首需要滚动才能显示完整曲名的歌",
        state: .paused, system: true, artwork: try cover()))
    let paused = try XCTUnwrap(catalog.selection)
    catalog.follow(
      player(movieID, pid: 102, title: "来自 QuickTime 的短片", system: true, duration: nil))
    let inline = try XCTUnwrap(catalog.selection)
    let style = TopSurfacePresentationStyle.notchAttached(notchSize: .init(width: 185, height: 32))
    let content = VStack(spacing: 14) {
      HStack(alignment: .top, spacing: 12) {
        sample(card(nowPlaying), style: style)
        sample(card(paused), style: .floatingCapsule)
      }
      HStack(alignment: .top, spacing: 12) {
        sample(card(main), style: style)
        sample(card(alternate), style: style)
      }
      HStack(alignment: .top, spacing: 12) {
        sample(card(failed), style: style)
        sample(card(three), style: style)
      }
      HStack(alignment: .top, spacing: 12) {
        sample(card(inline), style: style)
        sample(card(inline), style: .floatingCapsule)
      }
      HStack(alignment: .top, spacing: 12) {
        sample(card(many), style: style)
        IslandPairView(
          media: card(alternate), calendar: .init(state: .loading, level: .expanded, revision: 1),
          style: style, size: .init(width: 428, height: 196), actions: .init())
      }
    }
    .environment(\.displayScale, 2)
    .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
    .padding(18).background(Color.gray)
    // AppKit is needed for the native seek target. ImageRenderer would
    // replace that NSViewRepresentable with an unsupported-view placeholder.
    let host = NSHostingView(rootView: content)
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(host.bounds.width, 820, accuracy: 0.5)
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let attachment = XCTAttachment(
      image: NSImage(
        cgImage: try XCTUnwrap(bitmap.cgImage), size: host.bounds.size))
    attachment.name = "Keep3-Multiple-Players"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func sample(_ payload: MediaSurfacePayload, style: TopSurfacePresentationStyle)
    -> some View
  {
    let height = MediaExpandedLayoutMetrics(surfaceWidth: 344).expandedHeight(
      player: .init(payload: payload), camera: style.isAttached ? 32 : nil)
    return MediaSurfaceView(
      payload: payload, presentationStyle: style, surfaceSize: .init(width: 344, height: height),
      onAction: { _ in }, onActivateSurface: {}, onRequestKeyboardNavigation: {},
      onSurfaceNavigation: { _ in }
    )
    .frame(width: 344, height: height)
  }
}

private actor PlayerDirectoryFixture: MediaSessionAdapter {
  private let items: [MediaAdapterSnapshot]
  private var blocked = false
  private var pending: CheckedContinuation<Void, Never>?
  private(set) var queries = 0
  private(set) var sends = 0
  private(set) var workspaceRefreshes = 0
  private(set) var menuActions: [String] = []
  private(set) var targeted: [MediaPlayerCommand] = []
  private var commandResult = MediaPlayerCommand.Result.accepted

  init(_ snapshot: MediaSessionSnapshot) { items = [wire(snapshot)] }
  func start() -> MediaCompatibilityReport { .unavailable }
  func stop() {}
  func otherPlayers(for sessionID: String) async -> [MediaAdapterSnapshot]? {
    queries += 1
    if blocked { await withCheckedContinuation { pending = $0 } }
    return items
  }
  func block() { blocked = true }
  func release() {
    blocked = false
    pending?.resume()
    pending = nil
  }
  func send(_ action: MediaSurfaceAction, to target: MediaCommandTarget)
    -> MediaCommandDispatchResult
  {
    sends += 1
    return .rejected
  }
  func refreshWorkspaceContext() async { workspaceRefreshes += 1 }
  func setCommandResult(_ result: MediaPlayerCommand.Result) { commandResult = result }
  func sendPlayerCommand(_ command: MediaPlayerCommand) async -> MediaPlayerCommand.Result {
    targeted.append(command)
    return commandResult
  }
  func sendToMenu(_ command: MediaPlayerCommand.Action, _ snapshot: MediaSessionSnapshot) -> Bool {
    menuActions.append(snapshot.session.sessionID)
    return true
  }

  nonisolated var menu: PlayerPlaybackMenu.Perform {
    { await self.sendToMenu($0, $1) }
  }
}

@MainActor
struct MediaPlayerBrowserTests {
  private let movie = player(movieID, pid: 101, title: nil, state: .playing, system: true)
  private let paused = player(musicID, pid: 102)

  private func waitFor(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !(await condition()) {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  @Test func browsingAndClosingNeverDispatchPlaybackOrRetargetTheSystem() async throws {
    let service = PlayerDirectoryFixture(paused)
    let browser = MediaPlayerBrowser(
      adapter: service, menu: service.menu, isRunning: { _ in true }, onChange: {})
    browser.update(movie, policy: .init(), frontmost: nil)
    #expect(await service.queries == 0)
    browser.setExpanded(true)
    try await waitFor { browser.selection != nil }
    #expect(browser.select(paused.session.sessionID))
    #expect(browser.selection?.controls.contains(.playPause) == true)
    #expect(await service.targeted.isEmpty)
    #expect(browser.selection?.displayed.session.sessionID == paused.session.sessionID)
    #expect(browser.selection?.primary == movie)
    browser.setExpanded(false)
    #expect(browser.selection == nil)
    browser.setExpanded(true)
    #expect(browser.selection?.displayed == movie)
    #expect(await service.sends == 0)
    #expect(await service.menuActions.isEmpty)
    browser.reset()
  }

  @Test func onlyAnExplicitActionTargetsAnAlternateAndOnlyMacOSCanPromoteIt() async throws {
    let service = PlayerDirectoryFixture(paused)
    let browser = MediaPlayerBrowser(
      adapter: service, menu: service.menu, isRunning: { _ in true }, onChange: {})
    browser.update(movie, policy: .init(), frontmost: nil)
    browser.setExpanded(true)
    try await waitFor { browser.selection != nil }
    #expect(browser.select(paused.session.sessionID))
    #expect(browser.selection?.controls.contains(.playPause) == true)
    browser.perform(.seek(to: 19))
    browser.perform(.setPlaybackRate(2))
    browser.perform(.togglePlayPause)
    browser.perform(.next)
    try await waitFor { await service.workspaceRefreshes == 1 }
    #expect(await service.sends == 0)
    #expect(await service.menuActions.isEmpty)
    #expect(
      await service.targeted == [
        .init(ownerID: movie.session.sessionID, player: paused.session, action: .play)
      ])
    #expect(browser.selection?.primary == movie)
    #expect(browser.selection?.alternate?.playbackState == .paused)
    let music = player(musicID, pid: 102, state: .playing, system: true)
    browser.update(music, policy: .init(), frontmost: nil)
    #expect(browser.selection?.primary == music)
    #expect(browser.selection?.alternate == nil)
    #expect(!browser.select(music.session.sessionID))
    #expect(browser.select(nil))
    #expect(browser.selection?.controls.isEmpty == true)
    browser.reset()
  }

  @Test(arguments: [MediaPlayerCommand.Result.rejected, .unavailable])
  func failedDeliveryCannotToggleAnotherPlayerOrSendTwice(_ result: MediaPlayerCommand.Result)
    async throws
  {
    let service = PlayerDirectoryFixture(paused)
    await service.setCommandResult(result)
    let browser = MediaPlayerBrowser(
      adapter: service, menu: service.menu, isRunning: { _ in true }, onChange: {})
    browser.update(movie, policy: .init(), frontmost: nil)
    browser.setExpanded(true)
    try await waitFor { browser.selection != nil }
    #expect(browser.select(paused.session.sessionID))
    browser.perform(.togglePlayPause)
    browser.perform(.togglePlayPause)
    try await waitFor { browser.selection?.isBusy == false }
    #expect(await service.targeted.count == 1)
    #expect(await service.sends == 0)
    #expect(await service.menuActions.count == (result == .unavailable ? 1 : 0))
    #expect(browser.selection?.commandFailed == (result == .rejected))
    #expect(browser.selection?.controls == [.previous, .playPause, .next])
    browser.reset()
  }

  @Test func aQueryCompletingAfterCollapseOrLockCannotRevealCards() async throws {
    let service = PlayerDirectoryFixture(paused)
    await service.block()
    var refreshes = 0
    let browser = MediaPlayerBrowser(
      adapter: service, menu: service.menu, isRunning: { _ in true }, onChange: { refreshes += 1 })
    browser.update(movie, policy: .init(), frontmost: nil)
    browser.setExpanded(true)
    try await waitFor { await service.queries == 1 }
    browser.refresh()
    browser.reset()
    await service.release()
    await Task.yield()
    #expect(browser.selection == nil)
    #expect(refreshes == 0)
    #expect(await service.queries == 1)
    #expect(await service.sends == 0)
  }

  @Test func previousSourceSelectionCannotSurviveProcessExit() async throws {
    let service = PlayerDirectoryFixture(paused)
    var running = true
    let browser = MediaPlayerBrowser(
      adapter: service, menu: service.menu, isRunning: { _ in running }, onChange: {})
    browser.update(movie, policy: .init(), frontmost: nil)
    browser.setExpanded(true)
    try await waitFor { browser.selection != nil }
    #expect(browser.select(paused.session.sessionID))
    running = false
    browser.update(movie, policy: .init(), frontmost: nil)
    #expect(browser.selection == nil)
    browser.perform(.togglePlayPause)
    #expect(await service.menuActions.isEmpty)
    browser.reset()
  }
}

@MainActor
final class MediaSpaceTests: XCTestCase {
  private let layout = SurfaceLayout(
    panelFrame: CGRect(x: 200, y: 500, width: 420, height: 220),
    surfaceFrameInPanel: CGRect(x: 10, y: 20, width: 400, height: 200), obstructionSize: nil)

  func testSpaceIsLimitedToTheExpandedPlayerAndItsHalfOfAPair() throws {
    let item = player(musicID, pid: 101, system: true)
    let expanded = MediaSurfacePayload(
      sessionID: item.session.sessionID, contentRevision: 1,
      isExpanded: true, areControlsEnabled: true, session: item.session)
    let calendar = CalendarSurfacePayload(state: .loading, level: .expanded, revision: 1)
    func frame(_ content: TopSurfacePanelContent) -> CGRect? {
      TopSurfacePanelState(layout: layout, content: content, frameAnimationKind: .none)
        .playerSpaceFrame
    }
    XCTAssertEqual(frame(.media(expanded)), layout.surfaceFrameInPanel)
    let left = try XCTUnwrap(frame(.pair(expanded, calendar)))
    XCTAssertTrue(left.contains(.init(x: 130, y: 150)))
    XCTAssertFalse(left.contains(.init(x: 210, y: 150)))
    XCTAssertFalse(left.contains(.init(x: 355, y: 150)))
    XCTAssertNil(frame(.applications(returningTo: .media(expanded))))
    XCTAssertNil(frame(.notice(.charging(30))))
    XCTAssertNil(frame(.calendar(calendar)))
    XCTAssertNil(
      frame(
        .media(
          .init(
            sessionID: "a", contentRevision: 1, isExpanded: false,
            areControlsEnabled: true, session: item.session))))
    XCTAssertNil(
      frame(
        .media(
          .init(
            sessionID: "a", contentRevision: 1, isExpanded: true,
            areControlsEnabled: true))))
  }

  func testSpaceUsesExactlyTheVisibleButtonAndSkipsBusyOrHiddenPlayers() throws {
    var catalog = MediaPlayerCatalog()
    let music = player(musicID, pid: 101, system: true)
    let movie = player(movieID, pid: 102, title: nil)
    catalog.follow(music)
    catalog.receiveOthers([movie])
    let main = try XCTUnwrap(catalog.selection)
    XCTAssertTrue(catalog.select(movie.session.sessionID))
    var other = try XCTUnwrap(catalog.selection)
    var targetIDs = [String]()
    let actions = TopSurfaceActions(
      onMediaAction: { _ in XCTFail("Space cannot bypass the displayed card") },
      onCardAction: { value, action in
        XCTAssertEqual(action, .togglePlayPause)
        targetIDs.append(value.sessionID)
      })
    let calendar = CalendarSurfacePayload(state: .loading, level: .expanded, revision: 1)
    let scrubber = MediaScrubState(nil)
    actions.togglePlayback(in: .media(card(main)), through: scrubber)
    actions.togglePlayback(in: .media(card(other)), through: scrubber)
    actions.togglePlayback(in: .pair(card(main), calendar), through: scrubber)
    other.isBusy = true
    actions.togglePlayback(in: .media(card(other)), through: scrubber)
    actions.togglePlayback(in: .calendar(calendar), through: scrubber)
    actions.togglePlayback(in: .media(card(main, expanded: false)), through: scrubber)
    actions.togglePlayback(in: .applications(returningTo: .media(card(main))), through: scrubber)
    XCTAssertEqual(
      targetIDs, [music.session.sessionID, movie.session.sessionID, music.session.sessionID])
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 49, modifiers: []))
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 49, modifiers: [.command]))
  }
}
