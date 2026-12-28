import XCTest

@testable import Keep3

final class MediaRemoteSnapshotEncoderTests: XCTestCase {
  private let player = MediaRemoteRunningApplication(
    processIdentifier: 42, bundleIdentifier: "dev.keep3.player", applicationName: "Player"
  )
  private let artwork = Data([1, 2, 3])
  private let titleKey = "kMRMediaRemoteNowPlayingInfoTitle"
  private let artworkKey = "kMRMediaRemoteNowPlayingInfoArtworkData"
  private let mimeKey = "kMRMediaRemoteNowPlayingInfoArtworkMIMEType"
  private let progressKey = "kMRMediaRemoteNowPlayingInfoElapsedTime"
  private let identifierKey = "kMRMediaRemoteNowPlayingInfoUniqueIdentifier"

  func testRepeatedClicksCoalesceUntilARealStateChangeRejectionOrDeadline() {
    var encoder = MediaRemoteSnapshotEncoder()
    let clock = ContinuousClock.now
    func show(_ title: String, _ state: MediaPlaybackState) {
      _ = encoder.snapshot(
        information: [titleKey: title], playbackState: state,
        application: player, capabilities: [.playPause])
    }
    show("One", .paused)
    XCTAssertTrue(encoder.reserveToggle(at: clock))
    show("One", .paused)
    XCTAssertFalse(encoder.reserveToggle(at: clock + .milliseconds(40)))
    show("One", .playing)
    let pauseAt = clock + .milliseconds(55)
    XCTAssertTrue(encoder.reserveToggle(at: pauseAt))
    encoder.rejectToggle(sentAt: clock)
    XCTAssertFalse(encoder.reserveToggle(at: clock + .milliseconds(60)))
    encoder.rejectToggle(sentAt: pauseAt)
    XCTAssertTrue(encoder.reserveToggle(at: clock + .milliseconds(65)))
    XCTAssertTrue(encoder.reserveToggle(at: clock + .milliseconds(465)))
    show("Two", .playing)
    XCTAssertTrue(encoder.reserveToggle(at: clock + .milliseconds(470)))
    _ = encoder.unavailable()
    show("Two", .playing)
    XCTAssertTrue(encoder.reserveToggle(at: clock + .milliseconds(476)))
  }

