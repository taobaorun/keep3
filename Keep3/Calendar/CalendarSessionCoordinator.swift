import Foundation

@MainActor
final class CalendarSessionCoordinator: ObservableObject {
  typealias StateDelivery = (CalendarSessionState) -> Void

  private static let queryDuration: TimeInterval = 24 * 60 * 60
  nonisolated private static let maximumEventCount = 5

  private let provider: any CalendarEventProviding
  private let now: () -> Date
  private let onStateChange: StateDelivery

  private var generation: UInt64 = 0
  private var refreshTask: Task<Void, Never>?
  private var permissionWatch: Task<Void, Never>?
  private var lastEvents: [CalendarEvent] = []
  private(set) var compactEvents: [CalendarEvent] = []
  @Published private(set) var sources: [CalendarSource] = []
  private var policy = CalendarReadPolicy()
  private var activityEvents: [CalendarEvent] = []
  private var catalog: [CalendarSource]?
  private var agendaVisible = false
  private var details: CalendarEvent.Occurrence?
  private var defaultMonth = false
  private var followsToday = false
  private var month: CalendarMonth?
  private var monthEvents: [CalendarEvent] = []
  private var monthIndex: CalendarMonthIndex?
  private var monthTask: Task<Void, Never>?
  private var monthGeneration: UInt64 = 0
  private var monthRefresh: UInt64?
  private var priorities: [CalendarPriorityChoice] = []
  private var hidden: [(occurrence: CalendarEvent.Occurrence, expiry: Date)] = []
  private var muted: [CalendarEvent.Occurrence: Date] = [:]
  private let links: CalendarPriorityLinks
  private var linkTask: Task<Void, Never>?
  private var linkDeadline: Task<Void, Never>?
  private var linkGeneration: UInt64 = 0
  private var linksNeedCheck = true
  var onAgendaChange: () -> Void = {}
  var onReturnToPriority: (UUID) -> Void = { _ in }

  var linkedMeetings: [CalendarLinkedMeeting] {
    guard isAuthorized else { return [] }
    let hidden = Set(hidden.map(\.occurrence))
    return links.meetings.filter { !hidden.contains($0.occurrence) }
  }

  var alertEvents: [CalendarEvent] {
    guard isAuthorized else { return [] }
    let date = now()
    return activityEvents.filter {
      !$0.isAllDay && $0.endDate > date && policy.permits($0.source?.id, compact: true)
        && muted[$0.occurrence] == nil && !isHidden($0)
    }
  }

  func prepareAlerts(journey: IslandJourney?, options: IslandOptions) -> [CalendarEvent] {
    let events = alertEvents
    // The compact five-row limit governs display only. A later physical
    // meeting can require an earlier departure than any visible event.
    journey?.plan(events: events, options: options, now: now())
    return events
  }

  func setPolicy(_ newValue: CalendarReadPolicy) {
    guard newValue != policy else { return }
    policy = newValue
    clearReadings()
    if isEnabled && state != .disabled {
      publish(.loading)
      refresh()
    }
  }

  /// Recheck access at the point of use as well as after every asynchronous read.
  /// A permission change may be delivered before the next store notification.
  @discardableResult
  func validateAccess() -> Bool {
    guard isEnabled else { return false }
    let authorization = provider.authorizationStatus()
    guard authorization == .fullAccess else {
      clearAndPublishAuthorization(authorization)
      return false
    }
    return true
  }

  var isAuthorized: Bool { isEnabled && provider.authorizationStatus() == .fullAccess }
  @Published private(set) var state: CalendarSessionState = .disabled
  private(set) var isEnabled = false

  init(
    provider: any CalendarEventProviding,
    now: @escaping () -> Date = Date.init,
    linkDefaults: (any CalendarLinkStorage)? = nil,
    onStateChange: @escaping StateDelivery = { _ in }
  ) {
    self.provider = provider
    links = CalendarPriorityLinks(defaults: linkDefaults)
    self.now = now
    self.onStateChange = onStateChange
  }

  func setEnabled(_ isEnabled: Bool) {
    guard self.isEnabled != isEnabled else {
      return
    }
    self.isEnabled = isEnabled
    invalidateWork()

    guard isEnabled else {
      clearDismissals()
      lastEvents = []
      publish(.disabled)
      return
    }
    startRefresh(requestAccess: false)
  }

