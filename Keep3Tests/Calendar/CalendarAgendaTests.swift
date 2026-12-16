import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class CalendarAgendaTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 2_000_000_000)

  private func event(
    _ id: String, date: Date, duration: TimeInterval = 900, day: Bool = false,
    source: String = "work", account: String = "primary"
  ) -> CalendarEvent {
    CalendarEvent(
      id: id, title: id, startDate: date, endDate: date.addingTimeInterval(duration),
      isAllDay: day,
      source: .init(id: source, name: source, rgb: 0x66DECB, accountID: account))
  }

  func testDefaultMonthOpensOnAnEmptyDayAndDoesNotStickAfterCollapse() async throws {
    let provider = AgendaFixture()
    let calendar = CalendarSessionCoordinator(provider: provider, now: { self.now })
    calendar.setEnabled(true)
    await settle()
    let options = IslandOptions()
    let navigation = SurfaceNavigationCoordinator { state in
      calendar.presentAgenda(
        state.selectedComponent == .calendar && state.level == .expanded,
        showMonth: options.showMonth)
    }
    navigation.setAvailability(true, for: .priorities)
    navigation.setAvailability(calendar.state.isComponentAvailable, for: .calendar)
    XCTAssertTrue(calendar.compactEvents.isEmpty)
    XCTAssertNil(calendar.agenda.month)
    navigation.expand(cause: .pointer, preferMonth: options.showMonth && calendar.isAuthorized)
    await settle()
    let month = try XCTUnwrap(calendar.agenda.month)
    XCTAssertTrue(month.calendar.isDate(month.selection, inSameDayAs: now))
    XCTAssertTrue(calendar.agenda.dayEvents.isEmpty)
    navigation.dismissExpansion()
    XCTAssertNil(calendar.agenda.month)
    XCTAssertEqual(navigation.state.selectedComponent, .priorities)
    XCTAssertEqual(navigation.state.level, .compact)
  }

  func testMonthReadsOnlyWhenExpandedAndKeepsCompleteSelectedDay() async throws {
    let provider = AgendaFixture()
    let calendar = Calendar.current
    let date = calendar.startOfDay(for: now)
    let later = try XCTUnwrap(calendar.date(byAdding: .day, value: 7, to: date))
    let controller = CalendarSessionCoordinator(provider: provider, now: { self.now })
    var options = IslandOptions()
    options.calendarVisibility = ["hidden": .hidden, "wing": .compact, "panel": .expanded]
    options.estimateTravel = true
    options.departureReminder = true
    controller.setPolicy(.init(options: options))
    let many = (0..<14).map {
      event("slot\($0)", date: later.addingTimeInterval(Double($0 + 1) * 600))
    }
    provider.events =
      many + [
        event("today", date: now.addingTimeInterval(60)),
        event("full day", date: later, duration: 86_400, day: true),
        event("early", date: date.addingTimeInterval(-300), duration: 600),
        event("hidden", date: later, source: "hidden"),
        event("wing", date: later, source: "wing"),
        event("panel", date: later, source: "panel"),
      ]
    controller.setEnabled(true)
    await settle()
    XCTAssertEqual(provider.requests.count, 1)
    XCTAssertEqual(controller.state.events.map(\.title), ["today"])
    controller.presentAgenda(false, showMonth: true)
    await settle()
    XCTAssertEqual(provider.requests.count, 1)
    controller.presentAgenda(true, showMonth: true)
    await settle()
    let initial = try XCTUnwrap(controller.agenda.month)
    XCTAssertEqual(provider.requests.count, 2)
    XCTAssertEqual(provider.requests.last?.interval, initial.interval)
    XCTAssertTrue(provider.requests.last?.policy.expandedOnly == true)
    XCTAssertTrue(provider.requests.last?.policy.estimatesTravel == false)
    XCTAssertEqual(controller.agenda.dayEvents.map(\.id), ["early", "today"])
    XCTAssertEqual(initial.markers[date]?.count, 2)
    controller.handle(.select(later))
    await settle()
    let month = try XCTUnwrap(controller.agenda.month)
    XCTAssertEqual(month.selection, later)
    XCTAssertEqual(month.markers[later]?.count, 16)
    XCTAssertEqual(controller.agenda.dayEvents.count, 16)
    XCTAssertFalse(controller.agenda.dayEvents.contains { ["wing", "hidden"].contains($0.id) })
    XCTAssertTrue(controller.canOpen(many[13]))
    XCTAssertEqual(controller.state.events.map(\.id), ["today"])
    XCTAssertEqual(controller.alertEvents.map(\.id), ["today"])
    let count = provider.requests.count
    controller.handle(.select(later.addingTimeInterval(60)))
    await settle()
    XCTAssertEqual(provider.requests.count, count)
    controller.presentAgenda(false, showMonth: true)
    XCTAssertNil(controller.agenda.month)
    XCTAssertTrue(controller.agenda.dayEvents.isEmpty)
    XCTAssertFalse(controller.canOpen(many[13]))
  }

  func testLateMonthResultCannotRepopulateSelectionOrSurviveRevocation() async throws {
    let provider = AgendaFixture()
    let model = CalendarSessionCoordinator(provider: provider, now: { self.now })
    model.setEnabled(true)
    await settle()
    provider.suspendNext = true
    model.presentAgenda(true, showMonth: true)
    await settle()
    let month = try XCTUnwrap(model.agenda.month)
    let next = month.dateInMonth(offset: 1)
    provider.events = [event("fresh", date: next)]
    model.handle(.select(next))
    await settle()
    provider.resume(with: [event("stale", date: now)])
    await settle()
    XCTAssertEqual(model.agenda.dayEvents.map(\.id), ["fresh"])
    XCTAssertEqual(model.agenda.month?.selection, next)
    provider.suspendNext = true
    model.handle(.select(now))
    await settle()
    provider.status = .denied
    provider.resume(with: [event("revoked", date: now)])
    await settle()
    XCTAssertEqual(model.state, .denied)
    XCTAssertNil(model.agenda.month)
    XCTAssertTrue(model.agenda.dayEvents.isEmpty)
    XCTAssertTrue(model.sources.isEmpty)
    XCTAssertEqual(provider.prompts, 0)
  }

  func testClosingAndSwitchingSourceInvalidateSuspendedMonthReads() async {
    let provider = AgendaFixture()
    let model = CalendarSessionCoordinator(provider: provider, now: { self.now })
    model.setEnabled(true)
    await settle()
    for switchingSource in [false, true] {
      provider.suspendNext = true
      model.presentAgenda(true, showMonth: true)
      await settle()
      if switchingSource {
        var options = IslandOptions()
        options.calendarVisibility["work"] = .hidden
        model.setPolicy(.init(options: options))
      } else {
        model.presentAgenda(false, showMonth: true)
      }
      provider.resume(with: [event("private", date: now)])
      await settle()
      XCTAssertNil(model.agenda.month)
      XCTAssertTrue(model.agenda.dayEvents.isEmpty)
    }
    model.setEnabled(false)
    model.presentAgenda(true, showMonth: true)
    model.handle(.select(now))
    await settle()
    XCTAssertEqual(model.state, .disabled)
    XCTAssertTrue(model.agenda.dayEvents.isEmpty)
  }

  func testMonthFailureRetryAndCalendarStoreChangeReplaceIndicators() async throws {
    let provider = AgendaFixture()
    let model = CalendarSessionCoordinator(provider: provider, now: { self.now })
    model.setEnabled(true)
    await settle()
    provider.failMonth = true
    model.presentAgenda(true, showMonth: true)
    await settle()
    XCTAssertTrue(try XCTUnwrap(model.agenda.month).failed)
    XCTAssertTrue(model.agenda.dayEvents.isEmpty)
    provider.failMonth = false
    provider.events = [event("added", date: now)]
    model.handle(.retry)
    await settle()
    XCTAssertFalse(try XCTUnwrap(model.agenda.month).failed)
    XCTAssertEqual(model.agenda.dayEvents.map(\.id), ["added"])
    provider.events = []
    model.refresh(storeChanged: true)
    XCTAssertTrue(model.agenda.dayEvents.isEmpty)
    await settle()
    XCTAssertTrue(try XCTUnwrap(model.agenda.month).markers.isEmpty)
    XCTAssertTrue(model.agenda.dayEvents.isEmpty)
  }

  func testLocalDayOverlapAndLeapMonthDoNotDependOn86400SecondDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
    calendar.firstWeekday = 2
    let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10)))
    let month = try XCTUnwrap(CalendarMonth(selecting: start, calendar: calendar))
    XCTAssertEqual(month.leadingCells, 4)
    XCTAssertEqual(month.days.count, 31)
    XCTAssertEqual(month.days[10].timeIntervalSince(month.days[9]), 23 * 3600)
    let february = try XCTUnwrap(
      CalendarMonth(selecting: month.dateInMonth(offset: -1), calendar: calendar))
    XCTAssertEqual(february.days.count, 29)
    let multi = event(
      "weekend", date: month.days[8], duration: month.days[10].timeIntervalSince(month.days[8]),
      day: true)
    let once = event("instant", date: month.days[10], duration: 0)
    let previous = event("ends", date: month.interval.start.addingTimeInterval(-60), duration: 60)
    let next = event("starts", date: month.interval.end)
    let index = CalendarMonthIndex(
      events: [multi, multi, once, previous, next], month: month, policy: .init(), excluding: [])
    XCTAssertEqual(index.markers.count, 3)
    XCTAssertEqual(index.events[start], [multi])
    XCTAssertEqual(index.events[month.days[10]], [once])
    XCTAssertNil(index.markers[month.interval.start])
    XCTAssertNil(index.markers[month.interval.end])
  }

  func testAgendaSectionsCollectAllDayRowsAndProgressAtBoundaries() throws {
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: now)
    let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
    let timed = event("timed", date: day, duration: 120)
    let fullDay = event("full", date: day, duration: 86_400, day: true)
    let next = event("next", date: tomorrow)
    let sections = CalendarAgendaSection.make(
      events: [timed, next, fullDay], selection: nil, now: day, calendar: calendar)
    XCTAssertEqual(sections.map(\.id), [day, tomorrow])
    XCTAssertEqual(sections.first?.allDay, [fullDay])
    XCTAssertEqual(sections.first?.timed, [timed])
    XCTAssertEqual(CalendarEventProgress(timed, now: day.addingTimeInterval(-30)).text, "30 秒后")
    XCTAssertEqual(CalendarEventProgress(timed, now: day).fraction, 0)
    XCTAssertEqual(CalendarEventProgress(timed, now: day.addingTimeInterval(60)).fraction, 0.5)
    XCTAssertEqual(CalendarEventProgress(timed, now: timed.endDate).text, "已结束")
    XCTAssertEqual(CalendarEventProgress(fullDay, now: day).text, "全天")
  }

  func testHideAndMuteAreLocalToOneCalendarAccountAndOccurrence() async throws {
    let provider = AgendaFixture()
    let start = now.addingTimeInterval(100)
    let first = event("repeat", date: start)
    let second = event("repeat", date: start.addingTimeInterval(120))
    let other = event("repeat", date: start, source: "second")
    let account = event("repeat", date: start, account: "second")
    provider.events = [first, second, other, account]
    let model = CalendarSessionCoordinator(provider: provider, now: { self.now })
    model.setEnabled(true)
    await settle()
    model.presentAgenda(true, showMonth: true)
    await settle()
    model.handle(.toggleMute(first))
    XCTAssertEqual(model.alertEvents.count, 3)
    XCTAssertFalse(model.alertEvents.contains(first))
    XCTAssertEqual(model.state.events.count, 4)
    model.handle(.toggleMute(first))
    XCTAssertEqual(model.alertEvents.count, 4)
    model.handle(.hide(first))
    XCTAssertFalse(model.canOpen(first))
    XCTAssertEqual(model.alertEvents.count, 3)
    XCTAssertEqual(model.compactEvents.count, 3)
    XCTAssertEqual(model.agenda.dayEvents.count, 3)
    XCTAssertEqual(model.agenda.month?.markers.values.first?.count, 3)
    model.refresh()
    await settle()
    XCTAssertTrue(model.agenda.canUndoHide)
    XCTAssertFalse(model.state.events.contains(first))
    model.handle(.undoHide)
    XCTAssertTrue(model.canOpen(first))
    XCTAssertEqual(provider.events.count, 4)
    model.handle(.dismissReminder(first))
    XCTAssertFalse(model.alertEvents.contains(first))
    XCTAssertTrue(model.state.events.contains(first))
  }

  func testStartAndPreviewHaveSeparateDeliverySlotsAndLimitedCatchUp() throws {
    var plan = CalendarAlertPlan()
    var options = IslandOptions()
    options.calendarAtStart = true
    let meeting = event("review", date: now)
    let before = now.addingTimeInterval(-60)
    XCTAssertEqual(
      plan.evaluate(events: [meeting], now: before, options: options).notice, .calendar(meeting))
    XCTAssertNil(plan.evaluate(events: [meeting], now: before, options: options).notice)
    options.showOngoing = false
    let denied = plan.evaluate(
      events: [meeting], now: now, options: options, deliver: { _ in false })
    XCTAssertNotNil(denied.retry)
    let caughtUp = try XCTUnwrap(
      plan.evaluate(events: [meeting], now: now.addingTimeInterval(45), options: options).notice)
    XCTAssertEqual(caughtUp.label, "现在开始")
    XCTAssertFalse(caughtUp.isAllowed(using: options, focused: true))
    options.calendarPeek = false
    XCTAssertTrue(caughtUp.isAllowed(using: options, focused: false))
    XCTAssertNil(
      plan.evaluate(events: [meeting], now: now.addingTimeInterval(50), options: options).notice)
    var latePlan = CalendarAlertPlan()
    XCTAssertNil(
      latePlan.evaluate(events: [meeting], now: now.addingTimeInterval(91), options: options).notice
    )
    XCTAssertNil(latePlan.evaluate(events: [meeting], now: before, options: options).notice)
    XCTAssertNotNil(latePlan.evaluate(events: [meeting], now: now, options: options).notice)
    var previewOnly = CalendarAlertPlan()
    XCTAssertNil(previewOnly.evaluate(events: [meeting], now: now, options: .init()).notice)
  }

  func testStartThenDepartureThenPreviewRespectVisibilityAndAllDay() {
    var plan = CalendarAlertPlan()
    var options = IslandOptions()
    options.calendarAtStart = true
    options.departureReminder = true
    options.calendarVisibility = ["private": .hidden, "large": .expanded]
    let trip = CalendarEvent(
      id: "trip", title: "trip", startDate: now.addingTimeInterval(200),
      endDate: now.addingTimeInterval(500), isAllDay: false, hasDestination: true)
    let list = [
      event("private", date: now, source: "private"),
      event("large", date: now, source: "large"),
      event("all", date: now, day: true), trip, event("starting", date: now),
    ]
    func notice() -> IslandNotice? {
      plan.evaluate(events: list, now: now, options: options).notice
    }
    XCTAssertEqual(notice()?.calendarEvent?.id, "starting")
    XCTAssertEqual(notice(), .departure(trip))
    XCTAssertEqual(notice(), .calendar(trip))
    XCTAssertNil(notice())
  }

  func testNativeMonthAndAgendaRenderWithAdaptiveHeightAndSmallWidths() throws {
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: .now)
    var month = try XCTUnwrap(CalendarMonth(selecting: day, calendar: calendar))
    month.isLoading = false
    let events = [
      event("项目日", date: day, duration: 86_400, day: true),
      event("周计划与优先事项同步", date: .now.addingTimeInterval(-200), duration: 1800),
      CalendarEvent(
        id: "project", title: "项目方案迭代评审", startDate: .now.addingTimeInterval(600),
        endDate: .now.addingTimeInterval(1800), isAllDay: false,
        meeting: MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij"))),
      event("交流会", date: .now.addingTimeInterval(900)),
    ]
    let index = CalendarMonthIndex(events: events, month: month, policy: .init(), excluding: [])
    month.markers = index.markers
    for day in month.days.enumerated() where day.offset % 3 == 1 {
      month.markers[day.element] = .init(count: 2, colors: [0x65DEAC, 0xAF9AFC])
    }
    for attached in [false, true] {
      let inset: CGFloat = attached ? 32 : 0
      let height = IslandLayoutLimits.calendarHeight(
        rows: events.count, inset: inset, month: true, weeks: month.weekCount)
      let size = CGSize(width: attached ? 385 : 272, height: height)
      let style: TopSurfacePresentationStyle =
        attached
        ? .notchAttached(notchSize: .init(width: 185, height: inset)) : .floatingCapsule
      let priority = CalendarPriorityChoice(id: UUID(), title: "完成本月发布")
      let agenda = CalendarAgendaSnapshot(
        month: month, dayEvents: events, priorities: [priority],
        linked: [events[1].occurrence: priority.id], canUndoHide: true)
      let payload = CalendarSurfacePayload(
        state: .content(events: [], isRefreshing: false, refreshFailure: nil),
        level: .expanded, revision: 1, agenda: agenda)
      let view = CalendarSurfaceView(
        payload: payload, presentationStyle: style, surfaceSize: size,
        onActivateSurface: {}, onRequestKeyboardNavigation: {}, onSurfaceNavigation: { _ in }
      )
      .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
      let hosting = NSHostingView(rootView: view)
      hosting.frame = .init(origin: .zero, size: size)
      hosting.layoutSubtreeIfNeeded()
      hosting.displayIfNeeded()
      let representation = try XCTUnwrap(
        hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
      hosting.cacheDisplay(in: hosting.bounds, to: representation)
      XCTAssertEqual(hosting.bounds.height, height, accuracy: 1)
      XCTAssertEqual(hosting.bounds.width, size.width, accuracy: 1)
      let image = NSImage(size: size)
      image.addRepresentation(representation)
      let attachment = XCTAttachment(image: image)
      attachment.name = attached ? "agenda-attached" : "agenda-floating"
      attachment.lifetime = .keepAlways
      add(attachment)
      let inactive = TopSurfacePanelContent.calendar(payload)
        .atRest(calendar: .disabled, showsFocusTitle: true)
      guard case .calendar(let sanitized) = inactive else { return XCTFail() }
      XCTAssertNil(sanitized.agenda.month)
      XCTAssertTrue(sanitized.agenda.dayEvents.isEmpty)
      XCTAssertTrue(sanitized.agenda.priorities.isEmpty)
    }
  }

  func testMonthArrowKeysCrossMonthAndOpenSelectionWithoutChangingOtherShortcuts() throws {
    let first = try XCTUnwrap(CalendarMonth(selecting: now))
    let month = try XCTUnwrap(CalendarMonth(selecting: first.interval.start))
    let content = TopSurfacePanelContent.calendar(
      .init(
        state: .content(events: [], isRefreshing: false, refreshFailure: nil),
        level: .expanded, revision: 2, agenda: .init(month: month)))
    var requests: [CalendarAgendaAction] = []
    var opened = false
    let actions = TopSurfaceActions(
      onOpenCalendar: { _ in opened = true },
      onCalendarAgenda: { requests.append($0) })
    actions.navigate(.previous, in: content)
    let yesterday = try XCTUnwrap(
      month.calendar.date(byAdding: .day, value: -1, to: month.selection))
    XCTAssertEqual(requests, [.select(yesterday)])
    XCTAssertFalse(month.contains(yesterday))
    XCTAssertTrue(content.keyboardNavigationGuidance.accessibilityInstructions.contains("选择日期"))
    actions.openItem(in: content)
    XCTAssertTrue(opened)
    let compact = TopSurfacePanelContent.calendar(
      .init(state: .loading, level: .compact, revision: 1))
    actions.navigate(.next, in: compact)
    XCTAssertEqual(requests.count, 1)
  }

  func testNativeScrollableDayOwnsVerticalMomentumButAllowsHorizontalNavigation() throws {
    let today = Calendar.current.startOfDay(for: .now)
    var month = try XCTUnwrap(CalendarMonth(selecting: today))
    month.isLoading = false
    let many = (0..<30).map {
      event("Event \($0)", date: today.addingTimeInterval(Double(60 * $0)))
    }
    let height = IslandLayoutLimits.calendarHeight(
      rows: many.count, inset: 0, month: true, weeks: month.weekCount)
    let layout = SurfaceLayout(
      panelFrame: .init(x: 200, y: 100, width: 340, height: height),
      surfaceFrameInPanel: .init(x: 0, y: 0, width: 340, height: height),
      obstructionSize: nil)
    let content = TopSurfacePanelContent.calendar(
      .init(
        state: .content(events: [], isRefreshing: false, refreshFailure: nil),
        level: .expanded, revision: 2, agenda: .init(month: month, dayEvents: many)))
    var gestures: [SurfaceScrollEvent] = []
    let panel = TopSurfacePanel(
      layout: layout, content: content,
      actions: .init(onScroll: { gestures.append($0) }))
    defer { panel.retire() }
    let root = try XCTUnwrap(panel.contentView)
    root.layoutSubtreeIfNeeded()
    root.displayIfNeeded()
    func wheel(horizontal: Bool) throws -> NSEvent {
      let event = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
          wheel1: horizontal ? 0 : 12, wheel2: horizontal ? 12 : 0, wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
      return try XCTUnwrap(NSEvent(cgEvent: event))
    }
    let point = CGPoint(
      x: layout.surfaceFrameInScreen.midX, y: layout.surfaceFrameInScreen.minY + 65)
    XCTAssertFalse(panel.routeScroll(try wheel(horizontal: false), point: point))
    XCTAssertTrue(gestures.isEmpty)
    XCTAssertTrue(panel.routeScroll(try wheel(horizontal: true), point: point))
    XCTAssertEqual(gestures.count, 1)
  }

  func testLargeMonthProjectsEveryRowWithoutLosingSamePrefixIdentifiers() async throws {
    let month = try XCTUnwrap(CalendarMonth(selecting: now))
    let prefix = String(repeating: "p", count: 300)
    let events = (0..<250).map { event(prefix + String($0), date: now) }
    let index = await CalendarMonthIndex.prepare(
      events: events, month: month, policy: .init(), excluding: [])
    XCTAssertEqual(index.events[month.selection]?.count, events.count)
    XCTAssertEqual(index.markers[month.selection]?.count, events.count)
    XCTAssertEqual(Set(events.map(\.occurrence)).count, events.count)
    XCTAssertTrue(events.allSatisfy { $0.id.count == CalendarEvent.maximumIdentifierLength })
  }

  func testZeroLeadPreviewMigrationPreservesExistingStartAlertsOnly() throws {
    let legacy = try ReadOnlyCalendarSettings(["calendarLeadMinutes": 0, "calendarPeek": true])
    let migrated = IslandPreferences(defaults: legacy).options
    XCTAssertTrue(migrated.calendarAtStart)
    XCTAssertFalse(migrated.calendarPeek)
    let explicit = try ReadOnlyCalendarSettings([
      "calendarLeadMinutes": 0, "calendarPeek": true, "calendarAtStart": false,
      "calendarIndicators": false,
    ])
    let saved = IslandPreferences(defaults: explicit).options
    XCTAssertFalse(saved.calendarAtStart)
    XCTAssertTrue(saved.calendarPeek)
    XCTAssertFalse(saved.calendarIndicators)
    let disabled = try ReadOnlyCalendarSettings(["calendarLeadMinutes": 0, "calendarPeek": false])
    XCTAssertFalse(IslandPreferences(defaults: disabled).options.calendarAtStart)
  }

  func testSourceCatalogCanHideAFutureCalendarBeforeItHasAnActivityRow() async {
    let provider = AgendaFixture()
    let future = event("future", date: now.addingTimeInterval(4 * 86_400), source: "family")
    provider.catalog = [future.source].compactMap { $0 }
    provider.events = [future]
    let controller = CalendarSessionCoordinator(provider: provider, now: { self.now })
    controller.setEnabled(true)
    await settle()
    XCTAssertEqual(controller.sources.map(\.id), ["family"])
    XCTAssertTrue(controller.state.events.isEmpty)
    var options = IslandOptions()
    options.calendarVisibility["family"] = .hidden
    controller.setPolicy(.init(options: options))
    await settle()
    controller.presentAgenda(true, showMonth: true)
    controller.handle(.select(future.startDate))
    await settle()
    XCTAssertTrue(controller.agenda.dayEvents.isEmpty)
    XCTAssertTrue(controller.agenda.month?.markers.isEmpty == true)
    XCTAssertFalse(controller.canOpen(future))
    provider.status = .denied
    XCTAssertFalse(controller.validateAccess())
    XCTAssertEqual(controller.state, .denied)
    XCTAssertTrue(controller.sources.isEmpty)
    XCTAssertNil(controller.agenda.month)
  }

  private func settle() async {
    for _ in 0..<24 { await Task.yield() }
  }
}

