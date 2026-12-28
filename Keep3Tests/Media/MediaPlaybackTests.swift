import AppKit
import SwiftUI
import XCTest

@testable import Keep3

final class MediaPlaybackTests: XCTestCase {
  private let player = MediaRemoteRunningApplication(
    processIdentifier: 71, bundleIdentifier: "org.example.audio", applicationName: "Audio")
  private let titleKey = "kMRMediaRemoteNowPlayingInfoTitle"
  private let typeKey = "kMRMediaRemoteNowPlayingInfoMediaType"
  private let rateKey = "kMRMediaRemoteNowPlayingInfoPlaybackRate"
  private let ratesKey = "kMRMediaRemoteCommandInfoSupportedPlaybackRates"

  func testPlayerChoicesRoundTripAndChangingOptionsInvalidateStaleCommands() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    var transport = MediaRemoteTransport(capabilities: [.playPause, .previous, .next])
    transport.include(command: 19, options: [ratesKey: [2.0, true, 1, 1.25, 2, -1, 0, 12]])
    transport.include(
      command: 17, options: ["kMRMediaRemoteCommandInfoPreferredIntervalsKey": [30]])
    transport.include(command: 18, options: ["kMRMediaRemoteCommandInfoSkipInterval": 10])
    let input: NSDictionary = [
      titleKey: "A", typeKey: "MRMediaRemoteMediaTypePodcast", rateKey: 1.25,
      "kMRMediaRemoteNowPlayingInfoIsExplicitTrack": true,
    ]
    func snapshot() throws -> MediaAdapterSnapshot {
      let wire = try XCTUnwrap(
        encoder.snapshot(
          information: input, playbackState: .playing, application: player,
          transport: transport))
      let data = try PropertyListSerialization.data(
        fromPropertyList: wire, format: .binary, options: 0)
      let result = try XCTUnwrap(
        try PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary)
      return try XCTUnwrap(MediaAdapterSnapshot(propertyList: result))
    }
    let first = try snapshot()
    XCTAssertEqual(first.session.reportedPlaybackRate, 1.25)
    XCTAssertEqual(first.session.playbackRates, [1, 1.25, 2])
    XCTAssertEqual(first.session.metadata.kind, .podcast)
    XCTAssertEqual(first.session.metadata.badges, [.explicit])
    XCTAssertEqual(first.session.skipForwardInterval, 30)
    XCTAssertEqual(first.session.skipBackwardInterval, 10)
    XCTAssertTrue(
      first.session.capabilities.isSuperset(of: [
        .playPause, .next, .previous, .playbackRate, .skipBackward, .skipForward,
      ]))
    XCTAssertEqual(
      presentation(first.session).primaryActions, [.previous, .togglePlayPause, .next])
    XCTAssertEqual(presentation(first.session).jump(forward: true, at: .now), .skipForward(by: 30))
    XCTAssertEqual(
      presentation(first.session).jump(forward: false, at: .now), .skipBackward(by: 10))
    transport.include(command: 19, options: [ratesKey: [0.75, 1, 1.5]])
    let second = try snapshot()
    XCTAssertEqual(second.capabilityRevision, first.capabilityRevision + 1)
    XCTAssertEqual(second.contentRevision, first.contentRevision)
    transport.include(
      command: 17, options: ["kMRMediaRemoteCommandInfoPreferredIntervalsKey": [45]])
    let third = try snapshot()
    XCTAssertEqual(third.capabilityRevision, second.capabilityRevision + 1)
    XCTAssertEqual(third.session.skipForwardInterval, 45)
    XCTAssertEqual(third.contentRevision, first.contentRevision)
  }

  func testRateRequiresAnEnabledCommandAndValidProviderValues() throws {
    let input: NSDictionary = [
      typeKey: "kMRMediaRemoteNowPlayingInfoTypeAudio",
      titleKey: "LIVE Lossless Dolby Atmos Explicit Podcast", rateKey: 1.5,
    ]
    var encoder = MediaRemoteSnapshotEncoder()
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: input, playbackState: .playing, application: player,
        capabilities: [.playPause, .playbackRate]))
    let first = try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire))
    XCTAssertEqual(first.session.reportedPlaybackRate, 1.5)
    XCTAssertEqual(first.session.playbackRates, [])
    XCTAssertEqual(first.session.capabilities, [.playPause])
    XCTAssertEqual(first.session.metadata, .init())
    XCTAssertNil(presentation(first.session).contentLabel)
    XCTAssertFalse(presentation(first.session).hasTimeJumps)
    XCTAssertTrue(
      MediaRemoteTransport.validRates(
        [true, false, 0, -1, NSNumber(value: Double.infinity), NSNumber(value: Double.nan)]).isEmpty
    )
    XCTAssertTrue(MediaRemoteTransport.validRates(Array(repeating: 1, count: 33)).isEmpty)

    let invalid = NSMutableDictionary(dictionary: wire)
    invalid["capabilities"] = ["playPause", "playbackRate", "skipForward", "skipBackward"]
    invalid["playbackRate"] = true
    invalid["playbackRates"] = [true, 0, 9]
    invalid["skipForwardInterval"] = -1
    invalid["skipBackwardInterval"] = true
    invalid["badges"] = ["unknown", "Dolby"]
    invalid["contentKind"] = "unsupported"
    let second = try XCTUnwrap(MediaAdapterSnapshot(propertyList: invalid))
    XCTAssertNil(second.session.reportedPlaybackRate)
    XCTAssertEqual(second.session.playbackRate, 1)
    XCTAssertEqual(second.session.metadata, .init())
    XCTAssertEqual(second.session.capabilities, [.playPause])
  }

  func testDisabledCommandsOverrideOlderSkipMetadata() {
    let flags: NSDictionary = [
      "kMRMediaRemoteNowPlayingInfoSupportsFastForward15Seconds": true,
      "kMRMediaRemoteNowPlayingInfoSupportsRewind15Seconds": true,
    ]
    var player = MediaRemoteTransport(capabilities: [.playPause])
    let initial = player.resolved(in: flags, metadata: .init())
    XCTAssertEqual(initial.forward?.interval, 15)
    XCTAssertEqual(initial.backward?.interval, 15)
    player.noteDisabled(13)
    let partial = player.resolved(in: flags, metadata: .init())
    XCTAssertNil(partial.forward)
    XCTAssertEqual(partial.backward?.interval, 15)
    player.noteDisabled(18)
    let disabled = player.resolved(in: flags, metadata: .init())
    XCTAssertEqual(disabled.capabilities, [.playPause])
    XCTAssertNil(disabled.backward)
    XCTAssertNil(
      MediaRemoteDispatch(action: .skipForward, value: 15, transport: disabled, duration: 120))
  }

  func testLiveAndSkipProhibitedItemsNeverExposeJumpControls() throws {
    var transport = MediaRemoteTransport(capabilities: [.playPause, .seek, .next])
    transport.include(command: 17, options: nil)
    transport.include(command: 18, options: nil)
    transport.include(command: 19, options: [ratesKey: [1, 1.5, 2]])
    let live = NSMutableDictionary(dictionary: [
      titleKey: "News", typeKey: "kMRMediaRemoteNowPlayingInfoTypeVideo",
      "kMRMediaRemoteNowPlayingInfoIsAlwaysLive": true,
      "kMRMediaRemoteNowPlayingInfoDuration": 900,
      "kMRMediaRemoteNowPlayingInfoElapsedTime": 30,
    ])
    var encoder = MediaRemoteSnapshotEncoder()
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: live, playbackState: .playing, application: player,
        transport: transport))
    let first = try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire))
    XCTAssertTrue(first.session.metadata.isLive)
    XCTAssertEqual(first.session.metadata.kind, .video)
    XCTAssertEqual(first.session.capabilities, [.playPause, .next])
    XCTAssertNil(first.session.duration)
    XCTAssertNil(first.session.progress)
    XCTAssertTrue(first.session.playbackRates.isEmpty)
    XCTAssertEqual(presentation(first.session).contentLabel, "直播")
    XCTAssertNil(presentation(first.session).jump(forward: true, at: .now))
    XCTAssertFalse(presentation(first.session).canSeek)
    live["kMRMediaRemoteNowPlayingInfoIsAlwaysLive"] = false
    live["kMRMediaRemoteNowPlayingInfoProhibitsSkip"] = true
    let denied = transport.resolved(in: live, metadata: .init())
    XCTAssertNil(denied.forward)
    XCTAssertNil(denied.backward)
    XCTAssertFalse(denied.capabilities.contains(.seek))
    XCTAssertTrue(denied.capabilities.contains(.playbackRate))
  }

  func testActiveFormatNeedsCurrentContentAndExplicitFormatEvidence() {
    var info: [String: Any] = [
      titleKey: "演出", "kMRMediaRemoteNowPlayingInfoArtist": "歌手",
      "kMRMediaRemoteNowPlayingInfoContentItemIdentifier": "item-a",
    ]
    func details(_ format: NSDictionary, identifier: String = "item-a") -> MediaItemDetails {
      .init(
        identifier: identifier, title: "演出", artist: "歌手", album: nil,
        isLive: false, isExplicit: false, activeFormat: format)
    }
    func metadata(_ value: MediaItemDetails) -> MediaPlaybackMetadata {
      MediaPlaybackMetadata.read(info as NSDictionary, source: "com.apple.Music", details: value)
    }
    for format in [
      ["tier": 2], ["tier": 3], ["codec": 0x616C_6163], ["codec": 0x666C_6163],
    ] {
      XCTAssertEqual(metadata(details(format as NSDictionary)).badges, [.lossless])
    }
    XCTAssertEqual(metadata(details(["renderingMode": 5])).badges, [.dolbyAtmos])
    for format: NSDictionary in [
      ["tier": 4, "renderingMode": 3, "spatialized": true],
      ["multichannel": true, "sampleRate": 192000, "bitDepth": 24],
      ["codec": 0x6563_2D33, "renderingMode": 4],
      ["tier": "2", "renderingMode": 5.1], ["tier": true], [:],
    ] {
      XCTAssertTrue(metadata(details(format)).badges.isEmpty)
    }
    XCTAssertTrue(metadata(details(["tier": 3], identifier: "item-b")).badges.isEmpty)
    info["kMRMediaRemoteNowPlayingInfoArtist"] = "其他歌手"
    XCTAssertTrue(metadata(details(["renderingMode": 5])).badges.isEmpty)
    info["kMRMediaRemoteNowPlayingInfoIsExplicitTrack"] = true
    XCTAssertEqual(metadata(details(["tier": 2])).badges, [.explicit])
  }

  func testProviderIdentityMediaTypeAndEpisodeLinkAreUsedConservatively() {
    XCTAssertEqual(MediaPlaybackMetadata.read([:], source: "com.apple.podcasts").kind, .podcast)
    XCTAssertEqual(MediaPlaybackMetadata.read([:], source: "com.spotify.client").kind, .unknown)
    let link = "kMRMediaRemoteNowPlayingInfoExternalContentIdentifier"
    let episode: NSDictionary = [link: "https://open.spotify.com/episode/abc"]
    XCTAssertEqual(MediaPlaybackMetadata.read(episode, source: "com.spotify.client").kind, .podcast)
    XCTAssertEqual(MediaPlaybackMetadata.read(episode, source: "com.example.audio").kind, .unknown)
    XCTAssertEqual(
      MediaPlaybackMetadata.read(
        [link: "https://open.spotify.com/track/abc"], source: "com.spotify.client"
      ).kind, .unknown)
    XCTAssertEqual(
      MediaPlaybackMetadata.read(
        [typeKey: "MRMediaRemoteMediaTypeAudioBook"], source: nil
      ).kind, .audiobook)
    XCTAssertFalse(
      MediaPlaybackMetadata.read(
        ["kMRMediaRemoteNowPlayingInfoDuration": 0], source: "com.example.radio"
      ).isLive)
  }

  func testTimedJumpUsesInterpolatedProgressAndClampsWithoutReplacingTrackActions() throws {
    let sample = Date(timeIntervalSince1970: 20_000)
    for kind: MediaContentKind in [.podcast, .video, .audiobook, .music, .unknown] {
      let session = try XCTUnwrap(
        MediaSession.normalize(
          .init(
            sessionID: "example", sourceBundleIdentifier: nil, title: "Talk", artist: nil,
            duration: 80, progress: 5, progressSampleDate: sample,
            capabilities: ["previous", "playPause", "next", "seek"],
            playbackRate: 2, metadata: .init(kind: kind))))
      let player = presentation(session)
      XCTAssertEqual(player.primaryActions, [.previous, .togglePlayPause, .next])
      XCTAssertEqual(player.hasTimeJumps, kind.usesTimeJumps)
      if kind.usesTimeJumps {
        XCTAssertEqual(player.jump(forward: false, at: sample), .seek(to: 0))
        XCTAssertEqual(player.jump(forward: true, at: sample.addingTimeInterval(2)), .seek(to: 24))
        XCTAssertEqual(player.jump(forward: true, at: sample.addingTimeInterval(31)), .seek(to: 80))
        XCTAssertNil(presentation(session, enabled: false).jump(forward: true, at: sample))
      } else {
        XCTAssertNil(player.jump(forward: true, at: sample))
      }
    }
    XCTAssertEqual(MediaSurfacePresentation.timeLabel(3_661), "1:01:01")
    XCTAssertEqual(MediaSurfacePresentation.timeLabel(.infinity), "0:00")
  }

  func testXPCCommandAllowlistAndNativeTransportOptions() throws {
    var transport = MediaRemoteTransport(capabilities: [.playPause, .seek, .next])
    transport.include(command: 19, options: [ratesKey: [0.75, 1, 1.5]])
    transport.include(command: 17, options: ["kMRMediaRemoteCommandInfoSkipInterval": 30])
    transport.include(command: 12, options: nil)
    transport = transport.resolved(in: [:], metadata: .init())
    func dispatch(_ action: MediaRemoteCommandName, _ value: NSNumber?) -> MediaRemoteDispatch? {
      .init(action: action, value: value, transport: transport, duration: 100)
    }
    let rate = try XCTUnwrap(dispatch(.playbackRate, 1.5))
    XCTAssertEqual(rate.command, 19)
    XCTAssertEqual(rate.options, ["kMRMediaRemoteOptionPlaybackRate": 1.5])
    XCTAssertNil(dispatch(.playbackRate, 2))
    XCTAssertNil(dispatch(.playbackRate, true))
    XCTAssertNil(dispatch(.playbackRate, nil))
    XCTAssertNil(dispatch(.skipForward, 15))
    XCTAssertEqual(dispatch(.skipForward, 30)?.options, ["kMRMediaRemoteOptionSkipInterval": 30])
    XCTAssertEqual(dispatch(.skipBackward, 15)?.command, 12)
    XCTAssertEqual(dispatch(.skipBackward, 15)?.options, [:])
    XCTAssertEqual(dispatch(.seek, 90)?.options, ["kMRMediaRemoteOptionPlaybackPosition": 90])
    XCTAssertNil(dispatch(.seek, true))
    XCTAssertNil(dispatch(.seek, 120))
    XCTAssertNil(dispatch(.seek, -1))
    XCTAssertNil(dispatch(.next, 1))
    XCTAssertNil(dispatch(.previous, nil))
    XCTAssertEqual(dispatch(.next, nil)?.command, 4)
    XCTAssertNil(MediaSurfaceAction.setPlaybackRate(.nan).remoteCommand)
    XCTAssertNil(MediaSurfaceAction.skipForward(by: -5).remoteCommand)
    XCTAssertEqual(MediaSurfaceAction.skipBackward(by: 15).remoteCommand?.name, .skipBackward)
    XCTAssertEqual(MediaSurfaceAction.setPlaybackRate(1.5).remoteCommand?.value, 1.5)
  }

  @MainActor
  func testCommandCoordinatorRestrictsRateAndIntervalsToLatestSnapshot() async throws {
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "active", sourceBundleIdentifier: nil, title: "File", artist: nil,
          duration: 120, progress: 80,
          capabilities: ["playPause", "playbackRate", "skipForward", "seek"],
          playbackRates: [1, 1.25], skipForwardInterval: 30)))
    let sender = PlaybackCommandRecorder()
    let coordinator = MediaCommandCoordinator(sender: sender)
    coordinator.updateContext(
      snapshot: .init(
        session: session, playbackState: .playing, subscriptionEpoch: 1,
        capabilityRevision: 1, contentRevision: 1), isMediaActive: true)
    for action: MediaSurfaceAction in [
      .setPlaybackRate(1.5), .setPlaybackRate(.infinity), .skipForward(by: 15),
      .skipBackward(by: 15), .seek(to: 200),
    ] {
      let accepted = await coordinator.perform(action)
      XCTAssertFalse(accepted)
    }
    let allowed: [MediaSurfaceAction] = [
      .setPlaybackRate(1.25), .skipForward(by: 30), .seek(to: 100),
    ]
    for action in allowed {
      let accepted = await coordinator.perform(action)
      XCTAssertTrue(accepted)
      XCTAssertNil(coordinator.pendingAction)
    }
    coordinator.cancel()
    let accepted = await coordinator.perform(.setPlaybackRate(1))
    XCTAssertFalse(accepted)
    let commands = await sender.commands
    XCTAssertEqual(commands, allowed)
  }

  func testMarqueeHonorsReducedMotionAndHoldsBothEnds() {
    func plan(width: CGFloat = 152, enabled: Bool = true, reduced: Bool = false)
      -> MediaLabelScrollPlan
    {
      .init(textWidth: width, availableWidth: 100, enabled: enabled, reduceMotion: reduced)
    }
    XCTAssertEqual(plan(width: 80).distance, 0)
    XCTAssertEqual(plan(enabled: false).distance, 0)
    XCTAssertEqual(plan(reduced: true).distance, 0)
    XCTAssertEqual(plan().offset(at: 1), 0)
    XCTAssertEqual(plan().offset(at: 2.4), 26, accuracy: 0.01)
    XCTAssertEqual(plan().offset(at: 4), 52, accuracy: 0.01)
    XCTAssertEqual(plan().offset(at: 6.8), 0, accuracy: 0.01)
  }

  private func presentation(_ session: MediaSession, enabled: Bool = true)
    -> MediaSurfacePresentation
  {
    MediaSurfacePresentation(
      payload: .init(
        sessionID: session.sessionID, contentRevision: 1, isExpanded: true,
        areControlsEnabled: enabled, session: session, playbackState: .playing))
  }
}

