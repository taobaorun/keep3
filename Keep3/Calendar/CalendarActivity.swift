import Foundation

enum CalendarVisibility: String, Codable, CaseIterable, Sendable {
  case both, compact, expanded, hidden

  var title: String {
    switch self {
    case .both: "两处都显示"
    case .compact: "仅在顶部"
    case .expanded: "仅在展开后"
    case .hidden: "隐藏"
    }
  }
}

struct CalendarSource: Equatable, Sendable, Identifiable {
  let id: String
  let name: String
  let rgb: UInt32?
  var accountID: String? = nil
}

struct MeetingLink: Equatable, Sendable {
  let url: URL
  let provider: String

  init?(_ value: URL?) {
    guard let value, value.absoluteString.utf8.count < 2048,
      value.scheme?.lowercased() == "https", value.port == nil || value.port == 443,
      value.user == nil, value.password == nil, let host = value.host?.lowercased(),
      value.path.count > 1
    else { return nil }
    let path = value.path.lowercased()
    switch host {
    case "meet.google.com": provider = "Google Meet"
    case "teams.microsoft.com", "teams.live.com":
      guard path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/") else { return nil }
      provider = "Teams"
    case "facetime.apple.com":
      guard path.hasPrefix("/join") else { return nil }
      provider = "FaceTime"
    default:
      if host == "zoom.us" || host.hasSuffix(".zoom.us") || host.hasSuffix(".zoom.com"),
        path.hasPrefix("/j/") || path.hasPrefix("/my/") || path.hasPrefix("/wc/")
      {
        provider = "Zoom"
      } else if host.hasSuffix(".webex.com"),
        path.contains("/meet/") || path.contains("/join/")
          || path.contains("/j.php")
      {
        provider = "Webex"
      } else {
        return nil
      }
    }
    url = value
  }
}

extension CalendarEvent {
  struct Occurrence: Equatable, Hashable, Sendable {
    let id: String
    let start: Date
    var calendarID: String? = nil
    var accountID: String? = nil
  }

  var occurrence: Occurrence {
    Occurrence(id: id, start: startDate, calendarID: source?.id, accountID: source?.accountID)
  }

  func isActive(at date: Date, options: IslandOptions) -> Bool {
    !isAllDay && endDate > date
      && startDate.timeIntervalSince(date) <= options.calendarLeadMinutes * 60
      && (options.showOngoing || startDate > date)
  }
}

/// Periodic health checks cover permission changes and empty days. A nearer
/// event boundary always wins so the control doesn't depend on calendar edits.
struct CalendarAlertPlan {
  private(set) var shown: [CalendarEvent.Occurrence: Date] = [:]
  private var started: [CalendarEvent.Occurrence: Date] = [:]
  private var departures: Set<CalendarEvent.Occurrence> = []

  mutating func evaluate(
    events: [CalendarEvent], now: Date, options: IslandOptions,
    travelTime: [CalendarEvent.Occurrence: TimeInterval] = [:],
    pendingRoutes: Set<CalendarEvent.Occurrence> = [],
    deliver: (IslandNotice) -> Bool = { _ in true }
  ) -> (notice: IslandNotice?, refresh: TimeInterval, retry: TimeInterval?) {
    let policy = CalendarReadPolicy(options: options)
    let current = events.filter {
      $0.endDate > now && !$0.isAllDay && policy.permits($0.source?.id, compact: true)
    }
    // The five visible rows may change before an occurrence expires. Keep
    // only the identifiers and deadlines needed to suppress a repeat notice.
    shown = shown.filter { $0.value > now }
    started = started.filter { $0.value > now }
    departures = departures.filter { $0.start > now }
    var delay: TimeInterval = 300
    var starts: [IslandNotice] = []
    var trips: [CalendarEvent] = []
    var previews: [CalendarEvent] = []
    for event in current {
      let seconds = event.startDate.timeIntervalSince(now)
      let lead = seconds - options.calendarLeadMinutes * 60
      let travel = travelTime[event.occurrence] ?? options.travelMinutes * 60
      let leave = seconds - travel - options.departureBufferMinutes * 60
      var boundaries = [lead, seconds, event.endDate.timeIntervalSince(now)]
      if options.departureReminder, event.hasDestination, event.meeting == nil,
        !pendingRoutes.contains(event.occurrence)
      {
        boundaries.append(leave)
        if seconds > 0, leave <= 0, !departures.contains(event.occurrence) {
          trips.append(event)
        }
      }
      // A short grace period accommodates a delayed refresh or wake. Never
      // replay an entire morning of reminders or send a preview after the start.
      if options.calendarAtStart, (-90...0).contains(seconds), started[event.occurrence] == nil {
        var reminder = event
        reminder.isStartReminder = true
        starts.append(.calendar(reminder))
      }
      if options.calendarPeek, seconds > 0, lead <= 0,
        shown[event.occurrence] == nil
      {
        previews.append(event)
      }
      for boundary in boundaries where boundary > 0 { delay = min(delay, boundary) }
    }
    let refresh = max(0.25, delay + 0.05)
    let offers = starts + trips.map(IslandNotice.departure) + previews.map(IslandNotice.calendar)
    guard let first = offers.first else { return (nil, refresh, nil) }
    guard deliver(first) else { return (nil, refresh, 2) }
    switch first {
    case .departure(let event): departures.insert(event.occurrence)
    case .calendar(let event) where event.isStartReminder: started[event.occurrence] = event.endDate
    case .calendar(let event): shown[event.occurrence] = event.endDate
    default: break
    }
    let retry = offers.count > 1 ? first.duration(using: options) + 0.15 : nil
    return (first, refresh, retry)
  }
}

/// Restrict sensitive fields before EventKit values leave the worker.
struct CalendarReadPolicy: Equatable, Sendable {
  let visibility: [String: CalendarVisibility]
  let showOngoing: Bool
  private(set) var estimatesTravel: Bool
  private(set) var expandedOnly = false
  private(set) var selectedSources: Set<String>?

  func agenda(sources: Set<String>? = nil) -> Self {
    var copy = self
    copy.expandedOnly = true
    copy.estimatesTravel = false
    copy.selectedSources = sources
    return copy
  }

  func permits(_ sourceID: String?, compact: Bool) -> Bool {
    if let selectedSources, !selectedSources.contains(sourceID ?? "") { return false }
    let mode = sourceID.flatMap { visibility[$0] } ?? .both
    return mode == .both || mode == (compact ? .compact : .expanded)
  }

  init(options: IslandOptions = .init()) {
    visibility = options.calendarVisibility
    showOngoing = options.showOngoing
    estimatesTravel = options.departureReminder && options.estimateTravel
  }

  func destination(
    for sourceID: String?, eligible: Bool, read: () -> CalendarDestination?
  ) -> CalendarDestination? {
    guard estimatesTravel, eligible else { return nil }
    let mode = sourceID.flatMap { visibility[$0] } ?? .both
    return mode == .both || mode == .compact ? read() : nil
  }

  func includes(_ event: CalendarEvent, compact: Bool, at date: Date) -> Bool {
    guard event.endDate > date, showOngoing || event.isAllDay || event.startDate > date else {
      return false
    }
    return permits(event.source?.id, compact: compact)
  }
}
