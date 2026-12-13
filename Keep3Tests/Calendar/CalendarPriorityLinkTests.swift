import XCTest

@testable import Keep3

@MainActor
final class CalendarPriorityLinkTests: XCTestCase {
  private let base = Date(timeIntervalSince1970: 2_000_000_000)
  private let priority = CalendarPriorityChoice(id: UUID(), title: "重点内容必须单独保存")
  private let other = CalendarPriorityChoice(id: UUID(), title: "另一个重点")

  private func meeting(
    _ id: String = "private-event-id", after seconds: TimeInterval = 120,
    duration: TimeInterval = 600, calendar: String = "private-calendar-id",
    account: String = "private-account-id", title: String = "private-title"
  ) -> CalendarEvent {
    let start = base.addingTimeInterval(seconds)
    return CalendarEvent(
      id: id, title: title, startDate: start, endDate: start.addingTimeInterval(duration),
      isAllDay: false,
      source: .init(id: calendar, name: "private-calendar-name", rgb: 0x112233, accountID: account),
      meeting: MeetingLink(URL(string: "https://meet.google.com/private-meeting-id")),
      destination: .init(latitude: 31.230416, longitude: 121.473701))
  }

  func testStorageUsesOnlySaltedIdentifiersAndUUIDsAndCanRestoreMultipleOccurrences() throws {
    let storage = MemoryLinkStorage()
    let first = meeting()
    let second = meeting(after: 9 * 86_400)
    let store = CalendarPriorityLinks(defaults: storage)
    store.set(first, priority: priority.id, now: base)
    store.set(second, priority: priority.id, now: base)
    XCTAssertEqual(store.meetings.count, 2)
    let raw = try XCTUnwrap(storage.values.values.compactMap { $0 as? Data }.first)
    let encoded = String(decoding: raw, as: UTF8.self)
    for text in [
      "private", "https", "31.230416", "121.473701", priority.title,
      String(Int(first.startDate.timeIntervalSince1970)),
      String(Int(first.startDate.timeIntervalSinceReferenceDate)),
    ] {
      XCTAssertFalse(encoded.contains(text), text)
    }
    XCTAssertTrue(encoded.contains(priority.id.uuidString))
    let separateInstallation = MemoryLinkStorage()
    CalendarPriorityLinks(defaults: separateInstallation).set(
      first, priority: priority.id, now: base)
    let different = try XCTUnwrap(
      separateInstallation.values.values.compactMap { $0 as? Data }.first)
    let contents = try JSONDecoder().decode([[String: String]].self, from: raw)
    let otherContents = try JSONDecoder().decode([[String: String]].self, from: different)
    XCTAssertNotEqual(contents.first?["key"], otherContents.first?["key"])

    let relaunched = CalendarPriorityLinks(defaults: storage)
    XCTAssertEqual(relaunched.count, 2)
    XCTAssertTrue(relaunched.meetings.isEmpty)
    let checks = relaunched.checks(
      now: base, catalog: [try XCTUnwrap(first.source)], policy: .init(), force: true)
    let check = try XCTUnwrap(checks.first)
    XCTAssertEqual(checks.count, 1)
    XCTAssertLessThanOrEqual(check.interval.duration, 31 * 86_400)
    XCTAssertEqual(check.sourceIDs, ["private-calendar-id"])
    XCTAssertNil(relaunched.verify(check, events: [first, second], now: base, policy: .init()))
    XCTAssertEqual(relaunched.meetings.map(\.occurrence), [first.occurrence, second.occurrence])
    XCTAssertEqual(relaunched.meetings.map(\.priority), [priority.id, priority.id])
    relaunched.set(first, priority: other.id, now: base)
    XCTAssertEqual(relaunched.meetings.map(\.priority), [other.id, priority.id])
    relaunched.unlink(try XCTUnwrap(relaunched.meetings.first).id)
    XCTAssertEqual(relaunched.meetings.map(\.priority), [priority.id])
    relaunched.retain(priorities: [other.id])
    XCTAssertTrue(relaunched.meetings.isEmpty)
    XCTAssertTrue(storage.values.isEmpty)
  }