private actor PlaybackCommandRecorder: MediaCommandSending {
  private(set) var commands: [MediaSurfaceAction] = []
  func send(
    _ action: MediaSurfaceAction, to target: MediaCommandTarget
  ) -> MediaCommandDispatchResult {
    commands.append(action)
    return .accepted
  }
}

@MainActor
final class MediaPlaybackRenderingTests: XCTestCase {
  func testCompactMediaCentersVisibleContentInsideTheNotchShoulders() throws {
    let cover = ImageRenderer(content: Color.red.frame(width: 64, height: 64))
    let png = try XCTUnwrap(
      NSBitmapImageRep(cgImage: XCTUnwrap(cover.cgImage)).representation(
        using: .png, properties: [:]))
    let track = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "compact", sourceBundleIdentifier: "dev.keep3.example",
          title: "Sample", artist: "Example", artworkData: png, artworkMIMEType: "image/png",
          duration: 140, progress: 32,
          capabilities: ["playPause"])))
    let player = MediaSurfaceView(
      payload: .init(
        sessionID: track.sessionID, contentRevision: 1, isExpanded: false,
        areControlsEnabled: true, session: track, playbackState: .paused),
      presentationStyle: .notchAttached(notchSize: .init(width: 185, height: 32)),
      surfaceSize: .init(width: 273, height: 32), onAction: { _ in }, onActivateSurface: {},
      onRequestKeyboardNavigation: {}, onSurfaceNavigation: { _ in })
    let renderer = ImageRenderer(content: player.environment(\.displayScale, 2))
    renderer.scale = 2
    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    XCTAssertEqual(bitmap.pixelsWide, 546)
    XCTAssertEqual(bitmap.pixelsHigh, 64)
    func visibleBounds(_ columns: Range<Int>) -> CGRect {
      var bounds = CGRect.null
      for y in 0..<64 {
        for x in columns {
          guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
            pixel.alphaComponent > 0.5,
            max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.2
          else { continue }
          bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
      }
      return bounds
    }
    // At 2x the visible left wing spans x=16...88. A square cover leaves
    // 16 pixels on either side, with a one-pixel lift above the centerline.
    XCTAssertEqual(visibleBounds(0..<88), CGRect(x: 32, y: 11, width: 40, height: 40))
    let bars = visibleBounds(458..<546)
    XCTAssertEqual(bars.midX, 494, accuracy: 0.5)
    XCTAssertEqual(bars.midY, 31, accuracy: 0.5)
  }

  func testFavoriteAndRepeatButtonsReflectOnlyTheReportedState() throws {
    let style = TopSurfacePresentationStyle.notchAttached(notchSize: .init(width: 185, height: 32))
    func card(_ action: MediaSecondaryAction, active: Bool) throws -> MediaSurfacePayload {
      let session = try XCTUnwrap(
        MediaSession.normalize(
          .init(
            sessionID: "synthetic:42", sourceBundleIdentifier: "dev.keep3.example",
            title: "夏夜晚风", artist: "海边的收音机", duration: 250, progress: 62,
            capabilities: ["previous", "playPause", "next", "favorite", "repeatOne"],
            metadata: .init(kind: .music, isFavorite: active, repeatMode: active ? .one : .off))))
      return .init(
        sessionID: session.sessionID, contentRevision: 1, isExpanded: true,
        areControlsEnabled: true, session: session, playbackState: .playing,
        appearance: .init(
          artworkTreatment: .gradient, showsWaveform: true, usesSoftArtworkTransition: false,
          showsMediaTitleExtras: false, secondaryAction: action, backgroundOpacity: 1))
    }
    let off = try card(.repeatOne, active: false)
    let on = try card(.repeatOne, active: true)
    let liked = try card(.favorite, active: true)
    let unliked = try card(.favorite, active: false)
    let content = VStack(spacing: 16) {
      HStack(spacing: 16) {
        sample(unliked, style: style)
        sample(liked, style: style)
      }
      HStack(spacing: 16) {
        sample(off, style: style)
        sample(on, style: style)
      }
    }
    .environment(\.displayScale, 2)
    .padding(18).background(Color.gray)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    XCTAssertEqual(image.width, 1_480)
    let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
    attachment.name = "Media-Item-Controls"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testSupportedControlsAndLimitedLiveSessionRenderAtNativeSurfaceWidths() throws {
    let podcast = try payload(
      title: "城市声景漫游 · 海风与小岛的夏夜录音笔记", kind: .podcast,
      badges: [.explicit], choices: true)
    let song = try payload(
      title: "Slow season", kind: .music, badges: [.lossless], choices: false)
    let video = try payload(
      title: "电影配乐现场", kind: .video, badges: [.dolbyAtmos], choices: true)
    let live = try payload(
      title: "剧场直播", kind: .video, badges: [], choices: false, live: true)
    let style = TopSurfacePresentationStyle.notchAttached(notchSize: .init(width: 185, height: 32))
    let calendar = CalendarSurfacePayload(state: .loading, level: .expanded, revision: 1)
    let content = VStack(spacing: 18) {
      HStack(alignment: .top, spacing: 16) {
        sample(podcast, style: style)
        sample(song, style: style)
      }
      HStack(alignment: .top, spacing: 16) {
        sample(video, style: style)
        sample(live, style: style)
      }
      IslandPairView(
        media: podcast, calendar: calendar, style: style,
        size: .init(width: 428, height: 196), actions: .init())
    }
    .environment(\.islandOptions, .init(canPair: true))
    .environment(\.displayScale, 2)
    .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
    .padding(18).background(Color.gray.opacity(0.8))
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    XCTAssertEqual(image.width, 1_480)
    XCTAssertGreaterThan(image.height, 1_000)
    let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
    attachment.name = "Media-Playback"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func payload(
    title: String, kind: MediaContentKind, badges: Set<MediaFormatBadge>, choices: Bool,
    live: Bool = false
  ) throws -> MediaSurfacePayload {
    var capabilities = ["playPause"]
    if !live { capabilities += ["next", "previous", "seek"] }
    if choices { capabilities += ["playbackRate", "skipForward", "skipBackward"] }
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "test", sourceBundleIdentifier: nil, title: title,
          artist: "夜航广播 · 海边的收音机与远处的灯火",
          duration: choices ? 8_500 : 220, progress: choices ? 4_801 : 110,
          capabilities: capabilities, playbackRate: choices ? 1.25 : 1,
          playbackRates: choices ? [1, 1.25, 1.5] : [],
          skipForwardInterval: choices ? 30 : nil, skipBackwardInterval: choices ? 15 : nil,
          metadata: .init(kind: kind, isLive: live, badges: badges))))
    return .init(
      sessionID: "test", contentRevision: 1, isExpanded: true, areControlsEnabled: true,
      session: session, playbackState: .playing)
  }

  private func sample(_ payload: MediaSurfacePayload, style: TopSurfacePresentationStyle)
    -> some View
  {
    let height = MediaExpandedLayoutMetrics(surfaceWidth: 344).expandedHeight(
      player: .init(payload: payload), camera: 32)
    return MediaSurfaceView(
      payload: payload, presentationStyle: style, surfaceSize: .init(width: 344, height: height),
      onAction: { _ in }, onActivateSurface: {}, onRequestKeyboardNavigation: {},
      onSurfaceNavigation: { _ in }
    )
    .frame(width: 344, height: height)
  }
}

