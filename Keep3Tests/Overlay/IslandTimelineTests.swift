import Foundation
import XCTest

@testable import Keep3

@MainActor
private final class UnreliableIslandClock: AppTimerScheduling {
  private final class Token: AppTimerCancellation { func cancel() {} }
  var calls: [@MainActor () -> Void] = []
  var intervals: [TimeInterval] = []
  func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
    -> any AppTimerCancellation
  {
    intervals.append(delay)
    calls.append(action)
    return Token()
  }
}

@MainActor
final class IslandTimelineTests: XCTestCase {
  func testOlderExpirationCannotDismissIdenticalNewerVolume() {
    let clock = UnreliableIslandClock()
    var count = 0
    let timeline = IslandTimeline(scheduler: clock) { count += 1 }
    let notice = IslandNotice.volume(level: 65, muted: false)
    timeline.present(notice, options: IslandOptions())
    timeline.present(notice, options: IslandOptions())
    clock.calls[0]()
    XCTAssertEqual(timeline.notice, notice)
    XCTAssertEqual(clock.intervals, [1.5, 1.5])
    clock.calls[1]()
    XCTAssertNil(timeline.notice)
    XCTAssertEqual(count, 3)
  }

  func testVerifiedMeetingReturnWaitsForTheLastHUDAndIsConsumedOnlyOnce() async throws {
    let clock = UnreliableIslandClock()
    let priority = UUID()
    var date = Date(timeIntervalSince1970: 1_900_000_000)
    let event = CalendarEvent(
      id: "meeting", title: "Planning", startDate: date, endDate: date.addingTimeInterval(900),
      isAllDay: false)
    let provider = AgendaFixture()
    provider.events = [event]
    let calendar = CalendarSessionCoordinator(provider: provider, now: { date })
    defer { calendar.setEnabled(false) }
    calendar.setPriorities([.init(id: priority, title: "Follow up")])
    calendar.setEnabled(true)
    for _ in 0..<40 where !calendar.state.hasReadableContent { await Task.yield() }
    calendar.handle(.link(event, priority))
    XCTAssertEqual(calendar.linkedMeetings.first?.priority, priority)

    let nav = SurfaceNavigationCoordinator()
    nav.setAvailability(true, for: .priorities)
    nav.beginMediaSession("music")
    var previous: SurfaceNavigationState?
    var returned: [UUID] = []
    weak var current: IslandTimeline?
    let timeline = IslandTimeline(scheduler: clock) {
      guard let id = current?.takeDeferredMeeting(), let selection = nav.beginMeetingReturn()
      else { return }
      returned.append(id)
      previous = selection
    }
    current = timeline
    calendar.onReturnToPriority = { id in
      XCTAssertTrue(timeline.deferMeetingIfBusy(id))
    }
    XCTAssertFalse(timeline.deferMeetingIfBusy(priority))
    timeline.present(.volume(level: 45, muted: false), options: .init())
    date = event.endDate
    calendar.refresh(storeChanged: true)
    for _ in 0..<40 where !calendar.linkedMeetings.isEmpty { await Task.yield() }
    XCTAssertTrue(calendar.linkedMeetings.isEmpty)
    timeline.present(.brightness(75), options: .init())
    clock.calls[0]()
    XCTAssertEqual(nav.state.selectedComponent, .media)
    XCTAssertTrue(returned.isEmpty)
    clock.calls[1]()
    XCTAssertEqual(nav.state.selectedComponent, .priorities)
    XCTAssertEqual(returned, [priority])
    XCTAssertNil(timeline.takeDeferredMeeting())
    nav.endMeetingReturn(try XCTUnwrap(previous))
    XCTAssertEqual(nav.state.selectedComponent, .media)
  }

  func testDeferredMeetingExpiresOrYieldsToExplicitActionsAndTeardown() {
    let clock = UnreliableIslandClock()
    let timeline = IslandTimeline(scheduler: clock) {}
    let now = ContinuousClock.now
    for cancel in [false, true] {
      timeline.present(.charging(43), options: .init())
      XCTAssertTrue(timeline.deferMeetingIfBusy(UUID(), now: now))
      if cancel { timeline.cancelDeferredMeeting() } else { timeline.clear(notify: false) }
      clock.calls.last?()
      XCTAssertNil(timeline.takeDeferredMeeting(now: now + .seconds(2)))
    }
    timeline.present(.brightness(80), options: .init())
    XCTAssertTrue(timeline.deferMeetingIfBusy(UUID(), now: now))
    timeline.present(.brightness(82), options: .init())
    clock.calls.last?()
    XCTAssertNil(timeline.takeDeferredMeeting(now: now + .seconds(21)))
  }

  func testHoverCannotOutliveExitAlertOrReset() {
    let clock = UnreliableIslandClock()
    var expanded = false
    let timeline = IslandTimeline(scheduler: clock) {}
    timeline.scheduleHover(after: 0.3) { expanded = true }
    timeline.cancelHover()
    clock.calls[0]()
    timeline.scheduleHover(after: 0.2) { expanded = true }
    timeline.present(.charging(31), options: IslandOptions())
    timeline.scheduleHover(after: 0) { expanded = true }
    XCTAssertEqual(clock.calls.count, 3)
    timeline.clear()
    for callback in clock.calls { callback() }
    XCTAssertFalse(expanded)
    XCTAssertNil(timeline.notice)
  }

