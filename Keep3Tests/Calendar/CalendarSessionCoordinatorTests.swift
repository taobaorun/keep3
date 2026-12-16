import AppKit
import XCTest

@testable import Keep3

@MainActor
final class CalendarSessionCoordinatorTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 2_000_000_000)

  func testSystemCalendarLinkUsesLocalItemAndOccurrenceButKeepsFocusLinkIdentity() throws {
    let original = Date(timeIntervalSince1970: 0)
    let event = try XCTUnwrap(
      EventKitCalendarAdapter.project(
        .init(
          identifier: "event:linked", title: "fixture", startDate: now,
          endDate: now.addingTimeInterval(3600), isAllDay: false, isCancelled: false,
          calendarItemIdentifier: "native-id", occurrenceDate: original)))
    XCTAssertEqual(event.id, "event:linked")
    XCTAssertEqual(event.occurrence.id, "event:linked")
    let url = try XCTUnwrap(CalendarNavigation.link(to: event))
    XCTAssertEqual(
      url.absoluteString, "ical://ekevent/19700101T000000Z/native-id?method=show&options=more")
  }

  func testHostAdvertisesCalendarEventSupportWhenAvailable() throws {
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(withBundleIdentifier: CalendarNavigation.bundleID)
    else { throw XCTSkip("Calendar is unavailable on this host.") }
    let event = CalendarEvent(
      id: "fixture", title: "fixture", startDate: now, endDate: now,
      isAllDay: false, calendarItemIdentifier: "fixture")
    let url = try XCTUnwrap(CalendarNavigation.link(to: event))
    guard workspace.urlsForApplications(toOpen: url).contains(app) else {
      throw XCTSkip("This host only supports the Calendar application fallback.")
    }
    XCTAssertEqual(Bundle(url: app)?.bundleIdentifier, CalendarNavigation.bundleID)
  }

  func testSystemSettingsHostAcceptsTheAvailablePrimaryRoutes() async throws {
    let workspace = NSWorkspace.shared
    let app = try XCTUnwrap(
      workspace.urlForApplication(withBundleIdentifier: SystemSettingsPane.bundleID))
    for pane in SystemSettingsPane.allCases {
      let routes = await pane.installedLinks()
      guard let primary = routes.first else { continue }
      XCTAssertTrue(workspace.urlsForApplications(toOpen: primary).contains(app), pane.rawValue)
    }
  }

  func testUnavailableCalendarHandlerOrRejectedLinkOpensOnlyTheApplication() async throws {
    let link = try XCTUnwrap(URL(string: "ical://ekevent/fixture"))
    for available in [false, true] {
      var attempts: [URL?] = []
      let result = await WorkspaceNavigation.dispatch(
        [link], accepts: { _ in available },
        send: { url in
          attempts.append(url)
          if url != nil { throw CocoaError(.fileReadUnknown) }
          return true
        })
      XCTAssertEqual(result, true)
      XCTAssertEqual(attempts, available ? [link, nil] : [nil])
    }
    var attempts: [URL?] = []
    let result = await WorkspaceNavigation.dispatch(
      [link], accepts: { _ in true },
      send: { url in
        attempts.append(url)
        return true
      })
    XCTAssertEqual(attempts, [link])
    XCTAssertEqual(result, true)
    XCTAssertFalse(WorkspaceNavigation.configuration().promptsUserIfNeeded)
  }

  func testMeetingRequiresAHandlerAndSuccessfulDispatch() async throws {
    let meeting = try XCTUnwrap(MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij")))
    let browser = URL(fileURLWithPath: "/Example.app")
    let unavailable = await WorkspaceNavigation.join(
      meeting, handler: { _ in nil },
      launch: { _ in
        XCTFail("A missing handler must never invoke Launch Services")
      })
    XCTAssertFalse(unavailable)
    let rejected = await WorkspaceNavigation.join(
      meeting, handler: { _ in browser },
      launch: { _ in
        throw CocoaError(.fileNoSuchFile)
      })
    XCTAssertFalse(rejected)
    let accepted = await WorkspaceNavigation.join(
      meeting, handler: { _ in browser },
      launch: { url in
        XCTAssertEqual(url, meeting.url)
      })
    XCTAssertTrue(accepted)
  }

  func testSettingsFallbackStopsAfterFirstAcceptedDestination() async {
    let urls = SystemSettingsPane.accessibility.links(available: nil)
    var attempts: [URL?] = []
    let opened = await WorkspaceNavigation.dispatch(
      urls, accepts: { _ in true },
      send: { url in
        attempts.append(url)
        if attempts.count == 1 { throw CocoaError(.fileReadUnknown) }
        return true
      })
    XCTAssertEqual(opened, true)
    XCTAssertEqual(attempts, Array(urls.prefix(2)).map(Optional.some))
    let failed: Bool? = await WorkspaceNavigation.dispatch(
      [], accepts: { _ in false },
      send: { url in
        XCTAssertNil(url)
        throw CocoaError(.fileNoSuchFile)
      })
    XCTAssertNil(failed)
  }

  func testDayCommandCarriesTheSelectedDateWithoutCreatingAnEvent() {
    let command = CalendarNavigation.dayRequest(now, pid: getpid())
    XCTAssertEqual(command.eventClass, 0x7772_6274)
    XCTAssertEqual(command.eventID, 0x6165_6339)
    XCTAssertEqual(
      command.paramDescriptor(forKeyword: CalendarNavigation.dateKeyword)?.dateValue, now)
    XCTAssertNil(command.paramDescriptor(forKeyword: keyDirectObject))
  }

  func testCalendarLinkEncodesOnePathComponentAndUsesUTCForEveryOccurrence() throws {
    func make(_ start: TimeInterval) -> CalendarEvent {
      CalendarEvent(
        id: "series:1", title: "fixture", startDate: Date(timeIntervalSince1970: start),
        endDate: now, isAllDay: false, calendarItemIdentifier: "local/?#%")
    }
    let first = try XCTUnwrap(CalendarNavigation.link(to: make(0)))
    let second = try XCTUnwrap(CalendarNavigation.link(to: make(86400)))
    XCTAssertEqual(
      first.absoluteString,
      "ical://ekevent/19700101T000000Z/local%2F%3F%23%25?method=show&options=more")
    XCTAssertEqual(
      second.absoluteString,
      "ical://ekevent/19700102T000000Z/local%2F%3F%23%25?method=show&options=more")
  }

  func testCalendarRejectsMissingAndInvalidIdentifiersWithoutUsingTheDisplayID() {
    for id: String? in [nil, "", "  ", "..", "a\nb", String(repeating: "a", count: 2049)] {
      let event = CalendarEvent(
        id: "display-only", title: "fixture", startDate: now, endDate: now,
        isAllDay: true, calendarItemIdentifier: id)
      XCTAssertNil(CalendarNavigation.link(to: event))
    }
  }

  func testCalendarPreferencesDefaultToMonthAndRespectPreviousExplicitOff() throws {
    let name = "CalendarFirst." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertFalse(CalendarPreferences(defaults: defaults).isEnabled)
    let island = IslandPreferences(defaults: defaults)
    XCTAssertTrue(island.options.showMonth)
    island.options.showMonth = false
    XCTAssertFalse(IslandPreferences(defaults: defaults).options.showMonth)
  }

  func testOngoingAndCalendarFiltersRunBeforeTheFiveEventLimit() async {
    let provider = CalendarFixtureProvider(status: .fullAccess)
    var options = IslandOptions()
    options.showOngoing = false
    options.calendarVisibility = ["private": .hidden, "small": .compact, "large": .expanded]
    func scheduled(_ source: String, after seconds: TimeInterval) -> CalendarEvent {
      CalendarEvent(
        id: source, title: source, startDate: now.addingTimeInterval(seconds),
        endDate: now.addingTimeInterval(7200), isAllDay: false,
        source: .init(id: source, name: source, rgb: nil))
    }
    let ongoing = (0..<5).map { event("old-\($0)", start: -360, end: 1800) }
    provider.eventsResult = .success(
      ongoing + [
        scheduled("private", after: 120),
        scheduled("small", after: 240), scheduled("large", after: 360),
        scheduled("both", after: 480),
      ])
    let coordinator = CalendarSessionCoordinator(provider: provider, now: { self.now })
    coordinator.setPolicy(.init(options: options))
    coordinator.setEnabled(true)
    await provider.waitUntilQueryStarts()
    await settle()
    XCTAssertEqual(coordinator.compactEvents.map(\.id), ["small", "both"])
    XCTAssertEqual(coordinator.state.events.map(\.id), ["large", "both"])
    XCTAssertEqual(coordinator.sources.count, 4)
    XCTAssertEqual(provider.lastPolicy?.estimatesTravel, false)
    provider.status = .denied
    coordinator.refresh()
    await settle()
    XCTAssertTrue(coordinator.compactEvents.isEmpty)
    XCTAssertTrue(coordinator.sources.isEmpty)
    XCTAssertTrue(coordinator.state.events.isEmpty)
  }

  func testDisablingRouteInvalidatesOutstandingCoordinateProjection() async {
    let provider = CalendarFixtureProvider(status: .fullAccess)
    var options = IslandOptions()
    options.departureReminder = true
    options.estimateTravel = true
    let controller = CalendarSessionCoordinator(provider: provider, now: { self.now })
    controller.setPolicy(.init(options: options))
    provider.suspendsQueries = true
    controller.setEnabled(true)
    await provider.waitUntilQueryStarts()
    XCTAssertEqual(provider.lastPolicy?.estimatesTravel, true)
    let stale = CalendarEvent(
      id: "stale", title: "stale", startDate: now.addingTimeInterval(200),
      endDate: now.addingTimeInterval(350), isAllDay: false,
      destination: .init(latitude: 20, longitude: 40))
    provider.suspendsQueries = false
    provider.eventsResult = .success([event("fresh", start: 240, end: 360)])
    options.estimateTravel = false
    controller.setPolicy(.init(options: options))
    await provider.waitUntilQueryStarts(count: 2)
    provider.resumeQuery(with: [stale])
    await settle()
    XCTAssertEqual(controller.state.events.map(\.id), ["fresh"])
    XCTAssertNil(controller.compactEvents.first?.destination)
    XCTAssertEqual(provider.lastPolicy?.estimatesTravel, false)
  }

  func testEnablingNeverRequestsPermissionWithoutSettingsAction() async {
    let provider = CalendarFixtureProvider(status: .notDetermined)
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )

    coordinator.setEnabled(true)
    await settle()

    XCTAssertEqual(provider.requestCount, 0)
    XCTAssertEqual(provider.queryCount, 0)
    XCTAssertEqual(states.last, .needsPermission)
  }

  func testExplicitAccessRanksBoundsAndProjectsOnlyGlanceableFields() async {
    let provider = CalendarFixtureProvider(status: .notDetermined)
    provider.statusAfterRequest = .fullAccess
    provider.eventsResult = .success([
      event("all-day", start: -3_600, end: 86_400, isAllDay: true),
      event("late", start: 7_200, end: 8_000),
      event("ongoing", start: -900, end: 900),
      event("soon", start: 600, end: 1_200),
      event("middle", start: 3_600, end: 4_000),
      event("fifth-timed", start: 5_400, end: 6_000),
      event("outside-cap", start: 8_000, end: 9_000),
    ])
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )
    coordinator.setEnabled(true)
    await settle()

    coordinator.requestAccessFromSettings()
    await settle()

    XCTAssertEqual(provider.requestCount, 1)
    XCTAssertEqual(provider.queryCount, 1)
    XCTAssertEqual(
      states.last?.events.map(\.id),
      ["ongoing", "soon", "middle", "fifth-timed", "late"]
    )
    XCTAssertTrue(states.last?.isComponentAvailable == true)
  }

  func testRefreshKeepsSnapshotButRevocationClearsIt() async {
    let provider = CalendarFixtureProvider(status: .fullAccess)
    provider.eventsResult = .success([
      event("first", start: 600, end: 1_200)
    ])
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )
    coordinator.setEnabled(true)
    await settle()

    provider.eventsResult = .failure(CalendarFixtureError.query)
    coordinator.refresh()
    await settle()

    XCTAssertEqual(states.last?.events.map(\.id), ["first"])
    guard case .content(_, false, .queryFailed) = states.last else {
      return XCTFail("Refresh failure should retain the authorized snapshot")
    }

    provider.status = .denied
    coordinator.refresh()
    await settle()

    XCTAssertEqual(states.last, .denied)
    XCTAssertTrue(states.last?.events.isEmpty == true)
  }

  func testDisableRejectsSuspendedQueryAndClearsTitlesImmediately() async {
    let provider = CalendarFixtureProvider(status: .fullAccess)
    provider.suspendsQueries = true
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )

    coordinator.setEnabled(true)
    await provider.waitUntilQueryStarts()
    coordinator.setEnabled(false)

    XCTAssertEqual(states.last, .disabled)
    XCTAssertTrue(states.last?.events.isEmpty == true)

    provider.resumeQuery(
      with: [event("stale-title", start: 300, end: 600)]
    )
    await settle()

    XCTAssertEqual(states.last, .disabled)
    XCTAssertTrue(states.last?.events.isEmpty == true)
  }

  func testRevocationDuringCachedRefreshClearsTitlesWhenQueryReturns() async {
    let provider = CalendarFixtureProvider(status: .fullAccess)
    provider.eventsResult = .success([
      event("cached-title", start: 300, end: 600)
    ])
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )
    coordinator.setEnabled(true)
    await settle()

    provider.suspendsQueries = true
    coordinator.refresh()
    await provider.waitUntilQueryStarts(count: 2)
    provider.status = .denied
    provider.resumeQuery(
      with: [event("revoked-title", start: 900, end: 1_200)]
    )
    await settle()

    XCTAssertEqual(states.last, .denied)
    XCTAssertTrue(states.last?.events.isEmpty == true)
  }

  func testPermissionRequestFailurePublishesRecoverableEmptyState() async {
    let provider = CalendarFixtureProvider(status: .notDetermined)
    provider.requestError = .authorization
    var states: [CalendarSessionState] = []
    let coordinator = CalendarSessionCoordinator(
      provider: provider,
      now: { self.now },
      onStateChange: { states.append($0) }
    )
    coordinator.setEnabled(true)
    await settle()

    coordinator.requestAccessFromSettings()
    await settle()

    XCTAssertEqual(states.last, .failed(.authorizationRequestFailed))
    XCTAssertTrue(states.last?.events.isEmpty == true)
    XCTAssertEqual(provider.queryCount, 0)
  }

  func testEventKitProjectionDropsCancelledAndBoundsText() {
    let longTitle = String(repeating: "长", count: 300)

    XCTAssertNil(
      EventKitCalendarAdapter.project(
        .init(
          identifier: "cancelled",
          title: "Secret",
          startDate: now,
          endDate: now.addingTimeInterval(60),
          isAllDay: false,
          isCancelled: true
        )
      )
    )

    let projected = EventKitCalendarAdapter.project(
      .init(
        identifier: String(repeating: "i", count: 400),
        title: longTitle,
        startDate: now,
        endDate: now.addingTimeInterval(60),
        isAllDay: false,
        isCancelled: false
      )
    )

    XCTAssertEqual(projected?.title.count, CalendarEvent.maximumTitleLength)
    XCTAssertEqual(projected?.id.count, CalendarEvent.maximumIdentifierLength)
  }

  private func event(
    _ id: String,
    start: TimeInterval,
    end: TimeInterval,
    isAllDay: Bool = false
  ) -> CalendarEvent {
    CalendarEvent(
      id: id,
      title: id,
      startDate: now.addingTimeInterval(start),
      endDate: now.addingTimeInterval(end),
      isAllDay: isAllDay
    )
  }

  private func settle() async {
    for _ in 0..<8 {
      await Task.yield()
    }
  }
}