@MainActor
final class AgendaFixture: CalendarEventProviding {
  struct Request {
    let interval: DateInterval
    let policy: CalendarReadPolicy
  }
  var events: [CalendarEvent] = []
  var status: CalendarAuthorizationState = .fullAccess
  var suspendNext = false
  var failMonth = false
  var catalog: [CalendarSource]?
  private(set) var prompts = 0
  private(set) var requests: [Request] = []
  private var pending: CheckedContinuation<[CalendarEvent], Error>?

  func authorizationStatus() -> CalendarAuthorizationState { status }
  func requestFullAccess() async throws -> Bool {
    prompts += 1
    return false
  }
  func calendarSources() async -> [CalendarSource]? { catalog }
  func events(from start: Date, through end: Date, policy: CalendarReadPolicy) async throws
    -> [CalendarEvent]
  {
    requests.append(.init(interval: .init(start: start, end: end), policy: policy))
    if suspendNext {
      suspendNext = false
      return try await withCheckedThrowingContinuation { pending = $0 }
    }
    if policy.expandedOnly && failMonth { throw CancellationError() }
    return events
  }
  func resume(with events: [CalendarEvent]) {
    pending?.resume(returning: events)
    pending = nil
  }
}

private final class ReadOnlyCalendarSettings: UserDefaults {
  private let contents: Data
  init(_ settings: [String: Any]) throws {
    contents = try JSONSerialization.data(withJSONObject: settings)
    super.init(suiteName: "CalendarSettings.\(UUID().uuidString)")!
  }
  override func data(forKey defaultName: String) -> Data? {
    defaultName == "island.options.v1" ? contents : nil
  }
}