  func testDisplaySourceAndAuthorizationBoundPairing() {
    let sources: Set<SurfaceComponentID> = [.priorities, .media, .calendar]
    let choices = ExpandedSurfaceChoice.choices(
      available: sources, pairing: .automatic,
      calendarAuthorized: true)
    XCTAssertEqual(choices, [.priorities, .player, .pair, .calendar])
    XCTAssertEqual(ExpandedSurfaceChoice.pair.neighbour(.next, in: choices), .calendar)
    XCTAssertEqual(ExpandedSurfaceChoice.priorities.neighbour(.previous, in: choices), .calendar)
    XCTAssertNil(ExpandedSurfaceChoice.player.neighbour(.next, in: [.player]))
    XCTAssertFalse(
      ExpandedSurfaceChoice.choices(
        available: sources, pairing: .always,
        calendarAuthorized: false
      ).contains(.pair))
    XCTAssertEqual(
      ExpandedSurfaceChoice.resolve(
        selected: .media, override: nil, available: choices,
        options: .init(), isPlaying: true, hasImminentEvent: true), .pair)
    XCTAssertEqual(
      ExpandedSurfaceChoice.resolve(
        selected: .media, override: .player, available: choices,
        options: .init(), isPlaying: true, hasImminentEvent: true), .player)
    XCTAssertEqual(
      ExpandedSurfaceChoice.resolve(
        selected: .priorities, override: .pair, available: choices,
        options: .init(), isPlaying: true, hasImminentEvent: true), .priorities)
  }

  func testSettingsRoundTripAndLegacyPreferencesStaySeparate() throws {
    let name = "IslandTimelineTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("hover", forKey: "expansionTrigger")
    defaults.set(320.0, forKey: "capsuleWidth")
    let options = IslandPreferences(defaults: defaults)
    XCTAssertFalse(options.options.expandOnHover)
    XCTAssertFalse(options.options.useLiveAudio)
    XCTAssertFalse(options.options.lockWidgets)
    XCTAssertFalse(options.options.notifyVolume)
    options.options.hoverDelay = -1
    options.options.displayMode = .all
    options.options.swipeToSkip = false
    options.options.hudDuration = .infinity
    let saved = IslandPreferences(defaults: defaults)
    XCTAssertEqual(saved.options.hoverDelay, 0)
    XCTAssertEqual(saved.options.hudDuration, 1.5)
    XCTAssertEqual(saved.options.displayMode, .all)
    XCTAssertFalse(saved.options.swipeToSkip)
    XCTAssertEqual(defaults.double(forKey: "capsuleWidth"), 320)
    XCTAssertEqual(defaults.string(forKey: "expansionTrigger"), "hover")
  }

  func testAutomaticPreviewsDontStealExplicitFeedbackAndFocusAllowsExceptions() {
    let clock = UnreliableIslandClock()
    let timeline = IslandTimeline(scheduler: clock) {}
    let event = CalendarEvent(
      id: "test", title: "Test", startDate: Date(), endDate: Date(), isAllDay: false)
    var options = IslandOptions()
    options.notifyDevices = true
    XCTAssertFalse(IslandNotice.connected("Output").isAllowed(using: options, focused: true))
    XCTAssertTrue(IslandNotice.charging(60).isAllowed(using: options, focused: true))
    timeline.present(.brightness(89), options: options)
    timeline.present(.calendar(event), options: options)
    XCTAssertEqual(timeline.notice, .brightness(89))
    XCTAssertEqual(clock.calls.count, 1)
    timeline.clear()
    timeline.present(.calendar(event), options: options)
    XCTAssertEqual(clock.intervals.last, 4)
    XCTAssertFalse(timeline.present(.departure(event), options: options))
    clock.calls.last?()
    XCTAssertTrue(timeline.present(.departure(event), options: options))
    XCTAssertEqual(clock.intervals.last, 8)
  }

  func testHoverDuringInitialPresentationDoesNotCountAsOpening() {
    let nav = SurfaceNavigationCoordinator()
    nav.setAvailability(true, for: .priorities)
    nav.setLevel(.expanded)
    nav.setHovering(true)
    XCTAssertFalse(nav.userExpanded)
    nav.setHovering(false)
    nav.setLevel(.expanded, cause: .pointer)
    XCTAssertTrue(nav.userExpanded)
    nav.setHovering(true)
    XCTAssertTrue(nav.userExpanded)
    nav.dismissExpansion()
    XCTAssertFalse(nav.userExpanded)
  }

  func testDismissAndRestoreSkipsUnavailableActivitiesWithoutStoppingPlayback() {
    let nav = SurfaceNavigationCoordinator()
    nav.setAvailability(true, for: .priorities)
    nav.setAvailability(true, for: .calendar)
    nav.beginMediaSession("player")
    nav.dismissActivity()
    XCTAssertEqual(nav.state.selectedComponent, .priorities)
    XCTAssertTrue(nav.isAvailable(.media))
    nav.select(.calendar)
    nav.dismissActivity()
    nav.setAvailability(false, for: .calendar)
    XCTAssertTrue(nav.restoreActivity())
    XCTAssertEqual(nav.state.selectedComponent, .media)
    XCTAssertFalse(nav.restoreActivity())
    nav.dismissActivity()
    nav.endMediaSession("player")
    XCTAssertFalse(nav.restoreActivity())
  }
}