  func testDeletedMovedCrossCalendarAndCrossAccountOccurrencesDoNotRestore() throws {
    let first = meeting()
    let cases = [
      [], [meeting(after: 121)], [meeting(calendar: "another")], [meeting(account: "other")],
      [meeting("different-event")],
    ]
    for replacements in cases {
      let store = CalendarPriorityLinks(defaults: MemoryLinkStorage())
      store.set(first, priority: priority.id, now: base)
      let check = try XCTUnwrap(
        store.checks(now: first.endDate, catalog: nil, policy: .init(), force: false).first)
      XCTAssertNil(store.verify(check, events: replacements, now: first.endDate, policy: .init()))
      XCTAssertEqual(store.count, 0)
      XCTAssertTrue(store.meetings.isEmpty)
    }
  }

  func testVerifiedEndReturnsOnceOnlyAndHonorsLaterSelection() throws {
    let first = meeting()
    for cancelled in [true, false] {
      let store = CalendarPriorityLinks(defaults: nil)
      store.set(first, priority: priority.id, now: base)
      if cancelled { store.cancelPendingReturns() }
      let now = first.endDate.addingTimeInterval(2)
      let check = try XCTUnwrap(
        store.checks(now: now, catalog: nil, policy: .init(), force: false).first)
      XCTAssertEqual(
        store.verify(check, events: [first], now: now, policy: .init()),
        cancelled ? nil : priority.id)
      XCTAssertNil(store.verify(check, events: [first], now: now, policy: .init()))
      XCTAssertEqual(store.count, 0)
    }
  }

  func testChangedEndDelayedWakeAndNewSessionNeverTriggerAnObsoleteReturn() throws {
    let first = meeting()
    let extensionEvent = meeting(duration: 3600, title: "updated")
    let store = CalendarPriorityLinks(defaults: nil)
    store.set(first, priority: priority.id, now: base)
    let check = try XCTUnwrap(
      store.checks(now: first.endDate, catalog: nil, policy: .init(), force: false).first)
    XCTAssertNil(store.verify(check, events: [extensionEvent], now: first.endDate, policy: .init()))
    XCTAssertEqual(store.meetings.first?.end, extensionEvent.endDate)
    XCTAssertEqual(store.meetings.first?.title, "updated")
    let late = extensionEvent.endDate.addingTimeInterval(91)
    XCTAssertNil(store.verify(check, events: [extensionEvent], now: late, policy: .init()))
    XCTAssertTrue(store.meetings.isEmpty)
    store.set(first, priority: priority.id, now: base)
    store.clearContent()
    XCTAssertNil(store.verify(check, events: [first], now: first.endDate, policy: .init()))
  }

  func testHiddenSourcesAreNeverQueriedAndOldRecordsRemainBounded() throws {
    let storage = MemoryLinkStorage()
    let store = CalendarPriorityLinks(defaults: storage)
    for index in 0..<(CalendarPriorityLinks.limit + 8) {
      store.set(meeting("\(index)"), priority: priority.id, now: base)
    }
    XCTAssertEqual(store.count, CalendarPriorityLinks.limit)
    XCTAssertEqual(store.meetings.count, CalendarPriorityLinks.limit)
    let source = try XCTUnwrap(meeting().source)
    for mode in [CalendarVisibility.hidden, .compact] {
      var options = IslandOptions()
      options.calendarVisibility[source.id] = mode
      let checks = store.checks(
        now: base, catalog: [source], policy: .init(options: options), force: true)
      XCTAssertTrue(checks.isEmpty)
      XCTAssertTrue(store.meetings.isEmpty)
    }
    let after = base.addingTimeInterval(2 * 86_400)
    XCTAssertTrue(store.checks(now: after, catalog: [source], policy: .init(), force: true).isEmpty)
    XCTAssertEqual(store.count, 0)
    XCTAssertTrue(storage.values.isEmpty)
  }