  func requestAccessFromSettings() {
    guard isEnabled else {
      return
    }
    invalidateWork()
    startRefresh(requestAccess: true)
  }

  func refresh(storeChanged: Bool = false) {
    guard isEnabled else {
      return
    }
    invalidateWork()
    guard validateAccess() else { return }
    if storeChanged {
      linksNeedCheck = true
      cancelLinkWork()
      if month != nil { loadMonth(clear: true) }
    }
    startRefresh(requestAccess: false)
  }

  func invalidateAndClear() {
    invalidateWork()
    lastEvents = []
    publish(.disabled)
  }

  private func startRefresh(requestAccess: Bool) {
    let candidateGeneration = generation
    refreshTask = Task { @MainActor [weak self] in
      await self?.refresh(
        requestAccess: requestAccess,
        generation: candidateGeneration
      )
    }
  }

  private func refresh(
    requestAccess: Bool,
    generation candidateGeneration: UInt64
  ) async {
    var authorization = provider.authorizationStatus()

    if authorization == .notDetermined, requestAccess {
      publish(.requestingPermission)
      do {
        _ = try await provider.requestFullAccess()
      } catch {
        guard accepts(candidateGeneration) else {
          return
        }
        lastEvents = []
        publish(.failed(.authorizationRequestFailed))
        return
      }
      guard accepts(candidateGeneration) else {
        return
      }
      authorization = provider.authorizationStatus()
    }

    guard accepts(candidateGeneration) else {
      return
    }
    switch authorization {
    case .notDetermined:
      lastEvents = []
      publish(.needsPermission)
      return
    case .restricted:
      lastEvents = []
      publish(.restricted)
      return
    case .denied:
      lastEvents = []
      publish(.denied)
      return
    case .fullAccess:
      break
    }

    if !state.hasReadableContent {
      publish(.loading)
    } else {
      publish(
        .content(
          events: lastEvents,
          isRefreshing: true,
          refreshFailure: nil
        )
      )
    }

    let startDate = now()
    let endDate = startDate.addingTimeInterval(Self.queryDuration)
    do {
      let events = try await provider.events(
        from: startDate,
        through: endDate, policy: policy
      )
      guard accepts(candidateGeneration) else {
        return
      }
      let currentAuthorization = provider.authorizationStatus()
      guard currentAuthorization == .fullAccess else {
        clearAndPublishAuthorization(currentAuthorization)
        return
      }
      let available = await provider.calendarSources()
      guard accepts(candidateGeneration) else { return }
      guard validateAccess() else { return }
      catalog = available
      var known: Set<String> = []
      sources = (available ?? events.compactMap(\.source)).filter { known.insert($0.id).inserted }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      hidden.removeAll { $0.expiry <= startDate }
      muted = muted.filter { $0.value > startDate }
      var seen: Set<CalendarEvent.Occurrence> = []
      activityEvents = events.filter {
        $0.endDate > startDate && $0.startDate < endDate
          && (policy.permits($0.source?.id, compact: true)
            || policy.permits($0.source?.id, compact: false))
          && seen.insert($0.occurrence).inserted
      }.sorted(by: Self.chronological)
      publishActivity()
      guard accepts(candidateGeneration) else { return }
      refreshMonthIfNeeded()
      checkLinks()
    } catch {
      guard accepts(candidateGeneration) else {
        return
      }
      let currentAuthorization = provider.authorizationStatus()
      guard currentAuthorization == .fullAccess else {
        clearAndPublishAuthorization(currentAuthorization)
        return
      }
      if lastEvents.isEmpty {
        publish(.failed(.queryFailed))
      } else {
        publish(
          .content(
            events: lastEvents,
            isRefreshing: false,
            refreshFailure: .queryFailed
          )
        )
      }
    }
  }

