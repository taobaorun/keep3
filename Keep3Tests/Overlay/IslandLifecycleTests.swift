import AppKit
import XCTest

@testable import Keep3

@MainActor
final class IslandLifecycleTests: XCTestCase {
  private let date = Date(timeIntervalSince1970: 1_900_000_000)

  private func event(_ id: String, in seconds: TimeInterval = 360, travel: Bool = false)
    -> CalendarEvent
  {
    CalendarEvent(
      id: id, title: "Design", startDate: date.addingTimeInterval(seconds),
      endDate: date.addingTimeInterval(seconds + 1200), isAllDay: false,
      destination: travel ? .init(latitude: 40, longitude: 12) : nil)
  }

  func testSixthMeetingParticipatesInPlanningBeforeDepartureCanBeSent() async throws {
    let calendar = AgendaFixture()
    let clock = date
    let controller = CalendarSessionCoordinator(provider: calendar, now: { clock })
    let route = RouteFixture()
    let journey = IslandJourney(provider: route, clock: TimerFixture())
    var options = IslandOptions()
    options.calendarPeek = false
    options.departureReminder = true
    options.estimateTravel = true
    options.travelMinutes = 40
    options.departureBufferMinutes = 0
    controller.setPolicy(.init(options: options))
    let link = try XCTUnwrap(MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij")))
    let online = (0..<5).map { i in
      CalendarEvent(
        id: "online-\(i)", title: "Meeting",
        startDate: clock.addingTimeInterval(Double(i + 1) * 60),
        endDate: clock.addingTimeInterval(1800), isAllDay: false, meeting: link)
    }
    let trip = CalendarEvent(
      id: "sixth", title: "Offline", startDate: clock.addingTimeInterval(1800),
      endDate: clock.addingTimeInterval(3600), isAllDay: false,
      destination: .init(latitude: 40, longitude: 12))
    calendar.events = online + [trip]
    controller.setEnabled(true)
    for _ in 0..<50 where controller.alertEvents.count < 6 {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(controller.compactEvents.map(\.id), online.map(\.id))
    let events = controller.prepareAlerts(journey: journey, options: options)
    XCTAssertEqual(events.count, 6)
    XCTAssertEqual(journey.pending, [trip.occurrence])
    var plan = CalendarAlertPlan()
    func next(_ delay: Double) -> IslandNotice? {
      plan.evaluate(
        events: events, now: clock.addingTimeInterval(delay), options: options,
        travelTime: journey.estimates, pendingRoutes: journey.pending
      ).notice
    }
    XCTAssertNil(next(0))
    let complete = try XCTUnwrap(route.calls.first)
    complete(1200)
    XCTAssertNil(next(598))
    XCTAssertEqual(next(600), .departure(trip))
    XCTAssertNil(next(602))
    controller.setEnabled(false)
    XCTAssertTrue(controller.prepareAlerts(journey: journey, options: options).isEmpty)
    XCTAssertTrue(journey.estimates.isEmpty)
  }

  func testRestorationIndependentOfExpandSetting() {
    var options = IslandOptions()
    options.swipeToToggle = false
    for title in [true, false] {
      let nav = SurfaceNavigationCoordinator(showsFocusTitle: title)
      nav.setAvailability(true, for: .priorities)
      nav.beginMediaSession("music")
      nav.setLevel(.compact)
      nav.dismissActivity()
      XCTAssertEqual(nav.state.level, title ? .compact : .hardware)
      XCTAssertTrue(
        options.permits(
          .advanceDepth, level: nav.state.level, canCycle: true,
          capabilities: [], canRestore: nav.canRestoreActivity))
      XCTAssertTrue(nav.restoreActivity())
      XCTAssertEqual(nav.state.selectedComponent, .media)
      XCTAssertFalse(
        options.permits(
          .advanceDepth, level: .compact, canCycle: true,
          capabilities: [], canRestore: nav.canRestoreActivity))
    }
  }

  func testOnlyRenderedStandalonePlayingWaveformGetsAudio() throws {
    var render = IslandRenderOptions()
    render.preferences.useLiveAudio = true
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "track",
          sourceBundleIdentifier: "test.music", title: "Title", artist: nil, duration: nil,
          progress: nil,
          capabilities: ["playPause"])))
    let track = MediaSurfacePayload(
      sessionID: "track", contentRevision: 1, isExpanded: false,
      areControlsEnabled: true, session: session, playbackState: .playing)
    let player = TopSurfacePanelContent.media(track)
    let pair = TopSurfacePanelContent.pair(
      track, .init(state: .loading, level: .expanded, revision: 1))
    let notice = TopSurfacePanelContent.notice(.brightness(50))
    XCTAssertEqual(
      player.audioSource(render: render, visible: true, reducedMotion: false), "test.music")
    for other in [pair, notice] {
      XCTAssertNil(other.audioSource(render: render, visible: true, reducedMotion: false))
    }
    XCTAssertNil(player.audioSource(render: render, visible: false, reducedMotion: false))
    XCTAssertNil(player.audioSource(render: render, visible: true, reducedMotion: true))
    render.preferences.focusInsteadOfWaveform = true
    render.focused = true
    XCTAssertNil(player.audioSource(render: render, visible: true, reducedMotion: false))
    render.focused = false
    XCTAssertNotNil(player.audioSource(render: render, visible: true, reducedMotion: false))
    render.preferences.useLiveAudio = false
    XCTAssertNil(player.audioSource(render: render, visible: true, reducedMotion: false))
  }

  func testRouteInputIsNotEvaluatedWithoutBothSwitchesOrForExcludedCalendars() {
    var reads = 0
    var options = IslandOptions()
    func destination(_ eligible: Bool = true) -> CalendarDestination? {
      CalendarReadPolicy(options: options).destination(for: "home", eligible: eligible) {
        reads += 1
        return .init(latitude: 0, longitude: 0)
      }
    }
    XCTAssertNil(destination())
    options.estimateTravel = true
    XCTAssertNil(destination())
    options.departureReminder = true
    options.calendarVisibility["home"] = .expanded
    XCTAssertNil(destination())
    options.calendarVisibility["home"] = .hidden
    XCTAssertNil(destination())
    options.calendarVisibility["home"] = .both
    XCTAssertNil(destination(false))
    XCTAssertEqual(reads, 0)
    XCTAssertNotNil(destination())
    XCTAssertEqual(reads, 1)
  }

  func testDepartureWinsOverEarlierPreviewAndOnlyDeliveredItemsAreDeduplicated() {
    var options = IslandOptions()
    options.departureReminder = true
    var plan = CalendarAlertPlan()
    let events = [event("one"), event("trip", travel: true), event("more", travel: true)]
    let blocked = plan.evaluate(
      events: events, now: date, options: options, deliver: { _ in false })
    XCTAssertNil(blocked.notice)
    XCTAssertNotNil(blocked.retry)
    XCTAssertTrue(plan.shown.isEmpty)
    var received: [IslandNotice] = []
    for i in 0..<6 {
      let result = plan.evaluate(
        events: events, now: date.addingTimeInterval(Double(i) * 10),
        options: options)
      if let notice = result.notice { received.append(notice) }
      if i < 4 { XCTAssertNotNil(result.retry) }
    }
    XCTAssertEqual(
      received,
      [
        .departure(events[1]), .departure(events[2]),
        .calendar(events[0]), .calendar(events[1]), .calendar(events[2]),
      ])
  }

  func testExitDuringNoticeClearsHardwarePreviewAndDoesNotPinSelection() {
    let nav = SurfaceNavigationCoordinator(showsFocusTitle: false)
    nav.setAvailability(true, for: .priorities)
    nav.setHovering(true)
    XCTAssertTrue(nav.state.isHoverPreviewed)
    let timeline = IslandTimeline {}
    timeline.present(.focus(true), options: .init())
    nav.setHovering(false, collapseExpansion: false)
    timeline.clear()
    XCTAssertFalse(nav.state.isHovering)
    XCTAssertEqual(nav.state.effectiveLevel, .hardware)
    nav.setAvailability(true, for: .calendar)
    nav.chooseRestingActivity(options: .init(), playing: false, calendarActive: true)
    XCTAssertEqual(nav.state.selectedComponent, .calendar)
  }

  func testFloatingEdgeUsesPhysicalDisplayTopWithMenuBar() {
    let display = DisplayDescriptor(
      frame: .init(x: -1920, y: 82, width: 1920, height: 1080),
      visibleFrame: .init(x: -1920, y: 82, width: 1920, height: 1055),
      safeAreaInsets: .zero, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
    let layout = DisplayGeometry(descriptor: display).layout(level: .compact)
    let edge = layout.topEdge(at: display.frame.maxY)
    XCTAssertEqual(edge.maxY, 1162)
    XCTAssertEqual(edge.midX, -960)
    XCTAssertEqual(edge.height, 2.5)
    XCTAssertFalse(layout.scrollFrameInScreen.intersects(edge))
    XCTAssertTrue(layout.containsEdge(CGPoint(x: -960, y: 1161.5), screenTop: 1162))
    XCTAssertFalse(layout.containsEdge(CGPoint(x: -960, y: 1158), screenTop: 1162))
  }

  func testLockDeviceIsActualOutputOnly() {
    var options = IslandOptions()
    options.lockWidgets = true
    options.lockDevices = true
    var state = IslandSystemState(headset: .init(name: "Other headset", charge: 80))
    func summary() -> IslandLockSummary? {
      .make(options: options, status: state, nowPlaying: nil, nextStart: nil, weather: nil)
    }
    XCTAssertNil(summary())
    state.output = .init(
      device: 1, name: "Current output", volume: 0.5, muted: false,
      adjustable: true, wireless: false)
    XCTAssertEqual(summary()?.items.map(\.text), ["Current output"])
  }

  func testPendingRouteDefersOnlyItsDepartureUntilArrivalOrTimeout() {
    var options = IslandOptions()
    options.estimateTravel = true
    options.departureReminder = true
    options.travelMinutes = 90
    options.departureBufferMinutes = 10
    options.calendarPeek = false
    let clock = TimerFixture()
    let provider = RouteFixture()
    let journey = IslandJourney(provider: provider, clock: clock)
    let first = event("route", in: 3600, travel: true)
    let second = CalendarEvent(
      id: "manual", title: "No map pin", startDate: date.addingTimeInterval(3800),
      endDate: date.addingTimeInterval(6000), isAllDay: false, hasDestination: true)
    let events = [first, second]
    var plan = CalendarAlertPlan()
    func check(_ seconds: TimeInterval) -> IslandNotice? {
      plan.evaluate(
        events: events, now: date.addingTimeInterval(seconds), options: options,
        travelTime: journey.estimates, pendingRoutes: journey.pending
      ).notice
    }
    journey.plan(events: events, options: options, now: date)
    XCTAssertEqual(journey.pending, [first.occurrence])
    XCTAssertEqual(check(0), .departure(second))
    XCTAssertNil(check(1))
    provider.calls[0](600)
    XCTAssertTrue(journey.pending.isEmpty)
    XCTAssertNil(check(2))
    journey.plan(events: events, options: options, now: date.addingTimeInterval(901))
    XCTAssertNil(check(902))
    provider.calls[1](600)
    XCTAssertNil(check(2399))
    XCTAssertEqual(check(2400), .departure(first))
    XCTAssertNil(check(2500))

    var timeoutPlan = CalendarAlertPlan()
    journey.plan(events: events, options: options, now: date.addingTimeInterval(1900))
    XCTAssertNil(
      timeoutPlan.evaluate(
        events: [first], now: date, options: options,
        pendingRoutes: journey.pending
      ).notice)
    clock.callbacks.last?()
    XCTAssertTrue(journey.pending.isEmpty)
    XCTAssertEqual(
      timeoutPlan.evaluate(
        events: [first], now: date, options: options,
        pendingRoutes: journey.pending
      ).notice, .departure(first))
    provider.calls[2](120)
    XCTAssertTrue(journey.estimates.isEmpty)
  }

  func testTwoRoutesWaitForTheirOwnEstimatesWhileManualEventCanLeave() {
    var options = IslandOptions()
    options.estimateTravel = true
    options.departureReminder = true
    options.travelMinutes = 90
    options.departureBufferMinutes = 10
    options.calendarPeek = false
    let first = event("A", in: 3600, travel: true)
    let second = event("B", in: 3900, travel: true)
    let manual = CalendarEvent(
      id: "noPin", title: "No coordinate", startDate: date.addingTimeInterval(4200),
      endDate: date.addingTimeInterval(6000), isAllDay: false, hasDestination: true)
    let events = [first, second, manual]
    for outcome in ["success", "error", "timeout"] {
      let clock = TimerFixture()
      let provider = RouteFixture()
      let journey = IslandJourney(provider: provider, clock: clock)
      var plan = CalendarAlertPlan()
      func check(_ seconds: TimeInterval) -> IslandNotice? {
        plan.evaluate(
          events: events, now: date.addingTimeInterval(seconds), options: options,
          travelTime: journey.estimates, pendingRoutes: journey.pending
        ).notice
      }
      journey.plan(events: events, options: options, now: date)
      XCTAssertEqual(provider.calls.count, 1)
      XCTAssertEqual(check(0), .departure(manual))
      XCTAssertNil(check(1))
      provider.calls[0](600)
      journey.plan(events: events, options: options, now: date.addingTimeInterval(2))
      XCTAssertEqual(provider.calls.count, 2)
      guard provider.calls.count == 2 else { continue }
      XCTAssertNil(check(3))
      clock.callbacks[0]()
      provider.calls[0](8600)
      XCTAssertNil(check(4))
      if outcome == "success" {
        provider.calls[1](600)
        XCTAssertNil(check(5))
      } else {
        if outcome == "error" { provider.calls[1](nil) } else { clock.callbacks[1]() }
        XCTAssertEqual(check(30), .departure(second))
        provider.calls[1](600)
        XCTAssertNil(journey.estimates[second.occurrence])
      }
      XCTAssertEqual(journey.estimates[first.occurrence], 600)
      XCTAssertNil(check(2399))
      XCTAssertEqual(check(2400), .departure(first))
      XCTAssertNil(check(2699))
      XCTAssertEqual(check(2700), outcome == "success" ? .departure(second) : nil)
      XCTAssertNil(check(2800))
    }
  }

  func testRouteQueueReconcilesReentrantRefreshChangesAndCancellation() {
    let provider = RouteFixture()
    let clock = TimerFixture()
    let journey = IslandJourney(provider: provider, clock: clock)
    let first = event("A", in: 3600, travel: true)
    let second = event("B", in: 3900, travel: true)
    let third = event("C", in: 4200, travel: true)
    let start = date
    var options = IslandOptions()
    options.departureReminder = true
    options.estimateTravel = true
    let original = options
    var updates = 0
    journey.onUpdate = { [weak journey] _ in
      updates += 1
      if updates == 1 {
        journey?.plan(events: [first, third], options: original, now: start.addingTimeInterval(3))
      } else {
        journey?.stop()
      }
    }
    journey.plan(events: [first, second], options: options, now: date)
    XCTAssertEqual(journey.pending, [first.occurrence, second.occurrence])
    provider.calls[0](300)
    XCTAssertEqual(provider.calls.count, 2)
    XCTAssertEqual(journey.estimates, [first.occurrence: 300])
    XCTAssertEqual(journey.pending, [third.occurrence])
    options.transport = .walk
    journey.plan(events: [first, third], options: options, now: start.addingTimeInterval(4))
    XCTAssertEqual(provider.calls.count, 3)
    XCTAssertTrue(journey.estimates.isEmpty)
    XCTAssertEqual(journey.pending, [first.occurrence, third.occurrence])
    provider.calls[1](800)
    clock.callbacks[1]()
    XCTAssertEqual(updates, 1)
    XCTAssertTrue(journey.estimates.isEmpty)
    provider.calls[2](120)
    XCTAssertTrue(journey.pending.isEmpty)
    XCTAssertTrue(journey.estimates.isEmpty)
    XCTAssertEqual(updates, 2)
    XCTAssertEqual(provider.calls.count, 3)
  }

  func testNoticeHistorySurvivesTemporaryExclusionFromFiveRowsUntilOccurrenceExpires() {
    var options = IslandOptions()
    options.departureReminder = true
    options.calendarPeek = true
    let original = event("meeting", in: 360, travel: true)
    let rescheduled = event("meeting", in: 420, travel: true)
    let earlier = (1...5).map { event("earlier-\($0)", in: Double($0) * 60) }
    var plan = CalendarAlertPlan()
    func evaluate(_ events: [CalendarEvent], at offset: TimeInterval) -> IslandNotice? {
      let now = date.addingTimeInterval(offset)
      let selected = CalendarSessionCoordinator.relevantEvents(
        events, from: now, through: date.addingTimeInterval(86_400))
      return plan.evaluate(events: selected, now: now, options: options).notice
    }
    XCTAssertEqual(evaluate([original], at: 0), .departure(original))
    XCTAssertEqual(evaluate([original], at: 1), .calendar(original))
    _ = evaluate(earlier + [original], at: 2)
    XCTAssertNil(evaluate([original], at: 3))
    XCTAssertNil(evaluate([original], at: 4))
    XCTAssertEqual(evaluate([rescheduled], at: 5), .departure(rescheduled))
    XCTAssertEqual(evaluate([rescheduled], at: 6), .calendar(rescheduled))
    XCTAssertNil(evaluate([], at: 1800))
    XCTAssertTrue(plan.shown.isEmpty)
  }

  func testPhysicalDismissRestoresPrivateRestingLevelAndMediaStillWorks() {
    let nav = SurfaceNavigationCoordinator(showsFocusTitle: false)
    nav.setAvailability(true, for: .priorities)
    nav.setHovering(true)
    nav.setLevel(.expanded, cause: .pointer)
    nav.dismissExpansion(fromSwipe: true)
    XCTAssertEqual(nav.state.effectiveLevel, .hardware)
    XCTAssertNotEqual(nav.state.transitionCause, .gesture)
    nav.beginMediaSession("active player")
    XCTAssertEqual(nav.state.effectiveLevel, .compact)
    nav.endMediaSession("active player")
    XCTAssertEqual(nav.state.effectiveLevel, .hardware)
  }

  func testReplacedJourneyTimeoutAndStopRejectStaleResults() {
    let provider = RouteFixture()
    let timer = TimerFixture()
    let source = IslandJourney(provider: provider, clock: timer)
    var status = [String]()
    source.onUpdate = { status.append($0) }
    let first = event("a", travel: true)
    let second = event("b", travel: true)
    var options = IslandOptions()
    options.departureReminder = true
    source.plan(events: [first], options: options, now: date)
    XCTAssertTrue(provider.calls.isEmpty)
    options.estimateTravel = true
    source.plan(events: [first], options: options, now: date)
    source.plan(events: [second], options: options, now: date)
    XCTAssertEqual(provider.calls.count, 2)
    timer.callbacks[0]()
    provider.calls[0](730)
    XCTAssertTrue(source.estimates.isEmpty)
    provider.calls[1](840)
    XCTAssertEqual(source.estimates[second.occurrence], 840)
    timer.callbacks[1]()
    XCTAssertEqual(status.count, 1)
    source.plan(events: [first], options: options, now: date)
    timer.callbacks[2]()
    provider.calls[2](900)
    XCTAssertEqual(status.count, 2)
    XCTAssertTrue(source.estimates.isEmpty)
    source.plan(events: [second], options: options, now: date)
    source.stop()
    provider.calls[3](600)
    XCTAssertEqual(status.count, 2)
    XCTAssertTrue(source.estimates.isEmpty)
  }

  func testForecastLateCityAndDisabledResultCannotResurface() async throws {
    let pending = DeferredForecast()
    let model = IslandForecastSource { city in try await pending.load(city) }
    var values = [String]()
    model.onUpdate = { text, _ in if let text { values.append(text) } }
    var options = IslandOptions()
    options.weatherEnabled = true
    options.weatherCity = "One"
    model.configure(options)
    try await waitUntil { await pending.has("One") }
    options.weatherCity = "Two"
    model.configure(options)
    try await waitUntil { await pending.has("Two") }
    await pending.finish("One")
    await pending.finish("Two")
    try await waitUntil { !values.isEmpty }
    XCTAssertEqual(values, ["Two  20°  晴"])
    options.weatherCity = "Three"
    model.configure(options)
    try await waitUntil { await pending.has("Three") }
    options.weatherEnabled = false
    model.configure(options)
    await pending.finish("Three")
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(values.count, 1)
    model.stop()
  }

  @available(macOS 14.2, *)
  func testLateAudioSetupAfterReplacementAndDisableIsDiscarded() async throws {
    let tap = DeferredTap()
    let model = PlayerSpectrum(session: tap)
    var meters: [IslandAudioMeter] = []
    model.onUpdate = { meter, _ in if let meter { meters.append(meter) } }
    model.connect(to: 22)
    try await waitUntil { await tap.has(22) }
    model.connect(to: 23)
    try await waitUntil { await tap.has(23) }
    await tap.finish(22)
    await tap.finish(23)
    try await waitUntil { meters.count == 1 }
    model.connect(to: 24)
    try await waitUntil { await tap.has(24) }
    model.stop()
    try await waitUntil { await tap.stopped }
    await tap.finish(24)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(meters.count, 1)
  }

  private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !(await condition()) {
      if ContinuousClock.now > deadline { throw WaitError.timeout }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
  private enum WaitError: Error { case timeout }
}

@MainActor
private final class RouteFixture: IslandRouteRequesting {
  var calls: [@MainActor (TimeInterval?) -> Void] = []
  func calculate(_ trip: IslandTrip, completion: @escaping @MainActor (TimeInterval?) -> Void) {
    calls.append(completion)
  }
  func cancel() {}
}

@MainActor
private final class TimerFixture: AppTimerScheduling {
  private final class Token: AppTimerCancellation { func cancel() {} }
  var callbacks: [@MainActor () -> Void] = []
  func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
    -> any AppTimerCancellation
  {
    callbacks.append(action)
    return Token()
  }
}

private actor DeferredForecast {
  private var waiting: [String: CheckedContinuation<IslandForecast, any Error>] = [:]
  func load(_ city: String) async throws -> IslandForecast {
    try await withCheckedThrowingContinuation { waiting[city] = $0 }
  }
  func has(_ city: String) -> Bool { waiting[city] != nil }
  func finish(_ city: String) {
    waiting.removeValue(forKey: city)?.resume(
      returning: IslandForecast(
        city: city, temperature: 20, code: 0, sunrise: nil, sunset: nil, rain: nil))
  }
}

private actor DeferredTap: PlayerTapConfiguring {
  private var waiting: [pid_t: CheckedContinuation<Bool, Never>] = [:]
  private(set) var stopped = false
  func configure(pid: pid_t?, meter: IslandAudioMeter?, generation: UInt64) async -> Bool {
    guard let pid else {
      stopped = true
      return true
    }
    return await withCheckedContinuation { waiting[pid] = $0 }
  }
  func has(_ pid: pid_t) -> Bool { waiting[pid] != nil }
  func finish(_ pid: pid_t) { waiting.removeValue(forKey: pid)?.resume(returning: true) }
}
