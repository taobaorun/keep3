import CryptoKit
import Foundation

/// A projection for a priority card. Never copy a calendar field into the card
/// draft, the application document, an export or a lock-screen widget.
struct CalendarLinkedMeeting: Equatable, Identifiable, Sendable {
  let id: Data
  let priority: UUID
  let occurrence: CalendarEvent.Occurrence
  let title: String
  let end: Date

  var start: Date { occurrence.start }
  var label: String {
    start.formatted(date: .abbreviated, time: .shortened) + " · " + title
  }
}

@MainActor
protocol CalendarLinkStorage {
  func string(forKey key: String) -> String?
  func data(forKey key: String) -> Data?
  func set(_ value: Any?, forKey key: String)
  func removeObject(forKey key: String)
}

extension UserDefaults: CalendarLinkStorage {}

@MainActor
final class CalendarPriorityLinks {
  private struct Record: Codable, Equatable {
    let key: Data
    let source: Data
    let day: Data
    let lastDay: Data
    let priority: UUID
  }

  struct Check: Equatable {
    let interval: DateInterval
    let keys: Set<Data>
    let sourceIDs: Set<String>?
  }

  private static let key = "calendar.priorityLinks.v1"
  private static let saltKey = "calendar.prioritySalt.v1"
  static let limit = 96
  private let defaults: (any CalendarLinkStorage)?
  private let salt: String
  private var records: [Record]
  private var activePriorities: Set<UUID>?
  private var resolved: [Data: CalendarLinkedMeeting] = [:]
  private var cancelledReturns: Set<Data> = []
  private var dayCache: [Data: Int] = [:]
  private var indexedDay: Int?

  init(defaults: (any CalendarLinkStorage)?) {
    self.defaults = defaults
    salt = defaults?.string(forKey: Self.saltKey) ?? UUID().uuidString
    if let data = defaults?.data(forKey: Self.key),
      let saved = try? JSONDecoder().decode([Record].self, from: data)
    {
      records = Array(saved.suffix(Self.limit))
    } else {
      records = []
    }
  }

  var meetings: [CalendarLinkedMeeting] {
    resolved.values.sorted {
      if $0.start == $1.start { return $0.end < $1.end }
      return $0.start < $1.start
    }
  }

  var count: Int { records.count }

  func set(_ event: CalendarEvent, priority: UUID?, now: Date) {
    let key = identifier(event.occurrence)
    guard let priority else {
      unlink(key)
      return
    }
    guard event.endDate > now, !event.isAllDay else { return }
    let record = Record(
      key: key, source: sourceIdentifier(event.source),
      day: dayIdentifier(utcDay(event.startDate)), lastDay: dayIdentifier(utcDay(event.endDate)),
      priority: priority)
    records.removeAll { $0.key == key }
    records.append(record)
    if records.count > Self.limit { records.removeFirst() }
    cancelledReturns.remove(key)
    resolved[key] = meeting(event, record)
    save()
  }

  func unlink(_ key: Data) {
    guard records.contains(where: { $0.key == key }) else { return }
    records.removeAll { $0.key == key }
    save()
  }

  /// Keep the opaque association through undo or a failed save. Dropping its
  /// live projection also prevents replaying a meeting that ended while archived.
  func setActivePriorities(_ active: Set<UUID>) {
    guard activePriorities != active else { return }
    activePriorities = active
    resolved = resolved.filter { active.contains($0.value.priority) }
  }

  private func isActive(_ record: Record) -> Bool {
    activePriorities?.contains(record.priority) ?? true
  }

  func retain(priorities: Set<UUID>) {
    let count = records.count
    records.removeAll { !priorities.contains($0.priority) }
    if count != records.count { save() }
  }

  func clearContent() {
    resolved.removeAll()
    indexedDay = nil
    dayCache.removeAll()
  }

  func cancelPendingReturns() {
    cancelledReturns.formUnion(records.map(\.key))
  }

  /// Selecting a distant month can resolve a link beyond the active date
  /// lookup window without an unbounded search or any extra EventKit read.
  func resolveVisible(_ events: [CalendarEvent], now: Date) -> Bool {
    guard records.contains(where: { isActive($0) && resolved[$0.key] == nil }) else { return false }
    var changed = false
    for event in events where event.endDate > now && !event.isAllDay {
      let key = identifier(event.occurrence)
      guard resolved[key] == nil, let record = records.first(where: { $0.key == key }),
        isActive(record)
      else {
        continue
      }
      resolved[key] = meeting(event, record)
      changed = true
      if records.count == resolved.count { break }
    }
    return changed
  }