  private func publishActivity(force: Bool = false) {
    let date = now()
    let end = date.addingTimeInterval(Self.queryDuration)
    let events = activityEvents.filter { !isHidden($0) }
    let compact = Self.relevantEvents(
      events.filter { policy.includes($0, compact: true, at: date) }, from: date, through: end)
    lastEvents = Self.relevantEvents(
      events.filter { policy.includes($0, compact: false, at: date) }, from: date, through: end)
    let changed = compactEvents != compact
    compactEvents = compact
    let previous = state
    publish(.content(events: lastEvents, isRefreshing: false, refreshFailure: nil))
    if (changed || force) && previous == state { onStateChange(state) }
  }

  nonisolated static func relevantEvents(
    _ events: [CalendarEvent],
    from startDate: Date,
    through endDate: Date
  ) -> [CalendarEvent] {
    let overlapping = events.filter {
      $0.endDate > startDate && $0.startDate < endDate
    }
    let ongoingTimed =
      overlapping
      .filter {
        !$0.isAllDay
          && $0.startDate <= startDate
          && $0.endDate > startDate
      }
      .sorted(by: chronological)
    let upcomingTimed =
      overlapping
      .filter { !$0.isAllDay && $0.startDate > startDate }
      .sorted(by: chronological)
    let allDay =
      overlapping
      .filter(\.isAllDay)
      .sorted(by: chronological)
    return Array(
      (ongoingTimed + upcomingTimed + allDay)
        .prefix(Self.maximumEventCount)
    )
  }

  nonisolated private static func chronological(
    _ lhs: CalendarEvent,
    _ rhs: CalendarEvent
  ) -> Bool {
    if lhs.startDate == rhs.startDate {
      return lhs.endDate < rhs.endDate
    }
    return lhs.startDate < rhs.startDate
  }

  private func invalidateWork() {
    generation &+= 1
    refreshTask?.cancel()
    refreshTask = nil
  }

  private func clearAndPublishAuthorization(
    _ authorization: CalendarAuthorizationState
  ) {
    if authorization != .fullAccess {
      invalidateWork()
      clearDismissals()
    }
    lastEvents = []
    switch authorization {
    case .notDetermined:
      publish(.needsPermission)
    case .restricted:
      publish(.restricted)
    case .denied:
      publish(.denied)
    case .fullAccess:
      break
    }
  }

  private func accepts(_ candidateGeneration: UInt64) -> Bool {
    isEnabled
      && generation == candidateGeneration
      && !Task.isCancelled
  }

  private func publish(_ state: CalendarSessionState) {
    switch state {
    case .content:
      // System Settings can revoke access without sending a store edit.
      // This inexpensive status check never requests access or reads events.
      if permissionWatch == nil {
        permissionWatch = Task { @MainActor [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3), tolerance: .milliseconds(300)) } catch {
              return
            }
            guard self?.validateAccess() == true else { return }
          }
        }
      }
    case .loading: break
    default:
      clearReadings()
      if state != .disabled { clearDismissals() }
    }
    guard self.state != state else {
      return
    }
    self.state = state
    onStateChange(state)
  }
}

extension CalendarSessionCoordinator {
  func bindPriorities(to model: AppModel) {
    model.onCalendarPrioritiesChange = { [weak self] visible, retained in
      self?.setPriorities(visible, retained: retained)
    }
  }

  // A change to the picker alone cannot authorize deleting saved associations.
  func setPriorities(_ values: [CalendarPriorityChoice], retained: Set<UUID>? = nil) {
    let active = Set(values.map(\.id))
    let membershipChanged = Set(priorities.map(\.id)) != active
    let changed = priorities != values
    priorities = values
    if membershipChanged {
      if linkTask != nil { linksNeedCheck = true }
      cancelLinkWork()
    }
    links.setActivePriorities(active)
    if let retained { links.retain(priorities: retained) }
    if membershipChanged { checkLinks() }
    if changed { onAgendaChange() }
  }

  func cancelPendingReturns() { links.cancelPendingReturns() }

  func unlinkMeeting(_ id: Data) {
    links.unlink(id)
    scheduleLinkCheck()
    onAgendaChange()
  }

  /// Called before constructing the active panel payload. No month read occurs
  /// while showing a compact, inactive, paired or hidden calendar.
  func presentAgenda(_ visible: Bool, showMonth: Bool) {
    let allowed = visible && isAuthorized && state.hasReadableContent
    guard allowed != agendaVisible || defaultMonth != showMonth else { return }
    agendaVisible = allowed
    defaultMonth = showMonth
    closeMonth()
    if allowed && showMonth { select(now()) }
  }