  func testRehydrationRequiresPermissionAndRevocationDropsAllLinkedPresentationData() async throws {
    let storage = MemoryLinkStorage()
    let provider = AgendaFixture()
    let event = meeting(after: 8 * 86_400)
    let source = try XCTUnwrap(event.source)
    provider.events = [event]
    provider.catalog = [source]
    provider.status = .denied
    CalendarPriorityLinks(defaults: storage).set(event, priority: priority.id, now: base)
    let controller = CalendarSessionCoordinator(
      provider: provider, now: { self.base }, linkDefaults: storage)
    controller.setPriorities([priority])
    controller.setEnabled(true)
    await settle()
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    XCTAssertTrue(provider.requests.isEmpty)
    XCTAssertEqual(provider.prompts, 0)
    provider.status = .fullAccess
    controller.refresh()
    await settle()
    XCTAssertTrue(controller.state.events.isEmpty)
    XCTAssertEqual(controller.linkedMeetings.first?.occurrence, event.occurrence)
    XCTAssertEqual(provider.requests.last?.policy.selectedSources, [source.id])
    XCTAssertFalse(try XCTUnwrap(provider.requests.last).policy.estimatesTravel)
    var options = IslandOptions()
    options.calendarVisibility[source.id] = .hidden
    controller.setPolicy(.init(options: options))
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    await settle()
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    options.calendarVisibility[source.id] = .both
    controller.setPolicy(.init(options: options))
    await settle()
    XCTAssertEqual(controller.linkedMeetings.count, 1)
    provider.status = .denied
    controller.refresh()
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    XCTAssertTrue(controller.agenda.linked.isEmpty)
    XCTAssertEqual(controller.state, .denied)
    controller.setPriorities([])
    XCTAssertEqual(CalendarPriorityLinks(defaults: storage).count, 1)
    controller.setPriorities([], retained: [])
    XCTAssertTrue(storage.values.isEmpty)
  }

  func testLiveLinkUsesExactOccurrenceAndRechecksInsteadOfTrustingATimer() async throws {
    for cancelled in [false, true] {
      let storage = MemoryLinkStorage()
      let provider = AgendaFixture()
      var clock = base
      let event = meeting()
      provider.events = [event]
      provider.catalog = [try XCTUnwrap(event.source)]
      let controller = CalendarSessionCoordinator(
        provider: provider, now: { clock }, linkDefaults: storage)
      var returns: [UUID] = []
      controller.onReturnToPriority = { returns.append($0) }
      controller.setPriorities([priority, other])
      controller.setEnabled(true)
      await settle()
      controller.handle(.link(meeting("forged"), priority.id))
      controller.handle(.link(event, UUID()))
      XCTAssertTrue(controller.linkedMeetings.isEmpty)
      controller.handle(.link(event, priority.id))
      XCTAssertEqual(controller.agenda.linked[event.occurrence], priority.id)
      controller.handle(.link(event, nil))
      XCTAssertTrue(controller.linkedMeetings.isEmpty)
      controller.handle(.link(event, other.id))
      XCTAssertEqual(controller.linkedMeetings.first?.priority, other.id)
      clock = event.endDate
      if cancelled { provider.events = [] }
      controller.refresh(storeChanged: true)
      await settle()
      XCTAssertEqual(returns, cancelled ? [] : [other.id])
      XCTAssertTrue(controller.linkedMeetings.isEmpty)
      XCTAssertTrue(storage.values.isEmpty)
      controller.setEnabled(false)
    }
  }

  func testRevokingAccessDuringAssociationReadRejectsLateResult() async throws {
    let storage = MemoryLinkStorage()
    let provider = AgendaFixture()
    let event = meeting()
    provider.events = [event]
    CalendarPriorityLinks(defaults: storage).set(event, priority: priority.id, now: base)
    let controller = CalendarSessionCoordinator(
      provider: provider, now: { self.base }, linkDefaults: storage,
      onStateChange: { state in
        if state.hasReadableContent { provider.suspendNext = true }
      })
    controller.setPriorities([priority])
    controller.setEnabled(true)
    await settle()
    XCTAssertEqual(provider.requests.count, 2)
    provider.status = .restricted
    provider.resume(with: [event])
    await settle()
    XCTAssertEqual(controller.state, .restricted)
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    XCTAssertTrue(controller.alertEvents.isEmpty)
  }