/// Exercise Foundation's real XPC coding path using a local, synthetic player.
/// No live service, workspace enumeration or system transport is involved.
final class MediaPlaybackWireTests: XCTestCase {
  func testPinnedPlayerSnapshotAndCommandsTravelOverXPC() async throws {
    let listener = NSXPCListener.anonymous()
    let service = LocalMediaPlayer()
    listener.delegate = service
    listener.resume()
    let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    let received = expectation(description: "Playback choices arrived")
    let client = LocalMediaReceiver(received: received)
    connection.remoteObjectInterface = MediaRemoteXPCInterface.service()
    connection.exportedInterface = MediaRemoteXPCInterface.client()
    connection.exportedObject = client
    connection.resume()
    defer {
      connection.invalidate()
      service.shutdown()
      listener.invalidate()
    }
    let remote = try XCTUnwrap(
      connection.remoteObjectProxyWithErrorHandler { error in
        XCTFail("Unexpected XPC error: \(error)")
      } as? MediaRemoteServiceProtocol)
    let started = expectation(description: "Source routed")
    remote.startMonitoring(
      runningApplications: [], frontmostBundleIdentifier: nil,
      source: MediaPlaybackSource.music.rawValue
    ) { result in
      XCTAssertTrue(result)
      started.fulfill()
    }
    let startup = await XCTWaiter.fulfillment(of: [started, received], timeout: 3)
    XCTAssertEqual(startup, .completed)
    let snapshot = try XCTUnwrap(client.snapshot)
    XCTAssertEqual(snapshot.session.playbackRates, [1, 1.25, 1.5])
    XCTAssertEqual(snapshot.session.metadata.badges, [.lossless, .explicit])
    XCTAssertEqual(snapshot.session.metadata.isFavorite, false)
    XCTAssertEqual(snapshot.session.metadata.repeatMode, .all)
    XCTAssertTrue(snapshot.session.capabilities.isSuperset(of: [.favorite, .repeatOne]))
    XCTAssertEqual(
      snapshot.session.sourceBundleIdentifier, MediaPlaybackSource.music.bundleIdentifier)
    let targeted = expectation(description: "Addressed command delivered over XPC")
    targeted.expectedFulfillmentCount = 2
    let validCommand = MediaPlayerCommand(
      ownerID: "com.apple.QuickTimePlayerX:88", player: snapshot.session, action: .play)
    let encoded = try PropertyListEncoder().encode(validCommand)
    for value in [encoded, Data()] {
      remote.sendPlayerCommand(value) { result in
        XCTAssertEqual(result, value.isEmpty ? "rejected" : "accepted")
        targeted.fulfill()
      }
    }
    let routed = await XCTWaiter.fulfillment(of: [targeted], timeout: 3)
    XCTAssertEqual(routed, .completed)
    let sent = expectation(description: "Acknowledged valid and rejected unsupported commands")
    sent.expectedFulfillmentCount = 9
    for (rate, revision) in [
      (1.25, snapshot.contentRevision), (2.0, snapshot.contentRevision),
      (1.25, 0),
    ] {
      let command = try XCTUnwrap(MediaSurfaceAction.setPlaybackRate(rate).remoteCommand)
      remote.sendCommand(
        command.name.rawValue, sessionID: snapshot.session.sessionID,
        capabilityRevision: NSNumber(value: snapshot.capabilityRevision),
        contentRevision: NSNumber(value: revision), requiresClient: true, value: command.value
      ) { accepted in
        XCTAssertEqual(accepted, rate == 1.25 && revision == snapshot.contentRevision)
        sent.fulfill()
      }
    }
    for action: MediaSurfaceAction in [.favorite, .repeatOne] {
      let command = try XCTUnwrap(action.remoteCommand)
      for (locked, revision) in [
        (false, snapshot.contentRevision), (true, snapshot.contentRevision),
        (false, 0),
      ] {
        remote.sendCommand(
          command.name.rawValue, sessionID: snapshot.session.sessionID,
          capabilityRevision: NSNumber(value: snapshot.capabilityRevision),
          contentRevision: NSNumber(value: revision), requiresClient: locked, value: command.value
        ) { accepted in
          XCTAssertEqual(accepted, !locked && revision == snapshot.contentRevision)
          sent.fulfill()
        }
      }
    }
    let acknowledged = await XCTWaiter.fulfillment(of: [sent], timeout: 3)
    XCTAssertEqual(acknowledged, .completed)
  }
}