  var agenda: CalendarAgendaSnapshot {
    guard isAuthorized else { return .init() }
    let visibleEvents = month.flatMap { monthIndex?.events[$0.selection] } ?? []
    let visible = Set((lastEvents + visibleEvents).map(\.occurrence))
    var linked: [CalendarEvent.Occurrence: UUID] = [:]
    for meeting in linkedMeetings where visible.contains(meeting.occurrence) {
      linked[meeting.occurrence] = meeting.priority
    }
    return CalendarAgendaSnapshot(
      month: month, dayEvents: visibleEvents, priorities: priorities,
      linked: linked, muted: visible.intersection(muted.keys), canUndoHide: !hidden.isEmpty,
      details: details.flatMap { visible.contains($0) ? $0 : nil })
  }

  func canOpen(_ event: CalendarEvent) -> Bool {
    guard isAuthorized, !isHidden(event) else { return false }
    return compactEvents.contains(event) || lastEvents.contains(event)
      || (agendaVisible && agenda.dayEvents.contains(event))
  }

  func handle(_ action: CalendarAgendaAction) {
    guard validateAccess() else { return }
    switch action {
    case .select(let date):
      guard agendaVisible else { return }
      select(date)
    case .upcoming:
      closeMonth()
    case .details(let occurrence):
      guard agendaVisible else { return }
      details = occurrence
    case .retry:
      if month != nil { loadMonth(clear: true) } else { refresh() }
    case .hide(let event):
      guard canOpen(event) else { return }
      details = nil
      hidden.append((event.occurrence, max(event.endDate, now().addingTimeInterval(86_400))))
      refreshDismissals()
    case .undoHide:
      guard hidden.popLast() != nil else { return }
      refreshDismissals()
    case .toggleMute(let event):
      guard canOpen(event), event.endDate > now(), !event.isAllDay else { return }
      muted[event.occurrence] = muted[event.occurrence] == nil ? event.endDate : nil
      publishActivity(force: true)
    case .dismissReminder(let event):
      guard alertEvents.contains(where: { $0.occurrence == event.occurrence }) else { return }
      muted[event.occurrence] = event.endDate
      publishActivity(force: true)
    case .link(let event, let priority):
      guard canOpen(event), policy.permits(event.source?.id, compact: false),
        priority == nil || priorities.contains(where: { $0.id == priority })
      else { return }
      details = nil
      links.set(event, priority: priority, now: now())
      scheduleLinkCheck()
    }
    onAgendaChange()
  }

  private func isHidden(_ event: CalendarEvent) -> Bool {
    hidden.contains { $0.occurrence == event.occurrence }
  }

  private func refreshDismissals() {
    if let month, monthIndex != nil {
      monthIndex = CalendarMonthIndex(
        events: monthEvents, month: month, policy: policy,
        excluding: Set(hidden.map(\.occurrence)))
      self.month?.markers = monthIndex?.markers ?? [:]
    }
    publishActivity(force: true)
  }

  private func clearDismissals() {
    muted.removeAll()
    hidden.removeAll()
  }

  private func clearReadings() {
    permissionWatch?.cancel()
    permissionWatch = nil
    lastEvents = []
    compactEvents = []
    activityEvents = []
    sources = []
    catalog = nil
    agendaVisible = false
    closeMonth()
    cancelLinkWork()
    links.clearContent()
    linksNeedCheck = true
  }

  private func select(_ date: Date) {
    details = nil
    let calendar = Calendar.current
    followsToday = calendar.isDate(date, inSameDayAs: now())
    if let current = month, current.calendar == calendar, current.contains(date) {
      month?.selection = calendar.startOfDay(for: date)
      return
    }
    closeMonth()
    month = CalendarMonth(selecting: date, calendar: calendar)
    loadMonth(clear: true)
  }

  private func refreshMonthIfNeeded() {
    guard let month else { return }
    if month.calendar != Calendar.current
      || (followsToday && !month.calendar.isDate(month.selection, inSameDayAs: now()))
    {
      select(followsToday ? now() : month.selection)
    }
    if monthTask == nil && monthRefresh != generation { loadMonth(clear: false) }
  }