  func testTemporaryReturnPreservesManualChoiceAndPrivacy() throws {
    let navigation = SurfaceNavigationCoordinator()
    navigation.setAvailability(true, for: .priorities)
    navigation.setAvailability(true, for: .calendar)
    navigation.setAvailability(true, for: .media)
    navigation.select(.calendar)
    let previous = try XCTUnwrap(navigation.beginMeetingReturn())
    XCTAssertEqual(navigation.state.selectedComponent, .priorities)
    navigation.endMeetingReturn(previous)
    XCTAssertEqual(navigation.state.selectedComponent, .calendar)
    let again = try XCTUnwrap(navigation.beginMeetingReturn())
    navigation.select(.media)
    navigation.endMeetingReturn(again)
    XCTAssertEqual(navigation.state.selectedComponent, .media)
    navigation.setLevel(.expanded, cause: .pointer)
    XCTAssertNil(navigation.beginMeetingReturn())
    navigation.setLevel(.compact, cause: .gesture)
    navigation.setShowsFocusTitle(false)
    XCTAssertNil(navigation.beginMeetingReturn())
    XCTAssertEqual(navigation.state.selectedComponent, .media)
  }

  func testLinkedCardPresentationDoesNotEnterTheDocumentOrInactiveDisplay() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: priority.title))
    let state = model.state
    let links = CalendarPriorityLinks(defaults: nil)
    links.set(meeting(), priority: id, now: base)
    model.showCalendarMeetings(links.meetings)
    XCTAssertEqual(model.state, state)
    let item = try XCTUnwrap(model.state.items.first)
    XCTAssertEqual(model.draft(for: item).details, "")
    var content = TopSurfaceContent(
      item: item, position: 1, itemCount: 1, isCurrentFocus: true, isExpanded: true)
    content.linkedMeeting = try XCTUnwrap(links.meetings.first)
    XCTAssertEqual(content.expandedContentClass, .supportingContent)
    let rest = TopSurfacePanelContent.focus(content)
      .atRest(calendar: .disabled, showsFocusTitle: true)
    guard case .focus(let inactive) = rest else { return XCTFail() }
    XCTAssertNil(inactive.linkedMeeting)
    XCTAssertEqual(inactive.expandedContentClass, .titleOnly)
  }

  func testInMemoryHidingDoesNotDestroyAPersistentLinkAndUndoRestoresIt() async {
    let storage = MemoryLinkStorage()
    let event = meeting()
    let provider = AgendaFixture()
    provider.events = [event]
    let controller = CalendarSessionCoordinator(
      provider: provider, now: { self.base }, linkDefaults: storage)
    controller.setPriorities([priority])
    controller.setEnabled(true)
    await settle()
    controller.presentAgenda(true, showMonth: false)
    controller.handle(.details(event.occurrence))
    XCTAssertEqual(controller.agenda.details, event.occurrence)
    controller.handle(.link(event, priority.id))
    XCTAssertNil(controller.agenda.details)
    controller.handle(.hide(event))
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    XCTAssertTrue(controller.agenda.linked.isEmpty)
    XCTAssertEqual(CalendarPriorityLinks(defaults: storage).count, 1)
    controller.handle(.undoHide)
    XCTAssertEqual(controller.linkedMeetings.first?.priority, priority.id)
    controller.setEnabled(false)
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
  }

  func testMeetingDeadlinePerformsItsOwnRecheckWithoutWaitingForCalendarEdits() async throws {
    let event = meeting(after: 0.01, duration: 0.02)
    let provider = AgendaFixture()
    provider.events = [event]
    var clock = base
    let controller = CalendarSessionCoordinator(provider: provider, now: { clock })
    var restored: [UUID] = []
    controller.onReturnToPriority = { restored.append($0) }
    controller.setPriorities([priority])
    controller.setEnabled(true)
    await settle()
    controller.handle(.link(event, priority.id))
    clock = event.endDate
    for _ in 0..<60 where restored.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(restored, [priority.id])
    XCTAssertEqual(provider.requests.count, 2)
    XCTAssertTrue(controller.linkedMeetings.isEmpty)
    controller.setEnabled(false)
  }

  func testDistantLinkCanResolveOnDemandAfterRestartWithoutPersistingRawDates() {
    let storage = MemoryLinkStorage()
    let distant = meeting(after: 600 * 86_400)
    CalendarPriorityLinks(defaults: storage).set(distant, priority: priority.id, now: base)
    let restored = CalendarPriorityLinks(defaults: storage)
    XCTAssertTrue(restored.checks(now: base, catalog: nil, policy: .init(), force: true).isEmpty)
    XCTAssertTrue(restored.resolveVisible([distant], now: base))
    XCTAssertEqual(restored.meetings.first?.priority, priority.id)
  }

  func testArchiveHidesAllMeetingsAndUndoRestoresEveryAssociation() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    XCTAssertEqual(fixture.model.calendarMeetings.count, 2)
    let undo = try fixture.archive()
    XCTAssertTrue(fixture.model.calendarMeetings.isEmpty)
    XCTAssertTrue(fixture.calendar.agenda.linked.isEmpty)
    XCTAssertEqual(fixture.storedCount, 2)
    fixture.model.undoArchive(operationID: undo)
    await settle()
    XCTAssertEqual(
      fixture.model.calendarMeetings.map(\.occurrence),
      fixture.provider.events.map(\.occurrence))
    XCTAssertEqual(fixture.storedCount, 2)
    fixture.timers.fire()
    XCTAssertEqual(fixture.storedCount, 2)
  }

  func testSavedArchiveRetainsLinksUntilUndoExpiresOrIsDismissed() async throws {
    for timeout in [false, true] {
      let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
      await settle()
      fixture.linkAll()
      let undo = try fixture.archive()
      XCTAssertEqual(fixture.storedCount, 2)
      XCTAssertTrue(fixture.store.saved.items.isEmpty)
      if timeout {
        fixture.timers.fire()
      } else {
        fixture.model.dismissArchiveUndo(operationID: undo)
      }
      XCTAssertNil(fixture.model.pendingArchiveUndo)
      XCTAssertEqual(fixture.storedCount, 0)
    }
  }

  func testFailedArchiveSurvivesExpiryAndRestoresBothLinksOnRelaunch() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    fixture.store.fail = true
    _ = try fixture.archive()
    fixture.timers.fire()
    XCTAssertTrue(fixture.model.hasUnsavedState)
    XCTAssertTrue(fixture.model.calendarMeetings.isEmpty)
    XCTAssertEqual(fixture.storedCount, 2)
    let next = try ArchiveLinkFixture(
      events: fixture.provider.events, now: base, storage: fixture.storage, store: fixture.store)
    await settle()
    XCTAssertEqual(next.model.state.currentFocusID, fixture.item)
    XCTAssertEqual(next.model.calendarMeetings.count, 2)
  }

  func testArchiveRetryAndUndoDeadlineCanArriveInEitherOrder() async throws {
    for retryFirst in [false, true] {
      let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
      await settle()
      fixture.linkAll()
      fixture.store.fail = true
      _ = try fixture.archive()
      if !retryFirst { fixture.timers.fire() }
      fixture.model.retrySave()
      XCTAssertEqual(fixture.storedCount, 2)
      fixture.store.fail = false
      fixture.model.retrySave()
      XCTAssertFalse(fixture.model.hasUnsavedState)
      if retryFirst {
        XCTAssertEqual(fixture.storedCount, 2)
        fixture.timers.fire()
      }
      XCTAssertEqual(fixture.storedCount, 0)
    }
  }

  func testArchivedCardCannotReturnWhenItsMeetingEndsDuringUndo() async throws {
    let first = meeting()
    let next = meeting(after: 1200)
    let fixture = try ArchiveLinkFixture(events: [first, next], now: base)
    await settle()
    fixture.linkAll()
    let undo = try fixture.archive()
    fixture.clock.value = first.endDate
    fixture.calendar.refresh(storeChanged: true)
    await settle()
    XCTAssertTrue(fixture.returns.isEmpty)
    XCTAssertEqual(fixture.storedCount, 2)
    fixture.model.undoArchive(operationID: undo)
    await settle()
    XCTAssertTrue(fixture.returns.isEmpty)
    XCTAssertEqual(fixture.model.calendarMeetings.map(\.occurrence), [next.occurrence])
    fixture.clock.value = next.endDate
    fixture.calendar.refresh(storeChanged: true)
    await settle()
    XCTAssertEqual(fixture.returns, [fixture.item])
  }

  func testUndoSaveFailureKeepsAllAssociationsForRetryAndNextLaunch() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    let operation = try fixture.archive()
    fixture.store.fail = true
    fixture.model.undoArchive(operationID: operation)
    await settle()
    XCTAssertTrue(fixture.model.hasUnsavedState)
    XCTAssertEqual(fixture.model.calendarMeetings.count, 2)
    XCTAssertEqual(fixture.storedCount, 2)
    fixture.store.fail = false
    fixture.model.retrySave()
    let next = try ArchiveLinkFixture(
      events: fixture.provider.events, now: base, storage: fixture.storage, store: fixture.store)
    await settle()
    XCTAssertEqual(next.model.calendarMeetings.count, 2)
  }

  func testSecondSavedArchiveFinalizesOnlyThePreviousUndo() async throws {
    let events = [meeting(), meeting(after: 1200), meeting(after: 2400)]
    let fixture = try ArchiveLinkFixture(events: events, now: base)
    await settle()
    let next = try XCTUnwrap(fixture.model.addItem(title: "第二张重点卡片"))
    fixture.calendar.handle(.link(events[0], fixture.item))
    fixture.calendar.handle(.link(events[1], fixture.item))
    fixture.calendar.handle(.link(events[2], next))
    _ = try fixture.archive()
    let stale = fixture.timers.fire
    XCTAssertEqual(fixture.storedCount, 3)
    XCTAssertEqual(fixture.model.calendarMeetings.map(\.priority), [next])
    fixture.model.archiveItem(id: next)
    XCTAssertEqual(fixture.storedCount, 1)
    stale()
    let operation = try XCTUnwrap(fixture.model.pendingArchiveUndo?.operationID)
    fixture.model.undoArchive(operationID: operation)
    await settle()
    XCTAssertEqual(fixture.model.calendarMeetings.map(\.priority), [next])
    XCTAssertEqual(fixture.storedCount, 1)
  }

  func testRelaunchFinalizesOnlyArchiveAlreadyCommittedToTheDocument() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    _ = try fixture.archive()
    XCTAssertEqual(fixture.storedCount, 2)
    let next = try ArchiveLinkFixture(
      events: fixture.provider.events, now: base, storage: fixture.storage, store: fixture.store)
    await settle()
    XCTAssertNil(next.model.pendingArchiveUndo)
    XCTAssertTrue(next.model.state.items.isEmpty)
    XCTAssertTrue(next.model.calendarMeetings.isEmpty)
    XCTAssertEqual(next.storedCount, 0)
  }

  func testDocumentLoadFailureHidesAssociationsWithoutPruningThem() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    fixture.store.failLoad = true
    let failed = try ArchiveLinkFixture(
      events: fixture.provider.events, now: base, storage: fixture.storage, store: fixture.store)
    await settle()
    XCTAssertNotNil(failed.model.persistenceMessage)
    XCTAssertTrue(failed.model.calendarMeetings.isEmpty)
    XCTAssertTrue(failed.calendar.linkedMeetings.isEmpty)
    XCTAssertEqual(failed.provider.requests.count, 1)
    XCTAssertEqual(failed.storedCount, 2)
  }

  func testLateCalendarVerificationCannotRestoreArchivedCard() async throws {
    let original = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    original.linkAll()
    let fixture = try ArchiveLinkFixture(
      events: original.provider.events, now: base, storage: original.storage,
      store: original.store, suspendLinkCheck: true)
    await settle()
    XCTAssertEqual(fixture.provider.requests.count, 2)
    let operation = try fixture.archive()
    fixture.provider.resume(with: original.provider.events)
    await settle()
    XCTAssertTrue(fixture.calendar.linkedMeetings.isEmpty)
    XCTAssertTrue(fixture.returns.isEmpty)
    XCTAssertEqual(fixture.storedCount, 2)
    fixture.model.undoArchive(operationID: operation)
    await settle()
    XCTAssertEqual(fixture.model.calendarMeetings.count, 2)
  }

  func testUndoWithPermissionRevokedDefersRestorationUntilAccessReturns() async throws {
    let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
    await settle()
    fixture.linkAll()
    let operation = try fixture.archive()
    let requestCount = fixture.provider.requests.count
    fixture.provider.status = .denied
    fixture.calendar.refresh()
    fixture.model.undoArchive(operationID: operation)
    await settle()
    XCTAssertTrue(fixture.model.calendarMeetings.isEmpty)
    XCTAssertEqual(fixture.storedCount, 2)
    XCTAssertEqual(fixture.provider.requests.count, requestCount)
    XCTAssertEqual(fixture.provider.prompts, 0)
    fixture.provider.status = .fullAccess
    fixture.calendar.refresh()
    await settle()
    XCTAssertEqual(fixture.model.calendarMeetings.count, 2)
  }

  func testNewInputTakingLastSlotOnlyFinalizesAPersistedArchive() async throws {
    for fail in [false, true] {
      let fixture = try ArchiveLinkFixture(events: [meeting(), meeting(after: 1200)], now: base)
      await settle()
      _ = fixture.model.addItem(title: "第二件")
      _ = fixture.model.addItem(title: "第三件")
      fixture.linkAll()
      fixture.store.fail = fail
      _ = try fixture.archive()
      XCTAssertEqual(fixture.storedCount, 2)
      fixture.model.newItemTitle = "新的草稿"
      XCTAssertNil(fixture.model.pendingArchiveUndo)
      XCTAssertEqual(fixture.storedCount, fail ? 2 : 0)
    }
  }

  private func settle() async {
    for _ in 0..<35 { await Task.yield() }
  }
}