private final class LocalMediaReceiver: NSObject, MediaRemoteClientProtocol, @unchecked Sendable {
  let received: XCTestExpectation
  private let lock = NSLock()
  private var value: MediaAdapterSnapshot?
  var snapshot: MediaAdapterSnapshot? { lock.withLock { value } }

  init(received: XCTestExpectation) { self.received = received }

  func mediaRemoteDidUpdate(_ propertyList: NSDictionary) {
    lock.withLock { value = MediaAdapterSnapshot(propertyList: propertyList) }
    received.fulfill()
  }
}

private final class LocalMediaPlayer: NSObject, NSXPCListenerDelegate, MediaRemoteServiceProtocol,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var connection: NSXPCConnection?
  private var encoder = MediaRemoteSnapshotEncoder()
  private var itemInfo: NSDictionary {
    [
      "kMRMediaRemoteNowPlayingInfoTitle": "Example",
      "kMRMediaRemoteNowPlayingInfoContentItemIdentifier": "fixture-1",
    ]
  }
  private let transport: MediaRemoteTransport = {
    var transport = MediaRemoteTransport(capabilities: [.playPause])
    transport.include(command: 21, options: ["kMRMediaRemoteCommandInfoIsActiveKey": false])
    transport.include(command: 25, options: ["kMRMediaRemoteCommandInfoRepeatMode": 3])
    transport.include(
      command: 19,
      options: [
        "kMRMediaRemoteCommandInfoSupportedPlaybackRates": [1, 1.25, 1.5]
      ])
    return transport
  }()

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection incoming: NSXPCConnection)
    -> Bool
  {
    incoming.exportedInterface = MediaRemoteXPCInterface.service()
    incoming.exportedObject = self
    incoming.remoteObjectInterface = MediaRemoteXPCInterface.client()
    lock.withLock { connection = incoming }
    incoming.resume()
    return true
  }

  func shutdown() {
    let previous = lock.withLock {
      defer { connection = nil }
      return connection
    }
    previous?.invalidate()
  }

  func startMonitoring(
    runningApplications: NSArray, frontmostBundleIdentifier: String?, source: String,
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    guard let id = MediaPlaybackSource(rawValue: source)?.bundleIdentifier,
      let client = lock.withLock({ connection })?.remoteObjectProxy as? MediaRemoteClientProtocol,
      let snapshot = lock.withLock({
        encoder.snapshot(
          information: itemInfo,
          playbackState: .playing,
          application: .init(
            processIdentifier: 99, bundleIdentifier: id, applicationName: "Player"),
          transport: transport,
          details: .init(
            identifier: nil, title: "Example", artist: nil, album: nil,
            isLive: false, isExplicit: true, activeFormat: ["tier": 2]))
      })
    else {
      reply(false)
      return
    }
    client.mediaRemoteDidUpdate(snapshot)
    reply(true)
  }

  func sendPlayerCommand(_ request: Data, reply: @escaping @Sendable (String) -> Void) {
    guard let command = try? PropertyListDecoder().decode(MediaPlayerCommand.self, from: request),
      command.action == .play, command.ownerID != command.sessionID
    else { return reply(MediaPlayerCommand.Result.rejected.rawValue) }
    reply(MediaPlayerCommand.Result.accepted.rawValue)
  }

  func sendCommand(
    _ action: String, sessionID: String, capabilityRevision: NSNumber,
    contentRevision: NSNumber, requiresClient: Bool, value: NSNumber?,
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    if let name = MediaRemoteCommandName(rawValue: action), name.isItemAction {
      let target = MediaCommandTarget(
        sessionID: sessionID, capabilityRevision: capabilityRevision.uint64Value,
        contentRevision: contentRevision.uint64Value, requiresClient: requiresClient)
      let item = lock.withLock {
        encoder.itemDispatch(
          action: name, value: value, target: target, bundleID: "com.apple.Music", pid: 99,
          information: itemInfo, liveTransport: transport)
      }
      let valid = name == .favorite ? item?.undoLike == false : item?.selectedRepeatMode == .one
      reply(valid && item?.contentItemIdentifier == "fixture-1")
      return
    }
    let command = MediaRemoteCommandName(rawValue: action).flatMap {
      MediaRemoteDispatch(action: $0, value: value, transport: transport, duration: nil)
    }
    reply(
      sessionID == "com.apple.Music:99" && capabilityRevision == 1
        && contentRevision == 1 && requiresClient && command?.command == 19)
  }

  func compatibilityReport(reply: @escaping @Sendable (NSDictionary) -> Void) {
    reply(MediaCompatibilityReport.unavailable.propertyList)
  }
  func updateWorkspaceContext(runningApplications: NSArray, frontmostBundleIdentifier: String?) {}
  func otherPlayers(for sessionID: String, reply: @escaping @Sendable (NSArray?) -> Void) {
    reply([])
  }
  func stopMonitoring() {}
}