  /// Date buckets contain only salted digests. Match them locally before
  /// requesting a bounded window. The provider never has to scan years of data.
  func checks(
    now: Date, catalog: [CalendarSource]?, policy: CalendarReadPolicy, force: Bool
  ) -> [Check] {
    guard records.contains(where: isActive) else { return [] }
    let today = utcDay(now)
    if indexedDay != today {
      indexedDay = today
      dayCache.removeAll(keepingCapacity: true)
      for day in (today - 366)...(today + 366) { dayCache[dayIdentifier(day)] = day }
      let count = records.count
      records.removeAll { isActive($0) && (dayCache[$0.lastDay] ?? today) < today }
      if count != records.count { save() }
    }
    var sources: [Data: String] = [:]
    if let catalog {
      for source in catalog where policy.permits(source.id, compact: false) {
        sources[sourceIdentifier(source)] = source.id
      }
    }
    var byDay: [Int: [Record]] = [:]
    for record in records where isActive(record) {
      if catalog != nil && sources[record.source] == nil {
        resolved[record.key] = nil
        continue
      }
      let live = resolved[record.key]
      guard let day = live.map({ utcDay($0.start) }) ?? dayCache[record.day],
        force || live == nil || (live?.end ?? .distantFuture) <= now
      else { continue }
      byDay[day, default: []].append(record)
    }
    // One request per linked day, combining adjacent days into at most 31 days.
    var pending = byDay.keys.sorted()
    var result: [Check] = []
    while let first = pending.first {
      let group = pending.prefix { $0 < first + 31 }
      let end = (group.last ?? first) + 1
      let batch = group.flatMap { byDay[$0] ?? [] }
      result.append(
        Check(
          interval: DateInterval(
            start: Date(timeIntervalSince1970: TimeInterval(first) * 86_400),
            end: Date(timeIntervalSince1970: TimeInterval(end) * 86_400)),
          keys: Set(batch.map(\.key)),
          sourceIDs: catalog == nil ? nil : Set(batch.compactMap { sources[$0.source] })))
      pending.removeFirst(group.count)
    }
    return result
  }

  /// A return requires a successful read covering that exact occurrence
  /// after its expected end. A missing, moved or cancelled event cannot fire.
  func verify(
    _ check: Check, events: [CalendarEvent], now: Date, policy: CalendarReadPolicy,
    excluding hidden: Set<CalendarEvent.Occurrence> = []
  ) -> UUID? {
    var matches: [Data: CalendarEvent] = [:]
    for event in events where !event.isAllDay && policy.permits(event.source?.id, compact: false) {
      guard check.interval.start <= event.startDate, event.startDate < check.interval.end else {
        continue
      }
      let key = identifier(event.occurrence)
      if check.keys.contains(key) { matches[key] = event }
    }
    var remove: Set<Data> = []
    var restore: UUID?
    var changed = false
    for index in records.indices {
      let record = records[index]
      guard isActive(record), check.keys.contains(record.key) else { continue }
      guard let event = matches[record.key] else {
        remove.insert(record.key)
        continue
      }
      if event.endDate <= now {
        if let previous = resolved[record.key], previous.end == event.endDate,
          !hidden.contains(previous.occurrence),
          now.timeIntervalSince(previous.end) <= 90, !cancelledReturns.contains(record.key)
        {
          restore = record.priority
        }
        remove.insert(record.key)
      } else {
        resolved[record.key] = meeting(event, record)
        let expiry = dayIdentifier(utcDay(event.endDate))
        if record.lastDay != expiry {
          records[index] = Record(
            key: record.key, source: record.source, day: record.day, lastDay: expiry,
            priority: record.priority)
          changed = true
        }
      }
    }
    if changed || !remove.isEmpty {
      records.removeAll { remove.contains($0.key) }
      save()
    }
    return restore
  }

  private func meeting(_ event: CalendarEvent, _ record: Record) -> CalendarLinkedMeeting {
    CalendarLinkedMeeting(
      id: record.key, priority: record.priority, occurrence: event.occurrence,
      title: event.title, end: event.endDate)
  }

  private func save() {
    let active = Set(records.map(\.key))
    resolved = resolved.filter { active.contains($0.key) }
    cancelledReturns.formIntersection(active)
    guard let defaults else { return }
    if records.isEmpty {
      defaults.removeObject(forKey: Self.key)
      defaults.removeObject(forKey: Self.saltKey)
    } else if let data = try? JSONEncoder().encode(records) {
      defaults.set(salt, forKey: Self.saltKey)
      defaults.set(data, forKey: Self.key)
    }
  }

  private func utcDay(_ date: Date) -> Int {
    Int(floor(date.timeIntervalSince1970 / 86_400))
  }

  private func dayIdentifier(_ day: Int) -> Data { digest(["day", String(day)]) }

  private func sourceIdentifier(_ source: CalendarSource?) -> Data {
    digest(["source", source?.accountID ?? "", source?.id ?? ""])
  }

  private func identifier(_ occurrence: CalendarEvent.Occurrence) -> Data {
    digest([
      "occurrence", occurrence.accountID ?? "", occurrence.calendarID ?? "", occurrence.id,
      String(occurrence.start.timeIntervalSinceReferenceDate.bitPattern),
    ])
  }

  private func digest(_ pieces: [String]) -> Data {
    let joined = pieces.map { String($0.utf8.count) + ":" + $0 }.joined()
    return Data(SHA256.hash(data: Data((salt + joined).utf8)))
  }
}