@MainActor
private final class MemoryLinkStorage: CalendarLinkStorage {
  var values: [String: Any] = [:]
  func string(forKey key: String) -> String? { values[key] as? String }
  func data(forKey key: String) -> Data? { values[key] as? Data }
  func set(_ value: Any?, forKey key: String) { values[key] = value }
  func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

@MainActor
private final class ArchiveLinkFixture {
  final class Store: StateStore {
    var saved: Keep3State
    var fail = false
    var failLoad = false
    init(_ state: Keep3State) { saved = state }
    func load() throws -> StateLoadResult {
      if failLoad { throw CocoaError(.fileReadUnknown) }
      return .init(state: saved)
    }
    func save(_ state: Keep3State) throws {
      if fail { throw CocoaError(.fileWriteUnknown) }
      saved = state
    }
  }

  final class Clock {
    var value: Date
    init(_ date: Date) { value = date }
  }

  final class Timers: AppTimerScheduling {
    private final class Token: AppTimerCancellation { func cancel() {} }
    var fire: @MainActor () -> Void = {}
    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
      -> any AppTimerCancellation
    {
      fire = action
      return Token()
    }
  }

  let clock: Clock
  let timers = Timers()
  let item: UUID
  let store: Store
  let storage: MemoryLinkStorage
  let model: AppModel
  let calendar: CalendarSessionCoordinator
  let provider = AgendaFixture()
  var returns: [UUID] = []
  var storedCount: Int { CalendarPriorityLinks(defaults: storage).count }