final class MediaItemCommandTests: XCTestCase {
  private let application = MediaRemoteRunningApplication(
    processIdentifier: 42, bundleIdentifier: "org.example.player", applicationName: "Audio")
  private let title = "kMRMediaRemoteNowPlayingInfoTitle"
  private let identifier = "kMRMediaRemoteNowPlayingInfoContentItemIdentifier"
  private let liked = "kMRMediaRemoteNowPlayingInfoIsLiked"
  private let active = "kMRMediaRemoteCommandInfoIsActiveKey"
  private let currentMode = "kMRMediaRemoteCommandInfoRepeatMode"
  private let modes = "kMRMediaRemoteCommandInfoSupportedRepeatModes"

  private func player(likes: Bool, mode: MediaRepeatMode) -> MediaRemoteTransport {
    var controls = MediaRemoteTransport(capabilities: [.playPause, .previous, .next])
    controls.include(command: 21, options: [active: likes])
    controls.include(command: 25, options: [currentMode: mode.rawValue, modes: [1, 2, 3]])
    return controls
  }

  private func target(_ snapshot: MediaAdapterSnapshot, isLocked: Bool = false)
    -> MediaCommandTarget
  {
    MediaCommandTarget(
      sessionID: snapshot.session.sessionID, capabilityRevision: snapshot.capabilityRevision,
      contentRevision: snapshot.contentRevision, requiresClient: isLocked)
  }

