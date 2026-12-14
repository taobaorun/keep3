import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class MediaScrubberTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_911_000_000)

  private func media(
    progress: Double = 20, at delta: TimeInterval = 0, rate: Double = 1,
    playing: Bool = true, id: String = "sample", revision: UInt64 = 1,
    duration: TimeInterval = 200, enabled: Bool = true, expanded: Bool = true,
    supportsSeek: Bool = true, nativeSkips: Bool = false
  ) -> MediaSurfacePayload {
    .init(
      sessionID: id, contentRevision: revision, isExpanded: expanded, areControlsEnabled: enabled,
      session: MediaSession.normalize(
        .init(
          sessionID: id, sourceBundleIdentifier: nil, title: "Sample", artist: "Artist",
          duration: duration, progress: progress, progressSampleDate: now.addingTimeInterval(delta),
          capabilities: ["playPause", "next", "previous"] + (supportsSeek ? ["seek"] : [])
            + (nativeSkips ? ["skipForward", "skipBackward"] : []),
          playbackRate: rate, skipForwardInterval: nativeSkips ? 15 : nil,
          skipBackwardInterval: nativeSkips ? 15 : nil,
          metadata: .init(kind: .podcast))),
      playbackState: playing ? .playing : .paused, capabilityRevision: 4)
  }

  func testDelayedOldPlaybackSamplesNeverReplaceTheReleaseTarget() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media(rate: 2)))
    let state = MediaScrubState(sample)
    var sends = 0
    let dispatched = expectation(description: "single seek")
    for n in 0...75 { state.preview(Double(n) / 100, for: sample.identity) }
    XCTAssertEqual(state.position(for: sample, at: now.addingTimeInterval(4)), 150)
    XCTAssertTrue(
      state.seek(to: 151, for: sample.identity, at: now) {
        sends += 1
        dispatched.fulfill()
        return true
      })
    state.preview(nil, for: sample.identity)
    XCTAssertEqual(state.position(for: sample, at: now), 151)
    await fulfillment(of: [dispatched], timeout: 2)
    let stale = try XCTUnwrap(MediaProgressSample(media(progress: 21, at: 0.5, rate: 2)))
    state.receive(stale)
    XCTAssertEqual(state.position(for: stale, at: now.addingTimeInterval(0.75)), 152.5)
    let settled = try XCTUnwrap(MediaProgressSample(media(progress: 152.75, at: 1, rate: 2)))
    state.receive(settled)
    XCTAssertEqual(state.position(for: settled, at: now.addingTimeInterval(1)), 152.75)
    state.receive(stale)
    XCTAssertEqual(state.position(for: stale, at: now.addingTimeInterval(2)), 154.75)
    let external = try XCTUnwrap(MediaProgressSample(media(progress: 3, at: 3, rate: 2)))
    state.receive(external)
    XCTAssertEqual(state.position(for: external, at: now.addingTimeInterval(3)), 3)
    XCTAssertEqual(sends, 1)
  }

  func testRejectedOrUnconfirmedReleasesReturnToLatestActualPosition() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media(playing: false)))
    let timer = TimerScheduler()
    let state = MediaScrubState(sample, scheduler: timer)
    let rejected = expectation(description: "rejected")
    state.seek(to: 180, for: sample.identity, at: now) {
      rejected.fulfill()
      return false
    }
    XCTAssertEqual(state.position(for: sample, at: now), 180)
    await fulfillment(of: [rejected], timeout: 2)
    XCTAssertEqual(state.position(for: sample, at: now), 20)
    let accepted = expectation(description: "acknowledged")
    state.seek(to: 5, for: sample.identity, at: now) {
      accepted.fulfill()
      return true
    }
    await fulfillment(of: [accepted], timeout: 2)
    let stale = try XCTUnwrap(MediaProgressSample(media(progress: 22, at: 1, playing: false)))
    state.receive(stale)
    XCTAssertEqual(state.position(for: stale, at: now.addingTimeInterval(1)), 5)
    timer.fire()
    XCTAssertEqual(state.position(for: stale, at: now.addingTimeInterval(5)), 22)
  }

  func testUnansweredSendTimesOutAndItsLateReplyCannotOverrideANewSeek() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media(playing: false)))
    let timer = TimerScheduler()
    let state = MediaScrubState(sample, scheduler: timer)
    var reply: CheckedContinuation<Bool, Never>?
    let started = expectation(description: "dispatch")
    state.seek(to: 180, for: sample.identity, at: now) {
      await withCheckedContinuation {
        reply = $0
        started.fulfill()
      }
    }
    await fulfillment(of: [started], timeout: 2)
    timer.fire()
    XCTAssertEqual(state.position(for: sample, at: now), 20)
    state.seek(to: 45, for: sample.identity, at: now) { true }
    reply?.resume(returning: false)
    await Task.yield()
    XCTAssertEqual(state.position(for: sample, at: now), 45)
  }

  func testRapidReleasesCoalesceAndLateRejectionCannotClearNewestTarget() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media()))
    let state = MediaScrubState(sample)
    let first = expectation(description: "first")
    let last = expectation(description: "last")
    var reply: CheckedContinuation<Bool, Never>?
    var sent: [Int] = []
    state.seek(to: 140, for: sample.identity, at: now) {
      sent.append(140)
      return await withCheckedContinuation {
        reply = $0
        first.fulfill()
      }
    }
    await fulfillment(of: [first], timeout: 2)
    state.seek(to: 70, for: sample.identity, at: now) {
      sent.append(70)
      return true
    }
    state.seek(to: 3, for: sample.identity, at: now) {
      sent.append(3)
      last.fulfill()
      return true
    }
    let lagged = try XCTUnwrap(MediaProgressSample(media(progress: 140, at: 0.4)))
    state.receive(lagged)
    XCTAssertEqual(state.position(for: lagged, at: now.addingTimeInterval(0.5)), 3.5)
    XCTAssertEqual(sent, [140])
    reply?.resume(returning: false)
    await fulfillment(of: [last], timeout: 2)
    XCTAssertEqual(sent, [140, 3])
    XCTAssertEqual(state.position(for: lagged, at: now.addingTimeInterval(1)), 4)
    let confirmed = try XCTUnwrap(MediaProgressSample(media(progress: 3.2, at: 1)))
    state.receive(confirmed)
    XCTAssertEqual(state.position(for: confirmed, at: now.addingTimeInterval(1)), 3.2)
  }

  func testIdentityChangesAndDisappearanceCancelDraftPredictionAndQueuedSends() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media()))
    var states: [MediaScrubState] = []
    var calls = 0
    for replacement in [
      media(rate: 2), media(playing: false), media(id: "another"), media(revision: 2),
      media(duration: 900), media(enabled: false), media(expanded: false),
    ] {
      let state = MediaScrubState(sample)
      states.append(state)
      for target in [190.0, 4] {
        state.seek(to: target, for: sample.identity, at: now) {
          calls += 1
          return true
        }
      }
      state.preview(0.4, for: sample.identity)
      let changed = MediaProgressSample(replacement)
      state.receive(changed)
      XCTAssertNil(state.draft)
      if let changed {
        XCTAssertEqual(state.position(for: changed, at: now), changed.elapsed)
      }
      XCTAssertFalse(state.seek(to: 25, for: sample.identity) { true })
    }
    await Task.yield()
    XCTAssertEqual(calls, 0)
    XCTAssertEqual(states.count, 7)
  }

  func testLockFeedUsesOnePositionAcrossSeparateHostsAndDiscardsExpiredRequests() async throws {
    var track = IslandLockTrack(
      title: "Sample", duration: 200, elapsed: 40, sampledAt: now, playing: false,
      controls: .example())
    let sent = expectation(description: "approved seek")
    var commands = [IslandLockRequest]()
    let feed = IslandLockTrackFeed(track) {
      commands.append($0)
      sent.fulfill()
      return true
    }
    let sample = try XCTUnwrap(MediaProgressSample(track))
    let ticket = try XCTUnwrap(track.controls?.token)
    let request = IslandLockRequest(token: ticket, action: .seek(0.75))
    feed.scrubber.preview(0.75, for: sample.identity)
    XCTAssertEqual(feed.scrubber.position(for: sample, at: now), 150)
    XCTAssertTrue(feed.submit(request, at: now))
    await fulfillment(of: [sent], timeout: 2)
    track.controls?.volume = 0.32
    track.sampledAt = now.addingTimeInterval(0.25)
    feed.replace(track)
    XCTAssertEqual(feed.track?.elapsed, 40)
    XCTAssertEqual(feed.scrubber.position(for: sample, at: track.sampledAt), 150)
    track.elapsed = 150.1
    track.sampledAt = now.addingTimeInterval(0.5)
    feed.replace(track)
    XCTAssertEqual(feed.scrubber.position(for: sample, at: track.sampledAt), 150.1)
    XCTAssertTrue(feed.submit(.init(token: ticket, action: .seek(0.1))))
    feed.replace(nil)
    await Task.yield()
    XCTAssertEqual(commands, [request])
    XCTAssertFalse(feed.submit(request))
  }

  func testDesktopSingleAndPairTrackImmediatelyAndSendOnlyTheFinalMouseUp() async throws {
    for pair in [false, true] {
      let offset = Date.now.timeIntervalSince(now)
      let payload = media(at: offset, playing: !pair)
      let size = pair ? CGSize(width: 428, height: 196) : CGSize(width: 344, height: 175)
      let layout = SurfaceLayout(
        panelFrame: CGRect(origin: .zero, size: size),
        surfaceFrameInPanel: CGRect(origin: .zero, size: size), obstructionSize: nil)
      let content: TopSurfacePanelContent =
        pair
        ? .pair(payload, .init(state: .disabled, level: .expanded, revision: 1)) : .media(payload)
      let snapshot = MediaSessionSnapshot(
        session: try XCTUnwrap(payload.session), playbackState: payload.playbackState,
        subscriptionEpoch: 1, capabilityRevision: payload.capabilityRevision,
        contentRevision: payload.contentRevision)
      let player = MediaSurfacePresentation(payload: payload)
      let jump = try XCTUnwrap(player.jump(forward: true, at: now.addingTimeInterval(offset)))
      XCTAssertEqual(jump, .seek(to: 35))
      let sender = SuspendedCommandSender()
      let coordinator = MediaCommandCoordinator(sender: sender)
      coordinator.updateContext(snapshot: snapshot, isMediaActive: true)
      let first = Task { await coordinator.perform(jump) }
      await sender.waitUntilSent()
      var calls = [Double]()
      let released = expectation(description: "mouse up")
      let accepted = expectation(description: "slider release follows delayed jump")
      let panel = TopSurfacePanel(
        layout: layout, content: content,
        actions: .init(onProgressCommand: { identity, command, willSend in
          guard case .seek(let seconds) = command else { return false }
          XCTAssertTrue(identity.matches(snapshot))
          calls.append(seconds)
          released.fulfill()
          let ok = await coordinator.perform(command, willSend: willSend)
          XCTAssertTrue(ok)
          accepted.fulfill()
          return ok
        }))
      defer { panel.retire() }
      let root = try XCTUnwrap(panel.contentView)
      let input = try input(in: root, height: pair ? 24 : 26)
      XCTAssertFalse(panel.isVisible)
      let initial = try brightness(of: input, in: root, name: "Initial-\(pair)")
      input.mouseDown(with: try event(.leftMouseDown, at: 0.25, in: input))
      for n in 10...80 {
        input.mouseDragged(with: try event(.leftMouseDragged, at: Double(n) / 100, in: input))
      }
      await Task.yield()
      root.layoutSubtreeIfNeeded()
      let dragged = try brightness(of: input, in: root, name: "Drag-\(pair)")
      XCTAssertGreaterThan(dragged, initial + 0.25)
      XCTAssertTrue(calls.isEmpty)
      input.mouseUp(with: try event(.leftMouseUp, at: 0.75, in: input))
      await fulfillment(of: [released], timeout: 2)
      XCTAssertEqual(calls, [150])
      let pending = await sender.recorded
      XCTAssertEqual(pending, [jump])
      await sender.complete(with: .rejected)
      let rejected = await first.value
      XCTAssertFalse(rejected)
      await fulfillment(of: [accepted], timeout: 2)
      let sent = await sender.recorded
      XCTAssertEqual(sent, [jump, .seek(to: 150)])
      let stale = media(progress: 22, at: offset + 0.5, playing: !pair)
      panel.update(
        layout: layout,
        content:
          pair
          ? .pair(stale, .init(state: .disabled, level: .expanded, revision: 1)) : .media(stale))
      await Task.yield()
      let releasedLevel = try brightness(of: input, in: root, name: "Released-\(pair)")
      XCTAssertGreaterThan(releasedLevel, initial + 0.25)
      // A track change between down and up invalidates the original callback.
      input.mouseDown(with: try event(.leftMouseDown, at: 0.25, in: input))
      panel.update(layout: layout, content: .media(media(revision: 2)))
      input.mouseUp(with: try event(.leftMouseUp, at: 0.5, in: input))
      await Task.yield()
      XCTAssertEqual(calls, [150])
    }
  }

  func testJumpAndScrubShareTheSamePredictionUntilTheFinalTargetIsDispatched() async throws {
    let payload = media(playing: false)
    let sample = try XCTUnwrap(MediaProgressSample(payload))
    let jump = try XCTUnwrap(
      MediaSurfacePresentation(payload: payload).jump(forward: true, at: now))
    for content in [
      TopSurfacePanelContent.media(payload),
      .pair(payload, .init(state: .disabled, level: .expanded, revision: 1)),
    ] {
      let state = MediaScrubState(sample)
      let started = expectation(description: "jump")
      let ended = expectation(description: "final release")
      var sent: [Double] = []
      var continuation: CheckedContinuation<Bool, Never>?
      let actions = TopSurfaceActions(
        onMediaAction: { _ in XCTFail("A seek bypassed the progress state") },
        onProgressCommand: { identity, command, _ in
          guard case .seek(let seconds) = command else { return false }
          XCTAssertEqual(identity, sample.identity)
          sent.append(seconds)
          if sent.count == 1 {
            return await withCheckedContinuation {
              continuation = $0
              started.fulfill()
            }
          }
          ended.fulfill()
          return true
        }
      ).routingSeeks(for: content, through: state)
      actions.onMediaAction(jump)
      await fulfillment(of: [started], timeout: 2)
      XCTAssertEqual(state.position(for: sample, at: now), 35)
      actions.onMediaAction(.seek(to: 92))
      actions.onMediaAction(.seek(to: 154))
      XCTAssertEqual(state.position(for: sample, at: now), 154)
      XCTAssertEqual(sent, [35])
      continuation?.resume(returning: false)
      await fulfillment(of: [ended], timeout: 2)
      XCTAssertEqual(sent, [35, 154])
      XCTAssertEqual(state.position(for: sample, at: now), 154)
    }
  }

  func testFallbackJumpUsesDisplayedPositionThroughOldMetadataInSingleAndPair() throws {
    for playing in [false, true] {
      let payload = media(playing: playing)
      let sample = try XCTUnwrap(MediaProgressSample(payload))
      let player = MediaSurfacePresentation(payload: payload)
      for content in [
        TopSurfacePanelContent.media(payload),
        .pair(payload, .init(state: .disabled, level: .expanded, revision: 1)),
      ] {
        let state = MediaScrubState(sample)
        let actions = TopSurfaceActions(onProgressCommand: { _, _, _ in true })
          .routingSeeks(for: content, through: state)
        let forward = MediaJumpControl(
          player: player, forward: true, onAction: actions.onMediaAction, scrubber: state)
        let back = MediaJumpControl(
          player: player, forward: false, onAction: actions.onMediaAction, scrubber: state)
        let start = Date.now
        state.seek(to: 150, for: sample.identity, at: start) { true }
        let delayed = start.addingTimeInterval(0.5)
        XCTAssertEqual(forward.action(at: delayed), .seek(to: playing ? 165.5 : 165))
        XCTAssertEqual(back.action(at: delayed), .seek(to: playing ? 135.5 : 135))

        // Freeze the clock while pressing the buttons. The source still reports 20s.
        let fixed = start.addingTimeInterval(-1)
        actions.onMediaAction(try XCTUnwrap(forward.action(at: fixed)))
        XCTAssertEqual(forward.action(at: fixed), .seek(to: 180))
        actions.onMediaAction(try XCTUnwrap(forward.action(at: fixed)))
        XCTAssertEqual(back.action(at: fixed), .seek(to: 165))
        actions.onMediaAction(.seek(to: 198))
        XCTAssertEqual(forward.action(at: fixed), .seek(to: 200))
        actions.onMediaAction(.seek(to: 2))
        XCTAssertEqual(back.action(at: fixed), .seek(to: 0))
        state.receive(nil)
      }
    }
  }

  func testTwoReleasesAndThenPauseReachThePlayerInOrderEvenAfterRejection() async throws {
    let payload = media(playing: true)
    let sample = try XCTUnwrap(MediaProgressSample(payload))
    let snapshot = MediaSessionSnapshot(
      session: try XCTUnwrap(payload.session), playbackState: payload.playbackState,
      subscriptionEpoch: 1, capabilityRevision: payload.capabilityRevision,
      contentRevision: payload.contentRevision)
    for outcome in [MediaCommandDispatchResult.accepted, .rejected] {
      let second = expectation(description: "second release")
      let paused = expectation(description: "pause followed both releases")
      let sender = SuspendedCommandSender(holding: 2) { count in
        if count == 2 { second.fulfill() }
        if count == 3 { paused.fulfill() }
      }
      let coordinator = MediaCommandCoordinator(sender: sender)
      coordinator.updateContext(snapshot: snapshot, isMediaActive: true)
      let state = MediaScrubState(sample)
      let actions = TopSurfaceActions(
        onMediaAction: { action in Task { await coordinator.perform(action) } },
        onProgressCommand: { _, command, willSend in
          await coordinator.perform(command, willSend: willSend)
        }
      ).routingSeeks(for: .media(payload), through: state)
      actions.onMediaAction(.seek(to: 50))
      await sender.waitUntilSent()
      actions.onMediaAction(.seek(to: 99))
      actions.onMediaAction(.seek(to: 150))
      actions.onMediaAction(.togglePlayPause)
      await Task.yield()
      await sender.complete(with: outcome)
      await fulfillment(of: [second], timeout: 2)
      let pair = await sender.recorded
      XCTAssertEqual(pair, [.seek(to: 50), .seek(to: 150)])
      await sender.complete(with: .accepted)
      await fulfillment(of: [paused], timeout: 2)
      let sent = await sender.recorded
      XCTAssertEqual(sent, [.seek(to: 50), .seek(to: 150), .togglePlayPause])
    }
  }

  func testNativeSkipsMayConfirmTheCombinedPositionWithoutAnIntermediateSeekSample() async throws {
    for pair in [false, true] {
      for forward in [false, true] {
        func paused(_ elapsed: Double, enabled: Bool = true) -> MediaSurfacePayload {
          media(
            progress: elapsed, at: Date.now.timeIntervalSince(now), playing: false,
            enabled: enabled, nativeSkips: true)
        }
        let payload = paused(20)
        let sample = try XCTUnwrap(MediaProgressSample(payload))
        let state = MediaScrubState(sample, scheduler: TimerScheduler())
        let initial = MediaSessionSnapshot(
          session: try XCTUnwrap(payload.session), playbackState: .paused,
          subscriptionEpoch: 1, capabilityRevision: payload.capabilityRevision,
          contentRevision: payload.contentRevision)
        let waiting = expectation(description: "native skip sent")
        let ready = expectation(description: "native skip accepted")
        let sender = SuspendedCommandSender(holding: 2) { count in
          if count == 2 { waiting.fulfill() }
        }
        let coordinator = MediaCommandCoordinator(
          sender: sender,
          onPendingActionChange: { pending in
            state.receive(MediaProgressSample(paused(20, enabled: pending == nil)))
          })
        coordinator.updateContext(snapshot: initial, isMediaActive: true)
        let content: TopSurfacePanelContent =
          pair
          ? .pair(payload, .init(state: .disabled, level: .expanded, revision: 1)) : .media(payload)
        let actions = TopSurfaceActions(
          onMediaAction: { _ in XCTFail("Unexpected action") },
          onProgressCommand: { _, action, willSend in
            let accepted = await coordinator.perform(action, willSend: willSend)
            if case .seek = action { return accepted }
            ready.fulfill()
            return accepted
          }
        ).routingSeeks(for: content, through: state)
        let button = MediaJumpControl(
          player: MediaSurfacePresentation(payload: payload), forward: forward,
          onAction: actions.onMediaAction, scrubber: state)
        let action = try XCTUnwrap(button.action(at: .now))
        XCTAssertEqual(action, forward ? .skipForward(by: 15) : .skipBackward(by: 15))
        actions.onMediaAction(.seek(to: 150))
        await sender.waitUntilSent()
        actions.onMediaAction(action)
        await sender.complete(with: .accepted)
        await fulfillment(of: [waiting], timeout: 2)
        let busy = try XCTUnwrap(state.sample)
        XCTAssertFalse(busy.identity.seekable)
        XCTAssertEqual(state.position(for: busy, at: .now), 150)
        await sender.complete(with: .accepted)
        await fulfillment(of: [ready], timeout: 2)
        let sent = await sender.recorded
        XCTAssertEqual(sent, [.seek(to: 150), action])
        let enabled = try XCTUnwrap(state.sample)
        XCTAssertTrue(enabled.identity.seekable)
        XCTAssertEqual(state.position(for: enabled, at: .now), 150)
        let destination: Double = forward ? 165 : 135
        let direct = try XCTUnwrap(MediaProgressSample(paused(destination)))
        state.receive(direct)
        XCTAssertEqual(state.position(for: direct, at: .now), destination)
        let external = try XCTUnwrap(MediaProgressSample(paused(13)))
        state.receive(external)
        XCTAssertEqual(state.position(for: external, at: .now), 13)
      }
    }
  }

  func testNativeSkipRequiresFreshDataAndCountsOnlySuccessfulSteps() async throws {
    for pair in [false, true] {
      for forward in [false, true] {
        for (firstResponse, secondResponse) in [
          (MediaCommandDispatchResult.rejected, MediaCommandDispatchResult.accepted),
          (.accepted, .accepted), (.accepted, .rejected),
        ] {
          let destination: Double = forward ? 165 : 135
          let combined: Double = forward ? 180 : 120
          func snapshot(_ progress: Double) throws -> MediaSessionSnapshot {
            let value = media(
              progress: progress, at: Date.now.timeIntervalSince(now), playing: false,
              nativeSkips: true)
            return MediaSessionSnapshot(
              session: try XCTUnwrap(value.session), playbackState: .paused,
              subscriptionEpoch: 1, capabilityRevision: value.capabilityRevision,
              contentRevision: value.contentRevision)
          }
          let initial = try snapshot(20)
          let state = MediaScrubState(scheduler: TimerScheduler())
          var displayed: MediaSurfacePayload?
          let surface = SurfaceModeCoordinator(onPresentation: { output in
            guard case .media(let media) = output else {
              state.receive(nil)
              return
            }
            let expanded = MediaSurfacePayload(
              sessionID: media.sessionID, contentRevision: media.contentRevision,
              isExpanded: true, areControlsEnabled: media.areControlsEnabled,
              session: media.session,
              playbackState: media.playbackState, capabilityRevision: media.capabilityRevision)
            displayed = expanded
            state.receive(MediaProgressSample(expanded))
          })
          surface.beginMediaEpoch(1)
          surface.receiveMediaSnapshot(initial)
          let firstSent = expectation(description: "first skip sent")
          let firstDone = expectation(description: "first skip reply")
          let secondSent = expectation(description: "second skip sent")
          let secondDone = expectation(description: "second skip reply")
          let sender = SuspendedCommandSender(holding: 3) { count in
            if count == 2 { firstSent.fulfill() }
            if count == 3 { secondSent.fulfill() }
          }
          let coordinator = MediaCommandCoordinator(
            sender: sender,
            onPendingActionChange: { pending in
              surface.setMediaControlsEnabled(pending == nil)
            })
          coordinator.updateContext(snapshot: initial, isMediaActive: true)
          let payload = try XCTUnwrap(displayed)
          let content: TopSurfacePanelContent =
            pair
            ? .pair(payload, .init(state: .disabled, level: .expanded, revision: 1))
            : .media(payload)
          var replies = 0
          let actions = TopSurfaceActions(
            onMediaAction: { _ in XCTFail("Unexpected action") },
            onProgressCommand: { _, action, willSend in
              let accepted = await coordinator.perform(action, willSend: willSend)
              if case .seek = action { return accepted }
              replies += 1
              (replies == 1 ? firstDone : secondDone).fulfill()
              return accepted
            }
          ).routingSeeks(for: content, through: state)
          let skip: MediaSurfaceAction = forward ? .skipForward(by: 15) : .skipBackward(by: 15)
          func check(_ seconds: Double) throws {
            let shown = try XCTUnwrap(state.sample)
            XCTAssertEqual(state.position(for: shown, at: .now), seconds)
          }
          actions.onMediaAction(.seek(to: 150))
          await sender.waitUntilSent()
          // Both native destinations have appeared in metadata before their commands.
          surface.receiveMediaSnapshot(try snapshot(destination))
          try check(150)
          actions.onMediaAction(skip)
          await sender.complete(with: .accepted)
          await fulfillment(of: [firstSent], timeout: 2)
          try check(150)
          await sender.complete(with: firstResponse)
          await fulfillment(of: [firstDone], timeout: 2)
          try check(150)
          let expected = firstResponse == .accepted ? combined : destination
          surface.receiveMediaSnapshot(try snapshot(expected))
          try check(150)
          let stale = try snapshot(expected)
          actions.onMediaAction(skip)
          await fulfillment(of: [secondSent], timeout: 2)
          try check(150)
          surface.receiveMediaSnapshot(stale)
          try check(150)
          // The first accepted step may be confirmed while a second is pending.
          let actual = secondResponse == .accepted ? expected : destination
          let confirmed = try snapshot(actual)
          surface.receiveMediaSnapshot(confirmed)
          try check(actual)
          // A stale report can also arrive after the fresh one. The subsequent
          // ready-state publication must not promote it to the newest position.
          surface.receiveMediaSnapshot(stale)
          try check(actual)
          XCTAssertEqual(state.sample?.identity.seekable, false)
          await sender.complete(with: secondResponse)
          await fulfillment(of: [secondDone], timeout: 2)
          try check(actual)
          XCTAssertEqual(state.sample?.sampledAt, confirmed.session.progressSampleDate)
          XCTAssertEqual(state.sample?.identity.seekable, true)
          surface.receiveMediaSnapshot(try snapshot(9))
          try check(9)
          let sent = await sender.recorded
          XCTAssertEqual(sent, [.seek(to: 150), skip, skip])
        }
      }
    }
  }

  func testAcceptedPositionSurvivesPauseDisablingTheSingleAndPairControls() async throws {
    for pair in [false, true] {
      let offset = Date.now.timeIntervalSince(now)
      let payload = media(at: offset)
      func makeSnapshot(_ time: Double, playing: Bool, step: Double) throws -> MediaSessionSnapshot
      {
        let value = media(progress: time, at: offset + step, playing: playing)
        return MediaSessionSnapshot(
          session: try XCTUnwrap(value.session), playbackState: value.playbackState,
          subscriptionEpoch: 1, capabilityRevision: value.capabilityRevision,
          contentRevision: value.contentRevision)
      }
      let initial = try makeSnapshot(20, playing: true, step: 0)
      let timer = TimerScheduler()
      let state = MediaScrubState(scheduler: timer)
      let surface = SurfaceModeCoordinator(onPresentation: { output in
        guard case .media(let current) = output else {
          state.receive(nil)
          return
        }
        let expanded = MediaSurfacePayload(
          sessionID: current.sessionID, contentRevision: current.contentRevision,
          isExpanded: true, areControlsEnabled: current.areControlsEnabled,
          session: current.session,
          playbackState: current.playbackState, capabilityRevision: current.capabilityRevision)
        state.receive(MediaProgressSample(expanded))
      })
      surface.beginMediaEpoch(1)
      surface.receiveMediaSnapshot(initial)
      let paused = expectation(description: "pause sent before fresh metadata")
      let finished = expectation(description: "pause accepted")
      let sender = SuspendedCommandSender(holding: 2) { count in
        if count == 2 { paused.fulfill() }
      }
      let coordinator = MediaCommandCoordinator(
        sender: sender,
        onPendingActionChange: { pending in
          surface.setMediaControlsEnabled(pending == nil)
        })
      coordinator.updateContext(snapshot: initial, isMediaActive: true)
      let content: TopSurfacePanelContent =
        pair
        ? .pair(payload, .init(state: .disabled, level: .expanded, revision: 1)) : .media(payload)
      let actions = TopSurfaceActions(
        onMediaAction: { action in
          Task {
            _ = await coordinator.perform(action)
            finished.fulfill()
          }
        },
        onProgressCommand: { _, command, willSend in
          await coordinator.perform(command, willSend: willSend)
        }
      ).routingSeeks(for: content, through: state)
      func verify(_ enabled: Bool) throws {
        let active = try XCTUnwrap(state.sample)
        XCTAssertEqual(active.identity.seekable, enabled)
        XCTAssertEqual(state.position(for: active, at: .now), 150, accuracy: 1)
        if !enabled { XCTAssertFalse(state.seek(to: 20, for: active.identity) { true }) }
      }
      actions.onMediaAction(.seek(to: 150))
      await sender.waitUntilSent()
      actions.onMediaAction(.togglePlayPause)
      try verify(true)
      await sender.complete(with: .accepted)
      await fulfillment(of: [paused], timeout: 2)
      try verify(false)
      surface.receiveMediaSnapshot(try makeSnapshot(21, playing: true, step: 0.1))
      try verify(false)
      surface.receiveMediaSnapshot(try makeSnapshot(21, playing: false, step: 0.2))
      try verify(false)
      await sender.complete(with: .accepted)
      await fulfillment(of: [finished], timeout: 2)
      try verify(true)
      surface.receiveMediaSnapshot(try makeSnapshot(150, playing: false, step: 0.3))
      try verify(true)
      surface.receiveMediaSnapshot(try makeSnapshot(7, playing: false, step: 0.5))
      let valid = try XCTUnwrap(state.sample)
      XCTAssertEqual(state.position(for: valid, at: .now), 7)
    }
  }

  func testAcceptedPositionExpiresWhileControlsAreBusyAndNeverOutlivesSeekSupport() async throws {
    let sample = try XCTUnwrap(MediaProgressSample(media(playing: false)))
    for revoke in [true, false] {
      let timer = TimerScheduler()
      let state = MediaScrubState(sample, scheduler: timer)
      let completed = expectation(description: "accepted release")
      state.seek(to: 150, for: sample.identity, at: now) {
        completed.fulfill()
        return true
      }
      await fulfillment(of: [completed], timeout: 2)
      let busy = try XCTUnwrap(
        MediaProgressSample(media(progress: 21, at: 0.2, playing: false, enabled: false)))
      state.receive(busy)
      XCTAssertEqual(state.position(for: busy, at: now), 150)
      if revoke {
        let unsupported = try XCTUnwrap(
          MediaProgressSample(
            media(progress: 21, at: 0.3, playing: false, enabled: false, supportsSeek: false)))
        state.receive(unsupported)
        XCTAssertEqual(state.position(for: unsupported, at: now), 21)
      } else {
        timer.fire()
        XCTAssertEqual(state.position(for: busy, at: now), 21)
      }
    }
  }

  func testEarlierClockCannotReplaceFreshProgressWhenInputEligibilityChanges() throws {
    let current = try XCTUnwrap(MediaProgressSample(media(progress: 150, at: 10, playing: false)))
    let state = MediaScrubState(current)
    for enabled in [false, true, false, true] {
      let repeated = try XCTUnwrap(
        MediaProgressSample(
          media(progress: 30, at: 2, playing: false, enabled: enabled)))
      state.receive(repeated)
      XCTAssertEqual(state.sample?.identity.seekable, enabled)
      XCTAssertEqual(state.sample?.sampledAt, current.sampledAt)
      XCTAssertEqual(state.position(for: repeated, at: now), 150)
      state.preview(0.4, for: repeated.identity)
      XCTAssertEqual(state.draft, enabled ? 0.4 : nil)
    }
    let revoked = try XCTUnwrap(
      MediaProgressSample(
        media(progress: 31, at: 3, playing: false, supportsSeek: false)))
    state.receive(revoked)
    XCTAssertEqual(state.position(for: revoked, at: now), 150)
    XCTAssertNil(state.draft)
    XCTAssertFalse(state.seek(to: 17, for: current.identity) { true })
    let fresh = try XCTUnwrap(MediaProgressSample(media(progress: 17, at: 11, playing: false)))
    state.receive(fresh)
    XCTAssertEqual(state.position(for: fresh, at: now), 17)
    let replacement = try XCTUnwrap(
      MediaProgressSample(
        media(progress: 45, at: 1, playing: false, revision: 2)))
    state.receive(replacement)
    XCTAssertEqual(state.position(for: replacement, at: now), 45)
  }

  func testRetiredPanelCancelsItsSeekWaitingBehindAnotherPanel() async throws {
    let payload = media(playing: false)
    let sample = try XCTUnwrap(MediaProgressSample(payload))
    let snapshot = MediaSessionSnapshot(
      session: try XCTUnwrap(payload.session), playbackState: payload.playbackState,
      subscriptionEpoch: 1, capabilityRevision: payload.capabilityRevision,
      contentRevision: payload.contentRevision)
    let sender = SuspendedCommandSender()
    let coordinator = MediaCommandCoordinator(sender: sender)
    coordinator.updateContext(snapshot: snapshot, isMediaActive: true)
    let first = Task { await coordinator.perform(.seek(to: 40)) }
    await sender.waitUntilSent()
    let state = MediaScrubState(sample)
    let started = expectation(description: "waiting for first window")
    let finished = expectation(description: "stale request discarded")
    state.seek(to: 91, for: sample.identity) {
      started.fulfill()
      let result = await coordinator.perform(.seek(to: 91))
      finished.fulfill()
      return result
    }
    await fulfillment(of: [started], timeout: 2)
    state.receive(nil)
    state.receive(sample)
    await sender.complete(with: .accepted)
    _ = await first.value
    await fulfillment(of: [finished], timeout: 2)
    let latest = expectation(description: "current window")
    state.seek(to: 132, for: sample.identity) {
      let ok = await coordinator.perform(.seek(to: 132))
      latest.fulfill()
      return ok
    }
    await fulfillment(of: [latest], timeout: 2)
    let sent = await sender.recorded
    XCTAssertEqual(sent, [.seek(to: 40), .seek(to: 132)])
  }

  func testSeparateLockCardTimeLabelsStayAtReleaseThroughOldSamples() async throws {
    var track = IslandLockTrack(
      title: "Sample", duration: 200, elapsed: 40, sampledAt: now, playing: false,
      controls: .example())
    let receipt = expectation(description: "accepted")
    let feed = IslandLockTrackFeed(track) { request in
      XCTAssertEqual(request.action, .seek(0.75))
      receipt.fulfill()
      return true
    }
    let layout = IslandLockControlLayout(size: CGSize(width: 376, height: 222), volume: true)
    let card = NSHostingView(
      rootView: IslandLockInteractiveCard(
        feed: feed, material: .clear, layout: layout, separateControls: true))
    card.frame = CGRect(origin: .zero, size: layout.size)
    let panel = IslandLockPanel(
      screenFrame: CGRect(x: 0, y: 0, width: 1200, height: 900), preview: true)
    defer { panel.clear() }
    panel.prepareControl(.seek, feed: feed, frame: layout.rect(.seek)) { true }
    panel.refreshInput()
    let input = try input(in: XCTUnwrap(panel.contentView), height: 24)

    func pixels() throws -> Data {
      card.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
      card.cacheDisplay(in: card.bounds, to: bitmap)
      return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
    let initial = try pixels()
    input.mouseDown(with: try event(.leftMouseDown, at: 0.75, in: input))
    await Task.yield()
    let dragging = try pixels()
    XCTAssertNotEqual(initial, dragging)
    input.mouseUp(with: try event(.leftMouseUp, at: 0.75, in: input))
    await fulfillment(of: [receipt], timeout: 2)
    track.elapsed = 41
    track.sampledAt = now.addingTimeInterval(0.25)
    feed.replace(track)
    await Task.yield()
    XCTAssertEqual(try pixels(), dragging)
    XCTAssertEqual(feed.track?.elapsed, 41)
  }

  func testRightToLeftSliderUsesTheSameLeadingEdgeForTrackingAndPlayback() throws {
    var draft: Double?
    var release: Double?
    let host = NSHostingView(
      rootView: MediaScrubBar(
        style: .single, fraction: 0.25, editing: false, enabled: true,
        preview: { draft = $0 }, submit: { release = $0 }
      ).environment(\.layoutDirection, .rightToLeft))
    let panel = NSPanel(
      contentRect: CGRect(x: 0, y: 0, width: 200, height: 26),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.contentView = host
    defer { panel.contentView = nil }
    let input = try input(in: host, height: 26)
    input.mouseDown(with: try event(.leftMouseDown, at: 0.75, in: input))
    XCTAssertEqual(draft, 0.25)
    input.mouseUp(with: try event(.leftMouseUp, at: 0.125, in: input))
    XCTAssertEqual(release, 0.875)
  }

  func testLockPreviewTapsDragsOutsideAndCancellationsUseOnlySyntheticData() throws {
    let feed = IslandLockTrackFeed.demo(
      .init(title: "Sample", duration: 200, elapsed: 40, sampledAt: now, playing: false))
    let frame = CGRect(x: 10, y: 10, width: 316, height: 24)
    let panel = IslandLockPanel(
      screenFrame: CGRect(x: 0, y: 0, width: 1200, height: 900), preview: true)
    defer { panel.clear() }
    var allowed = true
    panel.prepareControl(.seek, feed: feed, frame: frame) { allowed }
    panel.refreshInput()
    let input = try input(in: XCTUnwrap(panel.contentView), height: 24)
    XCTAssertFalse(panel.isVisible)
    var changes = 0
    feed.onSampleChange = { changes += 1 }
    input.mouseDown(with: try event(.leftMouseDown, at: 0.75, in: input))
    XCTAssertEqual(feed.scrubber.draft, 0.75)
    input.mouseDragged(with: try event(.leftMouseDragged, at: -0.1, in: input))
    XCTAssertEqual(feed.scrubber.draft, 0)
    input.mouseDragged(with: try event(.leftMouseDragged, at: 1.5, in: input))
    XCTAssertEqual(feed.scrubber.draft, 1)
    XCTAssertEqual(feed.track?.elapsed, 40)
    input.mouseUp(with: try event(.leftMouseUp, at: 0.5, in: input))
    XCTAssertNil(feed.scrubber.draft)
    XCTAssertEqual(feed.track?.elapsed, 100)
    input.mouseDown(with: try event(.leftMouseDown, at: 0.125, in: input))
    input.mouseUp(with: try event(.leftMouseUp, at: 0.125, in: input))
    XCTAssertEqual(feed.track?.elapsed, 25)
    input.mouseDown(with: try event(.leftMouseDown, at: 1, in: input))
    input.cancelOperation(nil)
    input.mouseUp(with: try event(.leftMouseUp, at: 1, in: input))
    XCTAssertEqual(feed.track?.elapsed, 25)
    input.mouseDown(with: try event(.leftMouseDown, at: 0.75, in: input))
    allowed = false
    input.mouseUp(with: try event(.leftMouseUp, at: 0.75, in: input))
    XCTAssertEqual(feed.track?.elapsed, 25)
    let displayed = try XCTUnwrap(feed.scrubber.sample)
    XCTAssertEqual(feed.scrubber.position(for: displayed, at: now), 25)
    XCTAssertEqual(changes, 2)
  }

  private func brightness(of input: NSView, in root: NSView, name: String) throws -> CGFloat {
    root.layoutSubtreeIfNeeded()
    root.displayIfNeeded()
    let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
    root.cacheDisplay(in: root.bounds, to: bitmap)
    let attachment = XCTAttachment(
      image: NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: root.bounds.size))
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let center = input.convert(CGPoint(x: input.bounds.midX, y: input.bounds.midY), to: root)
    let x = Int(center.x * CGFloat(bitmap.pixelsWide) / root.bounds.width)
    let y = Int((root.bounds.height - center.y) * CGFloat(bitmap.pixelsHigh) / root.bounds.height)
    return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
      .brightnessComponent
  }

  private func input(in root: NSView, height: CGFloat) throws -> MediaScrubInput.Input {
    func find(_ view: NSView) -> MediaScrubInput.Input? {
      if let input = view as? MediaScrubInput.Input { return input }
      return view.subviews.lazy.compactMap { find($0) }.first
    }
    root.layoutSubtreeIfNeeded()
    let input = try XCTUnwrap(find(root))
    XCTAssertTrue(input.acceptsFirstMouse(for: nil))
    XCTAssertEqual(input.bounds.height, height, accuracy: 0.01)
    for y in [1.0, height - 1] {
      let point = input.convert(CGPoint(x: input.bounds.midX, y: y), to: root)
      XCTAssertTrue(
        root.hitTest(point) === input,
        "Expected slider at \(point), got \(String(describing: root.hitTest(point)))")
    }
    return input
  }

  /// Direct invocation only. No window is ordered, and no system event is posted.
  private func event(_ type: NSEvent.EventType, at fraction: Double, in input: NSView) throws
    -> NSEvent
  {
    let point = input.convert(
      CGPoint(x: fraction * input.bounds.width, y: input.bounds.midY), to: nil)
    return try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: input.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }

  @MainActor
  private final class TimerScheduler: AppTimerScheduling {
    private final class Timer: AppTimerCancellation {
      var action: (() -> Void)?
      func cancel() { action = nil }
    }
    private let timer = Timer()
    func schedule(after _: TimeInterval, action: @escaping @MainActor () -> Void)
      -> any AppTimerCancellation
    {
      timer.action = action
      return timer
    }
    func fire() { timer.action?() }
  }
}
