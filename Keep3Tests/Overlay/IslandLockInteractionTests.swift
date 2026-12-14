import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class IslandLockInteractionTests: XCTestCase {
  private actor Sender: MediaCommandSending {
    struct Dispatch: Equatable {
      let action: MediaSurfaceAction
      let target: MediaCommandTarget
    }
    private(set) var sent: [Dispatch] = []
    func send(_ action: MediaSurfaceAction, to target: MediaCommandTarget) async
      -> MediaCommandDispatchResult
    {
      sent.append(.init(action: action, target: target))
      return .accepted
    }
  }

  @MainActor
  private final class Player {
    let sender = Sender()
    lazy var transport = IslandLockTransport(sender: sender)
    var options = IslandOptions()
    var policy = MediaSourcePolicy()
    var output: IslandOutputReading? = .init(
      device: 4, name: "Example", volume: 0.5, muted: false, adjustable: true, wireless: false)
    var levels = [Double]()
    var epoch: UInt64? = 5
    var source: IslandLockMediaSource?
    var confirmed = true

    init() throws {
      options.lockWidgets = true
      options.lockPlayer = true
      options.lockControls = true
      options.lockVolume = true
      let first = try snapshot()
      let payload = MediaSurfacePayload(
        sessionID: first.session.sessionID, contentRevision: 1, isExpanded: false,
        areControlsEnabled: true, session: first.session, playbackState: .playing,
        capabilityRevision: 3)
      source = try XCTUnwrap(
        IslandLockMediaSource(payload: payload, epoch: epoch, options: options))
    }

    func snapshot(
      sessionID: String = "example.player:13", bundle: String = "example.player",
      state: MediaPlaybackState = .playing, revision: UInt64 = 1, capabilities: UInt64 = 3,
      commands: [String] = ["playPause", "previous", "next", "seek"],
      duration: Double? = 200, rate: Double = 1
    ) throws -> MediaSessionSnapshot {
      let session = try XCTUnwrap(
        MediaSession.normalize(
          .init(
            sessionID: sessionID, sourceBundleIdentifier: bundle, title: "Sample", artist: "Artist",
            duration: duration, progress: 50, capabilities: commands, playbackRate: rate)))
      return .init(
        session: session, playbackState: state, subscriptionEpoch: 5,
        capabilityRevision: capabilities, contentRevision: revision)
    }

    func receive(_ next: MediaSessionSnapshot?) -> IslandLockTrack? {
      transport.receive(
        next, from: source, epoch: epoch, options: options, policy: policy, output: output)
    }

    func send(_ action: IslandLockAction, token: UUID) async -> Bool {
      await transport.perform(
        .init(token: token, action: action), confirmed: confirmed, from: source, epoch: epoch,
        options: options, policy: policy, output: output
      ) { [weak self] in self?.levels.append($0) }
    }
  }

  func testQueuedLockActionChecksBothCurrentPermissionAndControlTokenAgain() async throws {
    for revokePermission in [true, false] {
      let player = try Player()
      let sender = SuspendedCommandSender()
      player.transport = IslandLockTransport(sender: sender)
      let token = try XCTUnwrap(player.receive(player.snapshot())?.controls?.token)
      let first = Task { await player.send(.seek(0.75), token: token) }
      await sender.waitUntilSent()
      let started = expectation(description: "lock button")
      let second = Task {
        started.fulfill()
        return await player.transport.perform(
          .init(token: token, action: .toggle), confirmed: true, from: player.source,
          epoch: player.epoch, options: player.options, policy: player.policy,
          output: player.output, revalidate: { player.confirmed },
          setVolume: { _ in XCTFail("Unexpected volume change") })
      }
      await fulfillment(of: [started], timeout: 2)
      if revokePermission {
        player.confirmed = false
      } else {
        player.output = nil
        XCTAssertNotEqual(try player.receive(player.snapshot())?.controls?.token, token)
      }
      await sender.complete(with: .accepted)
      _ = await first.value
      let accepted = await second.value
      let sent = await sender.recorded
      XCTAssertFalse(accepted)
      XCTAssertEqual(sent, [.seek(to: 150)])
    }
  }

  func testLockFeedWaitsForLastReleaseBeforePauseAndDropsBothOnReplacement() async throws {
    for replace in [false, true] {
      let player = try Player()
      let second = expectation(description: "second lock release")
      let paused = expectation(description: "lock pause")
      second.isInverted = replace
      paused.isInverted = replace
      let sender = SuspendedCommandSender(holding: 2) { count in
        if count == 2 { second.fulfill() }
        if count == 3 { paused.fulfill() }
      }
      player.transport = IslandLockTransport(sender: sender)
      let track = try XCTUnwrap(player.receive(player.snapshot()))
      let token = try XCTUnwrap(track.controls?.token)
      let feed = IslandLockTrackFeed(track) { request in
        await player.send(request.action, token: request.token)
      }
      XCTAssertTrue(feed.submit(.init(token: token, action: .seek(0.25))))
      await sender.waitUntilSent()
      XCTAssertTrue(feed.submit(.init(token: token, action: .seek(0.75))))
      XCTAssertTrue(feed.submit(.init(token: token, action: .toggle)))
      await Task.yield()
      if replace { feed.replace(try player.receive(player.snapshot(revision: 2))) }
      await sender.complete(with: .rejected)
      await fulfillment(of: [second], timeout: replace ? 0.08 : 2)
      let pair = await sender.recorded
      XCTAssertEqual(pair, replace ? [.seek(to: 50)] : [.seek(to: 50), .seek(to: 150)])
      await sender.complete(with: .accepted)
      await fulfillment(of: [paused], timeout: replace ? 0.08 : 2)
      let commands = await sender.recorded
      XCTAssertEqual(
        commands, replace ? [.seek(to: 50)] : [.seek(to: 50), .seek(to: 150), .togglePlayPause])
    }
  }

  func testPausePreservesOnlyTheAcceptedLockPositionWithANewInputToken() async throws {
    let player = try Player()
    let first = try XCTUnwrap(player.receive(player.snapshot()))
    let original = try XCTUnwrap(first.controls?.token)
    let feed = IslandLockTrackFeed(first) { request in
      await player.send(request.action, token: request.token)
    }
    let accepted = expectation(description: "seek dispatched")
    XCTAssertTrue(feed.submit(.init(token: original, action: .seek(0.75))))
    feed.scrubber.afterSeeks { accepted.fulfill() }
    await fulfillment(of: [accepted], timeout: 2)
    let paused = try XCTUnwrap(player.receive(player.snapshot(state: .paused)))
    feed.replace(paused)
    XCTAssertNotEqual(paused.controls?.token, original)
    XCTAssertFalse(feed.submit(.init(token: original, action: .seek(0.4))))
    let position = try XCTUnwrap(feed.scrubber.sample)
    XCTAssertEqual(feed.scrubber.position(for: position, at: .now), 150, accuracy: 1)

    // The same title, duration and player are not enough after a track change.
    feed.replace(try player.receive(player.snapshot(state: .paused, revision: 2)))
    let replacement = try XCTUnwrap(feed.scrubber.sample)
    XCTAssertEqual(feed.scrubber.position(for: replacement, at: .now), 50)
    let commands = await player.sender.sent
    XCTAssertEqual(commands.map(\.action), [.seek(to: 150)])
  }

  func testOnlyBoundedPlaybackAndIndependentOutputUseCurrentApprovedTarget() async throws {
    let player = try Player()
    XCTAssertFalse(player.options.showOutputSlider)
    let first = try XCTUnwrap(player.receive(player.snapshot())?.controls)
    XCTAssertEqual(first.volume, 0.5)
    let toggled = await player.send(.toggle, token: first.token)
    let level = await player.send(.volume(0.25), token: first.token)
    let seek = await player.send(.seek(0.75), token: first.token)
    let previous = await player.send(.previous, token: first.token)
    XCTAssertTrue(toggled && level && seek && previous)
    XCTAssertEqual(player.levels, [0.25])
    let second = try XCTUnwrap(player.receive(player.snapshot(revision: 2))?.controls)
    XCTAssertNotEqual(first.token, second.token)
    let stale = await player.send(.next, token: first.token)
    let next = await player.send(.next, token: second.token)
    XCTAssertFalse(stale)
    XCTAssertTrue(next)
    let commands = await player.sender.sent
    XCTAssertEqual(commands.map(\.action), [.togglePlayPause, .seek(to: 150), .previous, .next])
    XCTAssertTrue(
      commands.allSatisfy {
        $0.target.sessionID == "example.player:13" && $0.target.capabilityRevision == 3
          && $0.target.requiresClient
      })
    XCTAssertEqual(commands.map(\.target.contentRevision), [1, 1, 1, 2])
    player.transport.cancel()
  }

  func testRevocationChangedDeviceOrSourceAndExpiredEpochNeverDispatch() async throws {
    let p = try Player()
    let token = try XCTUnwrap(p.receive(p.snapshot())?.controls?.token)
    for invalid in [Double.nan, -.infinity, .infinity, -0.01, 1.01] {
      let seek = await p.send(.seek(invalid), token: token)
      let volume = await p.send(.volume(invalid), token: token)
      XCTAssertFalse(seek || volume)
    }
    p.confirmed = false
    let unlocked = await p.send(.toggle, token: token)
    XCTAssertFalse(unlocked)
    p.confirmed = true
    p.policy.isMediaFirstEnabled = false
    let disabled = await p.send(.previous, token: token)
    XCTAssertFalse(disabled)
    p.policy = .init(suppressedBundleIdentifiers: ["example.player"])
    let suppressed = await p.send(.next, token: token)
    XCTAssertFalse(suppressed)
    p.policy = .init()
    p.options.lockControls = false
    let revoked = await p.send(.toggle, token: token)
    let revokedVolume = await p.send(.volume(1), token: token)
    XCTAssertFalse(revoked || revokedVolume)
    p.options.lockControls = true
    p.options.lockVolume = false
    let muted = await p.send(.volume(0.4), token: token)
    XCTAssertFalse(muted)
    p.options.lockVolume = true
    p.output = .init(
      device: 17, name: nil, volume: 0.2, muted: false, adjustable: true, wireless: true)
    let switched = await p.send(.volume(0.5), token: token)
    XCTAssertFalse(switched)
    p.epoch = 6
    let stale = await p.send(.toggle, token: token)
    XCTAssertFalse(stale)
    XCTAssertNil(try p.receive(p.snapshot()))
    p.epoch = 5
    XCTAssertNil(try p.receive(p.snapshot(sessionID: "example.player:14")))
    XCTAssertNil(try p.receive(p.snapshot(bundle: "example.another")))
    XCTAssertNil(try p.receive(p.snapshot(state: .stopped)))
    XCTAssertNil(try p.receive(p.snapshot(commands: ["seek"])))
    XCTAssertNil(p.receive(nil))
    let cancelled = await p.send(.toggle, token: token)
    XCTAssertFalse(cancelled)
    let calls = await p.sender.sent
    XCTAssertTrue(calls.isEmpty && p.levels.isEmpty)
  }

  func testCapabilitiesAndDeviceRevisionsInvalidateOldGestures() async throws {
    let player = try Player()
    let first = try XCTUnwrap(player.receive(player.snapshot())?.controls)
    let duplicate = try XCTUnwrap(player.receive(player.snapshot())?.controls)
    XCTAssertEqual(first.token, duplicate.token)
    player.output = .init(
      device: 4, name: nil, volume: 0.4, muted: true, adjustable: false, wireless: false)
    let live = try XCTUnwrap(
      player.receive(
        player.snapshot(
          capabilities: 4, commands: ["playPause", "seek"], duration: nil))?.controls)
    XCTAssertNotEqual(first.token, live.token)
    XCTAssertNil(live.volume)
    XCTAssertFalse(live.previous || live.next || live.seek)
    for command in [IslandLockAction.seek(0.5), .volume(0.5), .previous, .next] {
      let sent = await player.send(command, token: live.token)
      XCTAssertFalse(sent)
    }
    let stale = await player.send(.toggle, token: first.token)
    XCTAssertFalse(stale)
    let sent = await player.send(.toggle, token: live.token)
    XCTAssertTrue(sent)
    let calls = await player.sender.sent
    XCTAssertEqual(
      calls,
      [
        .init(
          action: .togglePlayPause,
          target: .init(
            sessionID: "example.player:13", capabilityRevision: 4, contentRevision: 1,
            requiresClient: true))
      ])
    XCTAssertTrue(player.levels.isEmpty)
  }

  func testPlaybackRateChangesInvalidateGesturesWithoutChangingTheTrack() async throws {
    let player = try Player()
    let first = try XCTUnwrap(player.receive(player.snapshot())?.controls)
    let faster = try XCTUnwrap(player.receive(player.snapshot(rate: 2))?.controls)
    XCTAssertNotEqual(first.token, faster.token)
    let stale = await player.send(.seek(0.75), token: first.token)
    XCTAssertFalse(stale)
    let fresh = await player.send(.seek(0.25), token: faster.token)
    XCTAssertTrue(fresh)
    let calls = await player.sender.sent
    XCTAssertEqual(calls.map(\.action), [.seek(to: 50)])
    XCTAssertTrue(calls.allSatisfy { $0.target.requiresClient })
  }

  func testSimulatedTransportIsLocalAndDoesNotEncodeRealCommands() throws {
    let start = Date(timeIntervalSince1970: 1_911_000_000)
    let feed = IslandLockTrackFeed.demo(.demo(at: start))
    let ticket = try XCTUnwrap(feed.track?.controls?.token)
    var changes = 0
    feed.onSampleChange = { changes += 1 }
    XCTAssertTrue(
      feed.submit(.init(token: ticket, action: .toggle), at: start.addingTimeInterval(3)))
    XCTAssertEqual(feed.track?.position(at: start.addingTimeInterval(40)), 85)
    XCTAssertTrue(feed.submit(.init(token: ticket, action: .seek(0.5)), at: start))
    XCTAssertEqual(feed.track?.elapsed, 119)
    XCTAssertTrue(feed.submit(.init(token: ticket, action: .volume(0.15)), at: start))
    XCTAssertEqual(feed.track?.controls?.volume, 0.15)
    XCTAssertTrue(feed.submit(.init(token: ticket, action: .next), at: start))
    XCTAssertEqual(feed.track?.title, "来信")
    XCTAssertFalse(feed.submit(.init(token: ticket, action: .volume(0.97)), at: start))
    let next = try XCTUnwrap(feed.track?.controls?.token)
    XCTAssertTrue(feed.submit(.init(token: next, action: .previous), at: start))
    XCTAssertEqual(feed.track?.title, "沿海公路")
    XCTAssertEqual(feed.track?.controls?.volume, 0.15)
    XCTAssertEqual(changes, 5)
  }

  func testControlHostHasExactNativeBoundsAndDispatchesOnlyItsRole() async throws {
    let layout = IslandLockControlLayout(size: CGSize(width: 376, height: 222), volume: true)
    let desktop = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let card = CGRect(origin: CGPoint(x: 467, y: 312), size: layout.size)
    var sample = IslandLockTrack.demo()
    let controls = IslandLockControls.example()
    sample.controls = controls
    var requests: [IslandLockRequest] = []
    var sent: XCTestExpectation?
    let feed = IslandLockTrackFeed(sample) {
      requests.append($0)
      sent?.fulfill()
      return true
    }
    for role in layout.roles {
      // Never order a window or send a system input event from a unit test.
      let panel = IslandLockPanel(screenFrame: desktop, preview: true)
      defer { panel.clear() }
      let target = layout.screenRect(role, in: card)
      var allowed = false
      panel.prepareControl(role, feed: feed, frame: target) { allowed }
      let host = try XCTUnwrap(panel.contentView as? IslandLockControlHost)
      host.layoutSubtreeIfNeeded()
      XCTAssertFalse(panel.isVisible || panel.canBecomeKey || panel.canBecomeMain)
      XCTAssertTrue(panel.ignoresMouseEvents)
      XCTAssertEqual(panel.frame, target)
      XCTAssertEqual(host.bounds.size, target.size)
      let middle = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
      XCTAssertNil(host.hitTest(middle))
      allowed = true
      panel.refreshInput()
      XCTAssertFalse(panel.ignoresMouseEvents)
      XCTAssertNotNil(host.hitTest(middle), role.rawValue)
      XCTAssertNil(host.hitTest(CGPoint(x: -1, y: middle.y)))
      XCTAssertNil(host.hitTest(CGPoint(x: host.bounds.maxX + 1, y: middle.y)))
      let delivered = expectation(description: role.rawValue)
      sent = delivered
      XCTAssertTrue(host.rootView.commit(token: controls.token, value: 0.4))
      await fulfillment(of: [delivered], timeout: 2)
      XCTAssertFalse(host.rootView.commit(token: UUID(), value: 0.4))
      allowed = false
      XCTAssertNil(host.hitTest(middle))
      XCTAssertFalse(host.rootView.commit(token: controls.token, value: 0.4))
      panel.refreshInput()
      XCTAssertTrue(panel.ignoresMouseEvents)
      allowed = true
      feed.replace(nil)
      panel.refreshInput()
      XCTAssertTrue(panel.ignoresMouseEvents)
      XCTAssertFalse(host.rootView.commit(token: controls.token, value: 0.4))
      feed.replace(sample)
    }
    XCTAssertEqual(requests.map(\.action), [.previous, .toggle, .next, .seek(0.4), .volume(0.4)])
    XCTAssertTrue(requests.allSatisfy { $0.token == controls.token })
  }

  func testOptInMigrationAndStatusOrderSurviveRoundTripAndResetOnRevocation() throws {
    let name = "IslandLockInteractionTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(
      Data(
        #"{"lockWidgets":true,"lockPlayer":true,"showOutputSlider":true,"notifyVolume":true,"replaceSystemHUD":true}"#
          .utf8),
      forKey: "island.options.v1")
    let preferences = IslandPreferences(defaults: defaults)
    XCTAssertTrue(preferences.options.lockPlayer)
    XCTAssertFalse(
      preferences.options.lockControls || preferences.options.lockVolume
        || preferences.options.hasLockNotices || preferences.options.lockScreenSaver)
    XCTAssertEqual(preferences.options.lockAwakeMinutes, 0)
    preferences.options.lockStatusOrder = ["calendar", "extra", "calendar", "devices"]
    XCTAssertEqual(
      preferences.options.lockFields, [.calendar, .devices, .battery, .focus, .weather])
    preferences.options.moveLockField(.calendar, by: -1)
    preferences.options.moveLockField(.devices, by: -1)
    preferences.options.lockPlayerX = 700
    preferences.options.lockPlayerY = -.infinity
    preferences.options.lockPauseSeconds = 60
    preferences.options.lockAwakeMinutes = 99
    XCTAssertEqual(preferences.options.lockAwakeMinutes, 0)
    preferences.options.lockAwakeMinutes = 5
    preferences.options.lockControls = true
    preferences.options.lockVolume = true
    let stored = IslandPreferences(defaults: defaults)
    XCTAssertTrue(stored.options.lockAllowsControls && stored.options.lockVolume)
    XCTAssertEqual(stored.options.lockFields, [.devices, .calendar, .battery, .focus, .weather])
    XCTAssertEqual(stored.options.lockPlayerX, 320)
    XCTAssertEqual(stored.options.lockPlayerY, 0)
    XCTAssertEqual(stored.options.lockPauseSeconds, 60)
    stored.options.lockPlayer = false
    XCTAssertFalse(stored.options.lockControls || stored.options.lockVolume)
    stored.options.lockWidgets = false
    XCTAssertEqual(stored.options.lockAwakeMinutes, 0)
    stored.options.lockWidgets = true
    stored.options.lockPlayer = true
    XCTAssertFalse(stored.options.lockAllowsControls)
  }

  func testLockMonitorAndNoticeProjectionAreIndependentAndNeverTakeOverKeys() throws {
    var options = IslandOptions()
    options.lockWidgets = true
    options.lockBattery = false
    options.showOutputSlider = true
    options.notifyVolume = true
    options.notifyDevices = true
    options.replaceSystemHUD = true
    options.hourlyChime = true
    options.useLiveAudio = true
    XCTAssertNil(options.lockMonitorOptions(hasPlayer: true))
    let event = CalendarEvent(
      id: "sample", title: "Private", startDate: .now, endDate: .now, isAllDay: false)
    let notices: [IslandNotice] = [
      .volume(level: 42, muted: false), .brightness(56),
      .lowPower(true), .charging(72), .batteryLow(7), .focus(true), .connected("Name"),
      .accessoryLow("Name", 14), .calendar(event), .departure(event), .unlocked,
    ]
    XCTAssertTrue(notices.compactMap { $0.allowedOnLock(using: options, focused: false) }.isEmpty)
    options.notifyVolume = false
    options.lockNoticePower = true
    options.lockNoticeDevices = true
    options.lockNoticeFocus = true
    options.lockNoticeBrightness = true
    options.lockNoticeVolume = true
    let monitor = try XCTUnwrap(options.lockMonitorOptions(hasPlayer: false))
    XCTAssertTrue(
      monitor.notifyFocus && monitor.notifyDevices && monitor.notifyBattery
        && monitor.notifyLowPower && monitor.notifyVolume && monitor.notifyBrightness)
    XCTAssertFalse(
      monitor.replaceSystemHUD || monitor.hourlyChime || monitor.showOutputSlider
        || monitor.useLiveAudio)
    let safe = notices.compactMap { $0.allowedOnLock(using: options, focused: false) }
    XCTAssertEqual(safe.count, 8)
    XCTAssertEqual(safe.last, .accessoryLow("音频设备", 14))
    XCTAssertNil(IslandNotice.connected("Name").allowedOnLock(using: options, focused: true))
    options.lockDevices = true
    XCTAssertEqual(
      IslandNotice.connected("Name").allowedOnLock(using: options, focused: false),
      .connected("Name"))
    options.lockControls = true
    options.lockVolume = true
    options.lockPlayer = true
    options.showOutputSlider = false
    XCTAssertEqual(options.lockMonitorOptions(hasPlayer: true)?.showOutputSlider, true)
    XCTAssertEqual(options.lockMonitorOptions(hasPlayer: false)?.showOutputSlider, false)
    options.lockWidgets = false
    XCTAssertNil(options.lockMonitorOptions(hasPlayer: true))
    XCTAssertTrue(notices.compactMap { $0.allowedOnLock(using: options, focused: false) }.isEmpty)
  }
}