  private func snapshot(
    _ encoder: inout MediaRemoteSnapshotEncoder, _ transport: MediaRemoteTransport,
    _ info: NSDictionary
  ) throws -> MediaAdapterSnapshot {
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: info, playbackState: .playing, application: application, transport: transport))
    XCTAssertNil(wire[identifier])
    return try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire))
  }

  func testLikeAndUndoUseOneCommandAndBindOnlyTheCurrentItem() throws {
    let info: NSDictionary = [title: "Example", identifier: "item-1"]
    var encoder = MediaRemoteSnapshotEncoder()
    for likes in [false, true] {
      let controls = player(likes: likes, mode: .all)
      let current = try snapshot(&encoder, controls, info)
      XCTAssertEqual(current.session.metadata.isFavorite, likes)
      XCTAssertEqual(current.session.metadata.repeatMode, .all)
      XCTAssertTrue(current.session.capabilities.isSuperset(of: [.favorite, .repeatOne]))
      let command = try XCTUnwrap(MediaSurfaceAction.favorite.remoteCommand)
      let dispatch = try XCTUnwrap(
        encoder.itemDispatch(
          action: command.name, value: command.value, target: target(current),
          bundleID: application.bundleIdentifier, pid: 42, information: info,
          liveTransport: controls))
      XCTAssertEqual(dispatch.command, 21)
      XCTAssertEqual(dispatch.nativeOptions?["kMRMediaRemoteOptionIsNegative"] as? Bool, likes)
      XCTAssertEqual(
        dispatch.nativeOptions?["kMRMediaRemoteOptionContentItemID"] as? String, "item-1")
      let view = MediaSurfacePresentation(
        payload: .init(
          sessionID: current.session.sessionID, contentRevision: current.contentRevision,
          isExpanded: true, areControlsEnabled: true, session: current.session))
      XCTAssertEqual(view.isActive(.favorite), likes)
      XCTAssertEqual(view.favoriteLabel, likes ? "取消喜欢" : "喜欢")
    }
  }

  func testDirectRepeatOneTogglesWithoutSteppingThroughAllTracks() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [title: "Example", identifier: "item-1"]
    for (start, expected): (MediaRepeatMode, UInt64) in [(.off, 2), (.one, 1), (.all, 2)] {
      let controls = player(likes: false, mode: start)
      let current = try snapshot(&encoder, controls, info)
      let command = try XCTUnwrap(MediaSurfaceAction.repeatOne.remoteCommand)
      let dispatch = try XCTUnwrap(
        encoder.itemDispatch(
          action: command.name, value: command.value, target: target(current),
          bundleID: application.bundleIdentifier, pid: 42, information: info,
          liveTransport: controls))
      XCTAssertEqual(dispatch.command, 25)
      XCTAssertEqual(
        (dispatch.nativeOptions?["kMRMediaRemoteOptionRepeatMode"] as? NSNumber)?.exactUInt64,
        expected)
      XCTAssertNil(dispatch.nativeOptions?["kMRMediaRemoteOptionIsNegative"])
      let view = MediaSurfacePresentation(
        payload: .init(
          sessionID: current.session.sessionID, contentRevision: current.contentRevision,
          isExpanded: true, areControlsEnabled: true, session: current.session))
      XCTAssertEqual(view.isActive(.repeatOne), start == .one)
      XCTAssertEqual(view.repeatOneLabel, start == .one ? "关闭单曲循环" : "开启单曲循环")
    }
    var cycleOnly = MediaRemoteTransport()
    cycleOnly.include(command: 7, options: nil)
    let session = try snapshot(&encoder, cycleOnly, info).session
    XCTAssertTrue(session.capabilities.contains(.repeatMode))
    XCTAssertFalse(session.capabilities.contains(.repeatOne))
  }

  func testUnknownContradictoryOrDisabledControlsAreNeverAdvertised() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [title: "A", identifier: "a"]
    for invalid: Any in [true, 0, 4, "1", 1.1, -1] {
      var controls = MediaRemoteTransport()
      controls.include(command: 25, options: [currentMode: invalid])
      let session = try snapshot(&encoder, controls, info).session
      XCTAssertFalse(session.capabilities.contains(.repeatOne))
    }
    for unsupported: Any in [[1, 3], [2, 3], [true, 2], [], "1,2"] {
      var controls = MediaRemoteTransport()
      controls.include(command: 25, options: [currentMode: 1, modes: unsupported])
      let session = try snapshot(&encoder, controls, info).session
      XCTAssertFalse(session.capabilities.contains(.repeatOne))
    }
    for invalid: Any in [2, -1, 0.5, "true"] {
      var controls = MediaRemoteTransport()
      controls.include(command: 21, options: [active: invalid])
      XCTAssertFalse(
        try snapshot(&encoder, controls, info).session.capabilities.contains(.favorite))
    }
    var controls = player(likes: true, mode: .off)
    let stale: NSDictionary = [
      title: "A", identifier: "a", liked: false,
      "kMRMediaRemoteNowPlayingInfoRepeatMode": 2,
    ]
    XCTAssertTrue(
      try snapshot(&encoder, controls, stale).session.capabilities
        .isDisjoint(with: [.favorite, .repeatOne]))
    controls.noteDisabled(21)
    controls.noteDisabled(25)
    XCTAssertTrue(
      try snapshot(&encoder, controls, info).session.capabilities
        .isDisjoint(with: [.favorite, .repeatOne]))
    let legacy: NSDictionary = [
      title: "A", identifier: "a", liked: true,
      "kMRMediaRemoteNowPlayingInfoSupportsIsLiked": true,
      "kMRMediaRemoteNowPlayingInfoRepeatMode": 1,
    ]
    XCTAssertTrue(try snapshot(&encoder, .init(), legacy).session.capabilities.isEmpty)
    var enabled = MediaRemoteTransport()
    enabled.include(command: 21, options: nil)
    enabled.include(command: 25, options: nil)
    XCTAssertTrue(try snapshot(&encoder, enabled, info).session.capabilities.isEmpty)
    XCTAssertTrue(
      try snapshot(&encoder, enabled, legacy).session.capabilities
        .isSuperset(of: [.favorite, .repeatOne]))
  }

  func testStaleIdentityProcessAndStateFailClosedBeforeDispatch() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let controls = player(likes: false, mode: .off)
    let original: NSDictionary = [title: "Same title", identifier: "item-a"]
    let current = try snapshot(&encoder, controls, original)
    let changed: NSDictionary = [title: "Same title", identifier: "item-b"]
    let newer = player(likes: true, mode: .one)
    for action: MediaRemoteCommandName in [.favorite, .repeatOne] {
      func permitted(
        info: NSDictionary? = nil, client: String? = "org.example.player", pid: Int32? = 42,
        live: MediaRemoteTransport? = nil, locked: Bool = false, value: NSNumber? = nil
      ) -> Bool {
        encoder.itemDispatch(
          action: action, value: value, target: target(current, isLocked: locked),
          bundleID: client, pid: pid, information: info ?? original, liveTransport: live ?? controls
        ) != nil
      }
      XCTAssertTrue(permitted())
      XCTAssertFalse(permitted(info: changed))
      XCTAssertFalse(permitted(client: nil))
      XCTAssertFalse(permitted(client: "org.example.other"))
      XCTAssertFalse(permitted(pid: nil))
      XCTAssertFalse(permitted(pid: 43))
      XCTAssertFalse(permitted(live: newer))
      XCTAssertFalse(permitted(live: .init()))
      XCTAssertFalse(permitted(locked: true))
      XCTAssertFalse(permitted(value: 1))
    }
    let newState = try snapshot(&encoder, newer, original)
    XCTAssertGreaterThan(newState.capabilityRevision, current.capabilityRevision)
    XCTAssertEqual(newState.contentRevision, current.contentRevision)
    XCTAssertFalse(
      encoder.accepts(target(current), source: .automatic, applications: [application]))
    let newTrack = try snapshot(&encoder, controls, changed)
    XCTAssertEqual(newTrack.capabilityRevision, newState.capabilityRevision)
    XCTAssertGreaterThan(newTrack.contentRevision, newState.contentRevision)
  }

  func testMalformedWireStatusDoesNotDisplayAnUnusableButton() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [title: "Track", identifier: "1"]
    let raw = try XCTUnwrap(
      encoder.snapshot(
        information: info, playbackState: .playing, application: application,
        transport: player(likes: false, mode: .one)))
    for invalid: Any in [
      "yes", NSNumber(value: Double.infinity), NSNumber(value: Double.nan), -1, 6,
    ] {
      let wire = NSMutableDictionary(dictionary: raw)
      wire["isFavorite"] = invalid
      wire["repeatMode"] = invalid
      let state = try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire)).session
      XCTAssertTrue(state.capabilities.isDisjoint(with: [.favorite, .repeatOne]))
      XCTAssertTrue(state.capabilities.contains(.playPause))
    }
    let missing = NSMutableDictionary(dictionary: raw)
    missing.removeObject(forKey: "sourceBundleIdentifier")
    let available = try XCTUnwrap(MediaAdapterSnapshot(propertyList: missing)).session.capabilities
    XCTAssertTrue(available.isDisjoint(with: [.favorite, .repeatOne]))
  }

  func testUniqueTrackNumberIsRecheckedButNeverPassedAsAContentItemID() throws {
    let unique = "kMRMediaRemoteNowPlayingInfoUniqueIdentifier"
    let controls = player(likes: false, mode: .all)
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [title: "Song", unique: 24, identifier: "0"]
    let current = try snapshot(&encoder, controls, info)
    let command = try XCTUnwrap(
      encoder.itemDispatch(
        action: .favorite, value: nil, target: target(current),
        bundleID: application.bundleIdentifier,
        pid: 42, information: info, liveTransport: controls))
    XCTAssertNil(command.nativeOptions?["kMRMediaRemoteOptionContentItemID"])
    XCTAssertNil(
      encoder.itemDispatch(
        action: .favorite, value: nil, target: target(current),
        bundleID: application.bundleIdentifier,
        pid: 42, information: [title: "Song", unique: 25, identifier: "0"], liveTransport: controls)
    )
  }

  func testEmptyGlobalNonIdentifiableAdAndLiveSessionsHideBothActions() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let controls = player(likes: true, mode: .one)
    for info: NSDictionary in [
      [:], [title: "Only a name"], [title: "Track", identifier: "0"],
      [title: "Daily", identifier: "1", "kMRMediaRemoteNowPlayingInfoIsAlwaysLive": true],
      [title: "Ad", identifier: "1", "kMRMediaRemoteNowPlayingInfoIsAdvertisement": true],
    ] {
      let session = try snapshot(&encoder, controls, info).session
      XCTAssertTrue(session.capabilities.isDisjoint(with: [.favorite, .repeatOne]))
      XCTAssertNil(session.metadata.isFavorite)
      XCTAssertNil(session.metadata.repeatMode)
    }
    let global = try XCTUnwrap(
      encoder.snapshot(
        information: [title: "Track", identifier: "recorded"], playbackState: .playing,
        application: nil, transport: controls))
    let decoded = try XCTUnwrap(MediaAdapterSnapshot(propertyList: global))
    XCTAssertTrue(decoded.session.capabilities.isDisjoint(with: [.favorite, .repeatOne]))
  }

  @MainActor
  func testDesktopControlsReachSenderWhileLockTransportRemainsRestricted() async throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let item = try snapshot(
      &encoder, player(likes: false, mode: .off),
      [title: "Track", identifier: "stable"])
    let sender = PlaybackCommandRecorder()
    let current = MediaSessionSnapshot(
      session: item.session, playbackState: .playing, subscriptionEpoch: 1,
      capabilityRevision: item.capabilityRevision, contentRevision: item.contentRevision)
    for locked in [true, false] {
      let coordinator = MediaCommandCoordinator(sender: sender, requiresClient: locked)
      coordinator.updateContext(snapshot: current, isMediaActive: true)
      for action: MediaSurfaceAction in [.favorite, .repeatOne] {
        let accepted = await coordinator.perform(action)
        XCTAssertEqual(accepted, !locked)
        XCTAssertNil(coordinator.pendingAction)
      }
    }
    let recorded = await sender.commands
    XCTAssertEqual(recorded, [.favorite, .repeatOne])
    XCTAssertEqual(current.session.metadata.isFavorite, false)
    XCTAssertEqual(current.session.metadata.repeatMode, .off)
  }
}
