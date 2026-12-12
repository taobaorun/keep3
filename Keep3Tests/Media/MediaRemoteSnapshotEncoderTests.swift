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

  func testIdenticalCoverIsSentAgainWhenThePlayerReturns() throws {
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