  init(
    events: [CalendarEvent], now: Date, storage: MemoryLinkStorage = .init(),
    store: Store? = nil, suspendLinkCheck: Bool = false
  ) throws {
    let clock = Clock(now)
    self.clock = clock
    let card = try FocusItem(title: "归档测试")
    self.store = try store ?? Store(Keep3State(items: [card], currentFocusID: card.id))
    self.storage = storage
    model = AppModel(stateStore: self.store, now: { clock.value }, archiveUndoScheduler: timers)
    item = try XCTUnwrap(
      self.store.saved.currentFocusID ?? self.store.saved.archivedItems.first?.id)
    provider.events = events
    calendar = CalendarSessionCoordinator(
      provider: provider, now: { clock.value }, linkDefaults: storage,
      onStateChange: { [provider] state in
        if suspendLinkCheck && state.hasReadableContent && provider.requests.count == 1 {
          provider.suspendNext = true
        }
      })
    calendar.onReturnToPriority = { [weak self] in self?.returns.append($0) }
    calendar.onAgendaChange = { [weak self] in self?.updateMeetings() }
    calendar.bindPriorities(to: model)
    calendar.setEnabled(true)
  }

  private func updateMeetings() {
    model.showCalendarMeetings(calendar.linkedMeetings.filter { $0.end > clock.value })
  }

  func linkAll() {
    for event in provider.events { calendar.handle(.link(event, item)) }
    XCTAssertEqual(storedCount, provider.events.count)
  }

  func archive() throws -> UUID {
    model.archiveItem(id: item)
    return try XCTUnwrap(model.pendingArchiveUndo?.operationID)
  }
}