  private func closeMonth() {
    details = nil
    monthGeneration &+= 1
    monthTask?.cancel()
    monthTask = nil
    monthIndex = nil
    monthRefresh = nil
    monthEvents = []
    month = nil
  }

  private func loadMonth(clear: Bool) {
    guard agendaVisible, isAuthorized, let target = month else { return }
    if clear {
      monthEvents = []
      monthIndex = nil
      month?.markers = [:]
    }
    month?.isLoading = true
    month?.failed = false
    monthGeneration &+= 1
    let token = monthGeneration
    monthRefresh = generation
    let policy = policy.agenda()
    monthTask?.cancel()
    monthTask = Task { @MainActor [weak self, provider] in
      guard !Task.isCancelled, self?.validateAccess() == true else { return }
      let events: [CalendarEvent]?
      do {
        events = try await provider.events(
          from: target.interval.start, through: target.interval.end, policy: policy)
      } catch {
        events = nil
      }
      guard let self, !Task.isCancelled, self.monthGeneration == token, self.validateAccess()
      else { return }
      let values = (events ?? []).filter { policy.permits($0.source?.id, compact: false) }
      let excluded = Set(self.hidden.map(\.occurrence))
      let index: CalendarMonthIndex
      if values.count > 80 {
        index = await CalendarMonthIndex.prepare(
          events: values, month: target, policy: policy, excluding: excluded)
      } else {
        index = CalendarMonthIndex(
          events: values, month: target, policy: policy, excluding: excluded)
      }
      guard !Task.isCancelled, self.monthGeneration == token, self.validateAccess() else { return }
      self.monthTask = nil
      self.month?.isLoading = false
      self.month?.failed = events == nil
      self.monthEvents = values
      self.monthIndex = index
      self.month?.markers = index.markers
      if excluded != Set(self.hidden.map(\.occurrence)) { self.refreshDismissals() }
      if self.links.resolveVisible(values, now: self.now()) { self.scheduleLinkCheck() }
      self.onAgendaChange()
    }
  }
}

extension CalendarSessionCoordinator {
  private func cancelLinkWork() {
    linkGeneration &+= 1
    linkTask?.cancel()
    linkDeadline?.cancel()
    linkTask = nil
    linkDeadline = nil
  }

  private func scheduleLinkCheck() {
    linkDeadline?.cancel()
    linkDeadline = nil
    guard isAuthorized, let next = links.meetings.map(\.end).min() else { return }
    let delay = max(0.2, next.timeIntervalSince(now()) + 0.05)
    linkDeadline = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      self?.checkLinks()
    }
  }

  private func checkLinks() {
    guard state.hasReadableContent, validateAccess(), linkTask == nil else { return }
    let before = links.meetings
    let checks = links.checks(now: now(), catalog: catalog, policy: policy, force: linksNeedCheck)
    linksNeedCheck = false
    if before != links.meetings { onAgendaChange() }
    guard !checks.isEmpty else {
      scheduleLinkCheck()
      return
    }
    let token = linkGeneration
    linkTask = Task { @MainActor [weak self, provider] in
      for check in checks {
        guard let self, !Task.isCancelled, self.linkGeneration == token, self.validateAccess()
        else { return }
        let scope = self.policy.agenda(sources: check.sourceIDs)
        let events: [CalendarEvent]
        do {
          events = try await provider.events(
            from: check.interval.start, through: check.interval.end, policy: scope)
        } catch {
          guard !Task.isCancelled, self.linkGeneration == token, self.validateAccess() else {
            return
          }
          self.linksNeedCheck = true
          continue
        }
        guard !Task.isCancelled, self.linkGeneration == token, self.validateAccess() else { return }
        let restore = self.links.verify(
          check, events: events, now: self.now(), policy: scope,
          excluding: Set(self.hidden.map(\.occurrence)))
        self.onAgendaChange()
        if let restore { self.onReturnToPriority(restore) }
      }
      guard let self, self.linkGeneration == token else { return }
      self.linkTask = nil
      if !self.linksNeedCheck { self.scheduleLinkCheck() }
    }
  }
}
