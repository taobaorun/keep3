import Foundation

struct CalendarPriorityChoice: Identifiable, Equatable, Sendable {
  let id: UUID
  let title: String
}

enum CalendarAgendaAction: Equatable, Sendable {
  case select(Date)
  case upcoming
  case details(CalendarEvent.Occurrence?)
  case retry
  case hide(CalendarEvent)
  case undoHide
  case toggleMute(CalendarEvent)
  case link(CalendarEvent, UUID?)
  case dismissReminder(CalendarEvent)
}

struct CalendarDayMarker: Equatable, Sendable {
  var count = 0
  var colors: [UInt32] = []

  mutating func include(_ event: CalendarEvent) {
    count += 1
    if let color = event.source?.rgb, colors.count < 3, !colors.contains(color) {
      colors.append(color)
    }
  }
}

/// A local-calendar month. Adjacent months are not loaded to fill leading or
/// trailing cells. Calendar arithmetic keeps midnight boundaries valid on DST days.
struct CalendarMonth: Equatable, Sendable {
  let calendar: Calendar
  let interval: DateInterval
  let days: [Date]
  let leadingCells: Int
  var selection: Date
  var markers: [Date: CalendarDayMarker] = [:]
  var isLoading = true
  var failed = false

  var weekCount: Int { (leadingCells + days.count + 6) / 7 }

  init?(selecting date: Date, calendar: Calendar = .current) {
    guard let interval = calendar.dateInterval(of: .month, for: date),
      let count = calendar.range(of: .day, in: .month, for: date)?.count,
      (1...31).contains(count)
    else { return nil }
    self.calendar = calendar
    self.interval = interval
    selection = calendar.startOfDay(for: date)
    leadingCells =
      (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
    days = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
      .filter { $0 < interval.end }
  }

  func dateInMonth(offset: Int) -> Date {
    calendar.date(byAdding: .month, value: offset, to: selection) ?? selection
  }

  func contains(_ date: Date) -> Bool {
    interval.start <= date && date < interval.end
  }
}

struct CalendarAgendaSnapshot: Equatable, Sendable {
  var month: CalendarMonth?
  var dayEvents: [CalendarEvent] = []
  var priorities: [CalendarPriorityChoice] = []
  var linked: [CalendarEvent.Occurrence: UUID] = [:]
  var muted: Set<CalendarEvent.Occurrence> = []
  var canUndoHide = false
  var details: CalendarEvent.Occurrence?
}

/// Only the selected day and non-textual day markers are passed to a panel.
/// This index is discarded as soon as the visible month changes or closes.
struct CalendarMonthIndex: Sendable {
  private(set) var events: [Date: [CalendarEvent]] = [:]
  private(set) var markers: [Date: CalendarDayMarker] = [:]

  // Large shared calendars are indexed off the main actor.
  static func prepare(
    events: [CalendarEvent], month: CalendarMonth,
    policy: CalendarReadPolicy, excluding hidden: Set<CalendarEvent.Occurrence>
  ) async -> Self {
    Self(events: events, month: month, policy: policy, excluding: hidden)
  }

  init(
    events: [CalendarEvent], month: CalendarMonth,
    policy: CalendarReadPolicy, excluding hidden: Set<CalendarEvent.Occurrence>
  ) {
    let calendar = month.calendar
    var seen: Set<CalendarEvent.Occurrence> = []
    let ordered = events.sorted { $0.startDate < $1.startDate }
    for event in ordered {
      if Task.isCancelled { break }
      guard policy.permits(event.source?.id, compact: false),
        event.startDate < month.interval.end,
        event.endDate > month.interval.start || event.startDate == month.interval.start,
        !hidden.contains(event.occurrence), seen.insert(event.occurrence).inserted
      else { continue }
      var day = max(calendar.startOfDay(for: event.startDate), month.interval.start)
      repeat {
        self.events[day, default: []].append(event)
        markers[day, default: CalendarDayMarker()].include(event)
        guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
        day = next
      } while day < event.endDate && day < month.interval.end
    }
  }
}

struct CalendarAgendaSection: Equatable, Identifiable, Sendable {
  let id: Date
  var allDay: [CalendarEvent] = []
  var timed: [CalendarEvent] = []

  static func make(
    events: [CalendarEvent], selection: Date?, now: Date, calendar: Calendar
  ) -> [Self] {
    var groups: [Date: Self] = [:]
    for event in events {
      let day = selection ?? calendar.startOfDay(for: max(event.startDate, now))
      if event.isAllDay {
        groups[day, default: Self(id: day)].allDay.append(event)
      } else {
        groups[day, default: Self(id: day)].timed.append(event)
      }
    }
    return groups.values.sorted { $0.id < $1.id }
  }
}

struct CalendarEventProgress: Equatable, Sendable {
  let fraction: Double?
  let text: String

  init(_ event: CalendarEvent, now: Date) {
    if event.isAllDay {
      fraction = nil
      text = "全天"
    } else if now >= event.endDate {
      fraction = nil
      text = "已结束"
    } else if now >= event.startDate {
      fraction =
        now.timeIntervalSince(event.startDate) / event.endDate.timeIntervalSince(event.startDate)
      text = "剩 " + Self.duration(event.endDate.timeIntervalSince(now))
    } else {
      fraction = nil
      text = Self.duration(event.startDate.timeIntervalSince(now)) + "后"
    }
  }

  private static func duration(_ seconds: TimeInterval) -> String {
    if seconds < 60 { return "\(Int(ceil(seconds))) 秒" }
    let minutes = Int(ceil(seconds / 60))
    if minutes < 60 { return "\(minutes) 分钟" }
    if minutes < 1440 {
      let rest = minutes % 60
      return "\(minutes / 60) 小时" + (rest == 0 ? "" : "\(rest)分")
    }
    return "\(minutes / 1440) 天"
  }
}