private enum CalendarFixtureError: Error {
  case query
  case authorization
}

@MainActor
private final class CalendarFixtureProvider: CalendarEventProviding {
  var status: CalendarAuthorizationState
  var statusAfterRequest: CalendarAuthorizationState?
  var eventsResult: Result<[CalendarEvent], Error> = .success([])
  var lastPolicy: CalendarReadPolicy?
  var suspendsQueries = false
  var requestError: CalendarFixtureError?

  private(set) var requestCount = 0
  private(set) var queryCount = 0
  private var queryStartContinuation: CheckedContinuation<Void, Never>?
  private var expectedQueryCount = 1
  private var suspendedQueryContinuation: CheckedContinuation<[CalendarEvent], Error>?

  init(status: CalendarAuthorizationState) {
    self.status = status
  }

  func authorizationStatus() -> CalendarAuthorizationState {
    status
  }

  func requestFullAccess() async throws -> Bool {
    requestCount += 1
    if let requestError {
      throw requestError
    }
    if let statusAfterRequest {
      status = statusAfterRequest
    }
    return status == .fullAccess
  }

  func events(
    from _: Date,
    through _: Date,
    policy: CalendarReadPolicy
  ) async throws -> [CalendarEvent] {
    lastPolicy = policy
    queryCount += 1
    if queryCount >= expectedQueryCount {
      queryStartContinuation?.resume()
      queryStartContinuation = nil
    }
    if suspendsQueries {
      return try await withCheckedThrowingContinuation { continuation in
        suspendedQueryContinuation = continuation
      }
    }
    return try eventsResult.get()
  }

  func waitUntilQueryStarts(count: Int = 1) async {
    guard queryCount < count else {
      return
    }
    expectedQueryCount = count
    await withCheckedContinuation { continuation in
      queryStartContinuation = continuation
    }
  }

  func resumeQuery(with events: [CalendarEvent]) {
    suspendedQueryContinuation?.resume(returning: events)
    suspendedQueryContinuation = nil
  }
}