  func testRuntimeIdentityNeverErasesAnUnverifiableConcreteClient() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [titleKey: "First", identifierKey: "a"]
    let current = try snapshot(&encoder, info)
    func target(_ locked: Bool) -> MediaCommandTarget {
      .init(
        sessionID: current.session.sessionID, capabilityRevision: current.capabilityRevision,
        contentRevision: current.contentRevision, requiresClient: locked)
    }
    let client = NSObject()
    func active(_ name: String?, _ pid: Int32?) -> MediaRemotePlayerIdentity {
      .active(
        pid: 42, client: client, bundleIdentifier: { _ in name }, processIdentifier: { _ in pid })
    }
    for source in [
      active(player.bundleIdentifier, nil), active(nil, nil), active(nil, 42),
      active(player.bundleIdentifier, 0), active(player.bundleIdentifier, 55),
      active("dev.another.player", nil), active("dev.another.player", 42),
    ] {
      XCTAssertFalse(source.systemOnly)
      XCTAssertNil(source.application(in: [player]))
      XCTAssertFalse(source.matches(nil))
      for locked in [false, true] {
        XCTAssertNil(
          encoder.route(
            for: target(locked), player: source, information: info, useSystemSeek: false))
      }
    }
    let empty = MediaRemotePlayerIdentity.active(
      pid: 42, client: nil,
      bundleIdentifier: { _ in
        XCTFail("Absent client must not be read")
        return nil
      },
      processIdentifier: { _ in
        XCTFail("Absent client must not be read")
        return nil
      })
    XCTAssertTrue(empty.systemOnly)
    XCTAssertEqual(empty.application(in: [player]), player)
    XCTAssertEqual(
      encoder.route(for: target(false), player: empty, information: info, useSystemSeek: false),
      .system)
    XCTAssertNil(
      encoder.route(for: target(true), player: empty, information: info, useSystemSeek: false))
    let verified = active(player.bundleIdentifier, 42)
    XCTAssertEqual(verified.application(in: [player]), player)
    XCTAssertEqual(
      encoder.route(for: target(true), player: verified, information: info, useSystemSeek: false),
      .client)
    let next: NSDictionary = [titleKey: "Next", identifierKey: "b"]
    let nextSnapshot = try snapshot(&encoder, next)
    XCTAssertEqual(nextSnapshot.session.sessionID, current.session.sessionID)
    XCTAssertNil(
      encoder.route(for: target(true), player: verified, information: next, useSystemSeek: false))
    let updated = MediaCommandTarget(
      sessionID: nextSnapshot.session.sessionID,
      capabilityRevision: nextSnapshot.capabilityRevision,
      contentRevision: nextSnapshot.contentRevision, requiresClient: true)
    XCTAssertEqual(
      encoder.route(for: updated, player: verified, information: next, useSystemSeek: false),
      .client)
  }

  func testRegisteredPlayerUsesTheExactProcessWhenTwoInstancesAreRunning() throws {
    let other = MediaRemoteRunningApplication(
      processIdentifier: 55, bundleIdentifier: player.bundleIdentifier, applicationName: "Second")
    let active = MediaRemotePlayerIdentity.registered(bundleID: player.bundleIdentifier, pid: 55)
    let application = try XCTUnwrap(active.application(in: [player, other]))
    XCTAssertEqual(application, other)
    var encoder = MediaRemoteSnapshotEncoder()
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: [titleKey: "Audio"], playbackState: .playing, application: application,
        capabilities: [.playPause]))
    XCTAssertEqual(wire["sessionID"] as? String, "dev.keep3.player:55")
    XCTAssertNil(active.application(in: [player]))
  }

  func testRestartOrMissingClientPIDCannotReuseLockedProcessEvenWithTheSameTrack() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [titleKey: "Same", identifierKey: "42"]
    let beforeLock = try snapshot(&encoder, info)
    let locked = MediaCommandTarget(
      sessionID: beforeLock.session.sessionID, capabilityRevision: beforeLock.capabilityRevision,
      contentRevision: beforeLock.contentRevision, requiresClient: true)
    let desktop = MediaCommandTarget(
      sessionID: locked.sessionID, capabilityRevision: locked.capabilityRevision,
      contentRevision: locked.contentRevision, requiresClient: false)
    let originalWorkspace = [player]
    XCTAssertTrue(encoder.accepts(locked, source: .automatic, applications: originalWorkspace))
    for pid: Int32? in [55, nil, 0, -1] {
      let registered = MediaRemotePlayerIdentity.registered(
        bundleID: player.bundleIdentifier, pid: pid)
      let global = MediaRemotePlayerIdentity.system(
        pid: 42, clientBundleID: player.bundleIdentifier, clientPID: pid)
      for identity in [registered, global] {
        XCTAssertNil(identity.application(in: originalWorkspace))
        for target in [desktop, locked] {
          for seek in [true, false] {
            XCTAssertNil(
              encoder.route(for: target, player: identity, information: info, useSystemSeek: seek))
          }
        }
      }
    }
  }

  func testUnverifiedClientCannotCreateADormantSessionFromStaleWorkspace() {
    let other = MediaRemoteRunningApplication(
      processIdentifier: 55, bundleIdentifier: "dev.keep3.other", applicationName: "Other")
    let stale = MediaRemotePlayerIdentity.registered(bundleID: player.bundleIdentifier, pid: 61)
    for candidates in [[player], [player, other]] {
      let selected = MediaRemoteDormantPlayerPolicy.select(
        from: candidates,
        discoveredBundleIdentifiers: [player.bundleIdentifier, other.bundleIdentifier],
        frontmostBundleIdentifier: player.bundleIdentifier,
        previouslySelectedBundleIdentifier: player.bundleIdentifier,
        registeredClients: [stale])
      XCTAssertEqual(selected, candidates.count == 1 ? nil : other)
    }
  }

  func testPinnedPlayerRecoversUnderANewSessionOnlyAfterWorkspaceRefresh() throws {
    let source = MediaPlaybackSource.music
    let id = try XCTUnwrap(source.bundleIdentifier)
    let old = MediaRemoteRunningApplication(
      processIdentifier: 42, bundleIdentifier: id, applicationName: "Player")
    let new = MediaRemoteRunningApplication(
      processIdentifier: 55, bundleIdentifier: id, applicationName: "Player")
    let client = MediaRemotePlayerIdentity.registered(bundleID: id, pid: 55)
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [titleKey: "Track", identifierKey: "identical"]
    func target(_ app: MediaRemoteRunningApplication, locked: Bool) throws -> MediaCommandTarget {
      let wire = try XCTUnwrap(
        encoder.snapshot(
          information: info, playbackState: .playing, application: app, capabilities: [.playPause]))
      let state = try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire))
      return .init(
        sessionID: state.session.sessionID, capabilityRevision: state.capabilityRevision,
        contentRevision: state.contentRevision, requiresClient: locked)
    }
    let locked = try target(old, locked: true)
    XCTAssertNil(client.application(in: [old]))
    XCTAssertNil(
      encoder.route(for: locked, player: client, information: info, useSystemSeek: false))
    let refreshed = [old, new]
    let app = try XCTUnwrap(client.application(in: refreshed))
    let desktop = try target(app, locked: false)
    XCTAssertEqual(desktop.sessionID, "\(id):55")
    XCTAssertFalse(encoder.accepts(locked, source: source, applications: refreshed))
    XCTAssertTrue(encoder.accepts(desktop, source: source, applications: refreshed))
    XCTAssertEqual(
      encoder.route(for: desktop, player: client, information: info, useSystemSeek: false), .client)
    XCTAssertEqual(
      MediaRemoteDormantPlayerPolicy.select(
        from: refreshed, discoveredBundleIdentifiers: [id], frontmostBundleIdentifier: nil,
        previouslySelectedBundleIdentifier: id, registeredClients: [client]), new)
  }

  func testNormalTrackChangeKeepsTheVerifiedProcessAndInvalidatesTheOldRequest() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let exact = MediaRemotePlayerIdentity.registered(bundleID: player.bundleIdentifier, pid: 42)
    let workspace = [player]
    XCTAssertEqual(exact.application(in: workspace), player)
    var previous: MediaCommandTarget?
    for title in ["First", "Next"] {
      let info: NSDictionary = [titleKey: title]
      let current = try snapshot(&encoder, info, capabilities: [.playPause, .next])
      let locked = MediaCommandTarget(
        sessionID: current.session.sessionID, capabilityRevision: current.capabilityRevision,
        contentRevision: current.contentRevision, requiresClient: true)
      XCTAssertTrue(encoder.accepts(locked, source: .automatic, applications: workspace))
      XCTAssertEqual(
        encoder.route(for: locked, player: exact, information: info, useSystemSeek: false), .client)
      if let previous {
        XCTAssertEqual(previous.sessionID, locked.sessionID)
        XCTAssertFalse(encoder.accepts(previous, source: .automatic, applications: workspace))
      }
      previous = locked
    }
  }

  func testSystemCommandsRecheckIdentityAndLockNeverFallsBackToGlobal() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let info: NSDictionary = [titleKey: "Song", identifierKey: 42]
    let initial = try snapshot(&encoder, info)
    func target(locked: Bool) -> MediaCommandTarget {
      .init(
        sessionID: initial.session.sessionID, capabilityRevision: initial.capabilityRevision,
        contentRevision: initial.contentRevision, requiresClient: locked)
    }
    let desktop = target(locked: false)
    let locked = target(locked: true)
    let current = MediaRemotePlayerIdentity.system(
      pid: player.processIdentifier, clientBundleID: player.bundleIdentifier, clientPID: 42)
    let noClient = MediaRemotePlayerIdentity.system(
      pid: player.processIdentifier, clientBundleID: nil, clientPID: nil)
    XCTAssertEqual(current.application(in: [player]), player)
    XCTAssertEqual(noClient.application(in: [player]), player)
    XCTAssertTrue(encoder.accepts(locked, source: .automatic, applications: [player]))
    XCTAssertFalse(encoder.accepts(locked, source: .music, applications: [player]))
    XCTAssertFalse(encoder.accepts(locked, source: .system, applications: []))
    for seek in [true, false] {
      XCTAssertEqual(
        encoder.route(for: locked, player: current, information: info, useSystemSeek: seek), .client
      )
      XCTAssertNil(
        encoder.route(for: locked, player: noClient, information: info, useSystemSeek: seek))
      XCTAssertEqual(
        encoder.route(for: desktop, player: noClient, information: info, useSystemSeek: seek),
        .system)
      XCTAssertEqual(
        encoder.route(for: desktop, player: current, information: info, useSystemSeek: seek),
        seek ? .system : .client)
    }
    for target in [desktop, locked] {
      for other in [
        MediaRemotePlayerIdentity.system(
          pid: 41, clientBundleID: player.bundleIdentifier, clientPID: 41),
        .system(pid: 42, clientBundleID: "dev.other.player", clientPID: 42),
        .system(pid: 0, clientBundleID: nil, clientPID: nil),
        .registered(bundleID: "dev.other.player", pid: 42), .registered(bundleID: nil, pid: 42),
      ] {
        XCTAssertNil(
          encoder.route(for: target, player: other, information: info, useSystemSeek: false))
      }
      XCTAssertNil(
        encoder.route(
          for: target, player: current, information: [titleKey: "Song", identifierKey: 43],
          useSystemSeek: true))
    }
  }

  func testSamePlayerAndCapabilitiesCannotRetargetAnOldCommandAfterAChange() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let itemKey = "kMRMediaRemoteNowPlayingInfoContentItemIdentifier"
    let old: NSDictionary = [titleKey: "Song", itemKey: "first"]
    let new: NSDictionary = [titleKey: "Song", itemKey: "second"]
    let original = try snapshot(&encoder, old)
    let target = MediaCommandTarget(
      sessionID: original.session.sessionID, capabilityRevision: original.capabilityRevision,
      contentRevision: original.contentRevision, requiresClient: false)
    let exact = MediaRemotePlayerIdentity.registered(bundleID: player.bundleIdentifier, pid: 42)
    XCTAssertEqual(
      encoder.route(for: target, player: exact, information: old, useSystemSeek: true), .client)
    XCTAssertNil(encoder.route(for: target, player: exact, information: new, useSystemSeek: true))
    let changed = try snapshot(&encoder, new)
    XCTAssertEqual(original.capabilityRevision, changed.capabilityRevision)
    XCTAssertGreaterThan(changed.contentRevision, original.contentRevision)
    XCTAssertFalse(encoder.accepts(target, source: .automatic, applications: [player]))
    // The first item may return before the old action even arrives.
    _ = try snapshot(&encoder, old)
    XCTAssertNil(encoder.route(for: target, player: exact, information: old, useSystemSeek: true))
  }

  func testAnEmptyDormantPlayerCanStillReceiveItsOwnCommand() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let initial = try snapshot(&encoder, [:])
    let target = MediaCommandTarget(
      sessionID: initial.session.sessionID, capabilityRevision: initial.capabilityRevision,
      contentRevision: initial.contentRevision, requiresClient: false)
    let client = MediaRemotePlayerIdentity.registered(bundleID: player.bundleIdentifier, pid: 42)
    XCTAssertEqual(
      encoder.route(for: target, player: client, information: nil, useSystemSeek: false), .client)
    XCTAssertNil(
      encoder.route(
        for: target, player: client, information: [titleKey: "New"], useSystemSeek: false))
  }

  func testOptionalPlaybackRateInterpolatesAndRejectsMalformedValues() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let at = Date(timeIntervalSince1970: 1_700_000_000)
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: [
          titleKey: "Podcast", progressKey: 8,
          "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.5,
          "kMRMediaRemoteNowPlayingInfoDuration": 75,
        ],
        playbackState: .playing, application: player, capabilities: [.playPause], sampledAt: at))
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: wire, format: .binary, options: 0)
    let decoded = try XCTUnwrap(
      try PropertyListSerialization.propertyList(from: bytes, format: nil) as? NSDictionary)
    let snapshot = try XCTUnwrap(MediaAdapterSnapshot(propertyList: decoded))
    XCTAssertEqual(snapshot.session.playbackRate, 1.5)
    let presentation = MediaSurfacePresentation(
      payload: MediaSurfacePayload(
        sessionID: snapshot.session.sessionID, contentRevision: 1, isExpanded: true,
        areControlsEnabled: true, session: snapshot.session, playbackState: .playing))
    XCTAssertEqual(presentation.resolvedProgress(at: at.addingTimeInterval(10)), 23)
    XCTAssertEqual(presentation.resolvedProgress(at: at.addingTimeInterval(55)), 75)
    for invalid in [0, -2, true, "1.5", 500, Double.infinity] as [Any] {
      let copy = try XCTUnwrap(decoded.mutableCopy() as? NSMutableDictionary)
      copy["playbackRate"] = invalid
      XCTAssertEqual(MediaAdapterSnapshot(propertyList: copy)?.session.playbackRate, 1)
    }
    let old = try XCTUnwrap(decoded.mutableCopy() as? NSMutableDictionary)
    old.removeObject(forKey: "playbackRate")
    XCTAssertEqual(MediaAdapterSnapshot(propertyList: old)?.session.playbackRate, 1)
  }

  func testUnchangedArtworkIsResentWhenThePlayerReturns() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let track: NSDictionary = [titleKey: "歌曲", artworkKey: artwork, mimeKey: "image/png"]
    let first = try snapshot(&encoder, track)
    XCTAssertEqual(first.session.artworkData, artwork)
    let missing = encoder.unavailable()
    XCTAssertEqual(missing["isPresent"] as? Bool, false)
    XCTAssertNil(encoder.currentSessionID)
    XCTAssertTrue(encoder.currentCapabilities.isEmpty)

    // The app discards retained artwork whenever the helper reports no player.
    let resumed = try snapshot(&encoder, track)
    XCTAssertEqual(resumed.session.artworkData, artwork)
    XCTAssertEqual(resumed.session.artworkMIMEType, "image/png")
    XCTAssertGreaterThan(resumed.contentRevision, first.contentRevision)
    XCTAssertGreaterThan(resumed.capabilityRevision, first.capabilityRevision)
  }

  func testProgressAndCapabilitiesDoNotResendOrClearTheCover() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let first = try snapshot(&encoder, [titleKey: "Song", artworkKey: artwork])
    let sample = Date(timeIntervalSince1970: 1_700_000_000)
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: [titleKey: "Song", progressKey: 12.5],
        playbackState: .paused, application: player,
        capabilities: [.next, .playPause], sampledAt: sample)
    )
    XCTAssertNil(wire["artworkData"])
    XCTAssertEqual(wire["artworkUpdate"] as? String, "unchanged")
    let second = try XCTUnwrap(
      MediaAdapterSnapshot(
        propertyList: wire, retainedArtwork: .init(data: artwork, mimeType: nil))
    )
    XCTAssertEqual(second.session.sessionID, "dev.keep3.player:42")
    XCTAssertEqual(second.session.applicationName, "Player")
    XCTAssertEqual(second.session.progressSampleDate, sample)
    XCTAssertEqual(second.session.progress, 12.5)
    XCTAssertEqual(second.session.artworkData, artwork)
    XCTAssertEqual(second.playbackState, .paused)
    XCTAssertEqual(second.contentRevision, first.contentRevision)
    XCTAssertEqual(second.artworkRevision, first.artworkRevision)
    XCTAssertEqual(second.capabilityRevision, first.capabilityRevision + 1)
    XCTAssertEqual(second.session.capabilities, [.playPause, .next])
  }

  func testGlobalSnapshotRoundTripsThroughABinaryPropertyList() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let global = try XCTUnwrap(
      encoder.snapshot(
        information: [:], playbackState: .paused, application: nil, capabilities: [.playPause])
    )
    XCTAssertEqual(global["sessionID"] as? String, "media:global")
    XCTAssertFalse(encoder.hasMetadata)

    let track: NSDictionary = [identifierKey: "123", titleKey: "歌曲", artworkKey: artwork]
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: track, playbackState: .playing, application: nil, capabilities: [.playPause])
    )
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: wire, format: .binary, options: 0)
    let decoded = try XCTUnwrap(
      try PropertyListSerialization.propertyList(from: bytes, format: nil) as? NSDictionary)
    let result = try XCTUnwrap(MediaAdapterSnapshot(propertyList: decoded))
    XCTAssertEqual(result.session.sessionID, "media:123")
    XCTAssertEqual(result.session.title, "歌曲")
    XCTAssertNil(result.session.sourceBundleIdentifier)
    XCTAssertEqual(result.session.artworkData, artwork)
    XCTAssertTrue(encoder.hasMetadata)

    let repeated = try XCTUnwrap(
      encoder.snapshot(
        information: track, playbackState: .playing, application: nil, capabilities: [.playPause])
    )
    XCTAssertEqual(repeated["artworkUpdate"] as? String, "unchanged")
    XCTAssertNil(repeated["artworkData"])
  }

  func testChangingTracksWithoutArtworkClearsThePreviousCover() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let first = try snapshot(&encoder, [titleKey: "One", artworkKey: artwork])
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: [titleKey: "Two", artworkKey: Data()],
        playbackState: .playing, application: player, capabilities: [.playPause])
    )
    let second = try XCTUnwrap(
      MediaAdapterSnapshot(
        propertyList: wire, retainedArtwork: .init(data: artwork, mimeType: "image/png"))
    )
    XCTAssertNil(second.session.artworkData)
    XCTAssertEqual(second.artworkRevision, first.artworkRevision + 1)
    XCTAssertEqual(second.contentRevision, first.contentRevision + 1)
    XCTAssertEqual(second.capabilityRevision, first.capabilityRevision)
  }

  func testRestartClearsCachesAndPreservesContentAndArtworkCounters() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let track: NSDictionary = [titleKey: "One", artworkKey: artwork]
    let first = try snapshot(&encoder, track)
    _ = try snapshot(&encoder, track, capabilities: [.next, .playPause])
    encoder.resetMonitoring()
    XCTAssertNil(encoder.currentSessionID)
    XCTAssertNil(encoder.currentSourceBundleIdentifier)
    XCTAssertFalse(encoder.hasMetadata)
    let next = try snapshot(&encoder, track)
    XCTAssertEqual(next.contentRevision, first.contentRevision + 1)
    XCTAssertEqual(next.artworkRevision, first.artworkRevision + 1)
    XCTAssertEqual(next.capabilityRevision, 1)
    XCTAssertEqual(next.session.artworkData, artwork)
  }

  func testMalformedMetadataIsOmittedAndLongSessionIDIsRejected() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let invalid: NSDictionary = [
      titleKey: String(repeating: "歌", count: 200),
      progressKey: true,
      "kMRMediaRemoteNowPlayingInfoDuration": Double.infinity,
      artworkKey: Data(repeating: 0, count: MediaSession.maximumArtworkBytes + 1),
    ]
    let result = try snapshot(&encoder, invalid)
    XCTAssertNil(result.session.title)
    XCTAssertNil(result.session.progress)
    XCTAssertNil(result.session.progressSampleDate)
    XCTAssertNil(result.session.duration)
    XCTAssertNil(result.session.artworkData)
    XCTAssertFalse(encoder.hasMetadata)

    XCTAssertNil(
      encoder.snapshot(
        information: [identifierKey: String(repeating: "a", count: 130)],
        playbackState: .playing, application: nil, capabilities: [.playPause])
    )
    XCTAssertEqual(encoder.currentSessionID, result.session.sessionID)
  }

  private func snapshot(
    _ encoder: inout MediaRemoteSnapshotEncoder,
    _ info: NSDictionary,
    capabilities: Set<MediaCapability> = [.playPause]
  ) throws -> MediaAdapterSnapshot {
    let wire = try XCTUnwrap(
      encoder.snapshot(
        information: info, playbackState: .playing, application: player,
        capabilities: capabilities)
    )
    return try XCTUnwrap(MediaAdapterSnapshot(propertyList: wire))
  }
}
