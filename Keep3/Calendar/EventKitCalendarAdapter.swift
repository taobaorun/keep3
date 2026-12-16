import AppKit
import CoreLocation
import EventKit
import Foundation

struct EventKitCalendarProjectionInput {
  let identifier: String?
  let title: String?
  let startDate: Date
  let endDate: Date
  let isAllDay: Bool
  let isCancelled: Bool
  var meeting: MeetingLink?
  var source: CalendarSource?
  var hasDestination: Bool = false
  var destination: CalendarDestination?
  var calendarItemIdentifier: String?
  var occurrenceDate: Date?
}

@MainActor
final class EventKitCalendarAdapter: CalendarEventProviding {
  private let worker: EventKitCalendarWorker

  init() {
    worker = EventKitCalendarWorker()
  }

  func authorizationStatus() -> CalendarAuthorizationState {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .notDetermined:
      .notDetermined
    case .restricted:
      .restricted
    case .denied, .writeOnly:
      .denied
    case .authorized, .fullAccess:
      .fullAccess
    @unknown default:
      .denied
    }
  }

  func requestFullAccess() async throws -> Bool {
    try await worker.requestFullAccess()
  }

  func calendarSources() async -> [CalendarSource]? {
    await worker.sources()
  }

  func events(
    from startDate: Date,
    through endDate: Date,
    policy: CalendarReadPolicy
  ) async throws -> [CalendarEvent] {
    await worker.events(from: startDate, through: endDate, policy: policy)
  }

  nonisolated static func project(
    _ input: EventKitCalendarProjectionInput
  ) -> CalendarEvent? {
    guard !input.isCancelled else {
      return nil
    }
    return CalendarEvent(
      id: input.identifier ?? "",
      title: input.title ?? "",
      startDate: input.startDate,
      endDate: input.endDate,
      isAllDay: input.isAllDay,
      source: input.source,
      meeting: input.meeting,
      hasDestination: input.hasDestination,
      destination: input.destination,
      calendarItemIdentifier: input.calendarItemIdentifier,
      occurrenceDate: input.occurrenceDate
    )
  }
}

private actor EventKitCalendarWorker {
  private let eventStore = EKEventStore()

  private func source(_ calendar: EKCalendar) -> CalendarSource {
    let color = calendar.cgColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
    let rgb = color.map { c in
      let red = UInt32((max(0, min(c.redComponent, 1)) * 255).rounded())
      let green = UInt32((max(0, min(c.greenComponent, 1)) * 255).rounded())
      let blue = UInt32((max(0, min(c.blueComponent, 1)) * 255).rounded())
      return red << 16 | green << 8 | blue
    }
    return CalendarSource(
      id: calendar.calendarIdentifier, name: calendar.title, rgb: rgb,
      accountID: calendar.source?.sourceIdentifier)
  }

  func sources() -> [CalendarSource] {
    guard !Task.isCancelled, EKEventStore.authorizationStatus(for: .event) == .fullAccess
    else { return [] }
    return eventStore.calendars(for: .event).map(source)
  }

  func requestFullAccess() async throws -> Bool {
    try await withCheckedThrowingContinuation { continuation in
      eventStore.requestFullAccessToEvents { granted, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: granted)
        }
      }
    }
  }

  func events(
    from startDate: Date,
    through endDate: Date,
    policy: CalendarReadPolicy
  ) -> [CalendarEvent] {
    guard !Task.isCancelled, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
      startDate < endDate, endDate.timeIntervalSince(startDate) <= 32 * 86_400
    else { return [] }
    let calendars = eventStore.calendars(for: .event).filter {
      policy.permits($0.calendarIdentifier, compact: false)
        || (!policy.expandedOnly && policy.permits($0.calendarIdentifier, compact: true))
    }
    guard !calendars.isEmpty else { return [] }
    let allowed = Set(calendars.map(\.calendarIdentifier))
    let predicate = eventStore.predicateForEvents(
      withStart: startDate, end: endDate, calendars: calendars)
    let projected = eventStore.events(matching: predicate).compactMap { event -> CalendarEvent? in
      guard !Task.isCancelled, event.status != .canceled, let calendar = event.calendar,
        allowed.contains(calendar.calendarIdentifier),
        event.attendees?.contains(where: {
          $0.isCurrentUser && $0.participantStatus == .declined
        }) != true
      else { return nil }
      let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let meeting = MeetingLink(event.url) ?? MeetingLink(URL(string: location))
      let destination = policy.destination(
        for: event.calendar?.calendarIdentifier,
        eligible: !event.isAllDay && meeting == nil && event.startDate > startDate
          && event.status != .canceled
      ) {
        guard let point = event.structuredLocation?.geoLocation?.coordinate,
          CLLocationCoordinate2DIsValid(point)
        else { return nil }
        return CalendarDestination(latitude: point.latitude, longitude: point.longitude)
      }
      return EventKitCalendarAdapter.project(
        EventKitCalendarProjectionInput(
          identifier: event.eventIdentifier ?? event.calendarItemIdentifier,
          title: event.title,
          startDate: event.startDate,
          endDate: event.endDate,
          isAllDay: event.isAllDay,
          isCancelled: event.status == .canceled,
          meeting: meeting, source: source(calendar),
          hasDestination: !location.isEmpty && !location.contains("://"),
          destination: destination,
          calendarItemIdentifier: event.calendarItemIdentifier,
          occurrenceDate: event.occurrenceDate
        )
      )
    }
    return Task.isCancelled ? [] : projected
  }
}

/// macOS Calendar understands the dated ekEvent link. Never route event
/// identifiers to another application's registered URL handler.
enum CalendarNavigation {
  static let bundleID = "com.apple.iCal"

  static func link(to event: CalendarEvent) -> URL? {
    guard let id = event.calendarItemIdentifier,
      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      id.utf8.count <= 2048, id != ".", id != "..",
      id.rangeOfCharacter(from: .controlCharacters) == nil,
      let token = id.addingPercentEncoding(
        withAllowedCharacters:
          CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~")))
    else { return nil }
    let date = event.occurrenceDate ?? event.startDate
    guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    let timestamp = formatter.string(from: date)
    guard timestamp.utf8.count == 16 else { return nil }
    return URL(string: "ical://ekevent/" + timestamp + "/" + token + "?method=show&options=more")
  }

  @MainActor
  static func open(_ event: CalendarEvent?, selectedDay: Date?) async -> Bool {
    guard let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    else { return false }
    let links = event.flatMap(link).map { [$0] } ?? []
    let app = await WorkspaceNavigation.open(calendar, links: links) { running in
      guard let date = event?.startDate ?? selectedDay,
        date.timeIntervalSinceReferenceDate.isFinite,
        running.bundleIdentifier == bundleID, !running.isTerminated
      else { return }
      // Only an explicit "open this day" may ask for Calendar automation.
      // An event with no deep-link support quietly falls back to Calendar.
      await showDay(date, pid: running.processIdentifier, prompt: event == nil)
    }
    return app != nil
  }

  // Calendar's scripting dictionary defines "view calendar at <date>".
  // Send a typed date, independent of locale, time zone formatting or shell quoting.
  static let viewDay = ProviderAutomationTarget(
    bundleIdentifier: bundleID, eventClass: 0x7772_6274, eventID: 0x6165_6339)  // wrbt / aec9
  static let dateKeyword: AEKeyword = 0x7774_6474  // wtdt

  static func dayRequest(_ date: Date, pid: pid_t) -> NSAppleEventDescriptor {
    let request = NSAppleEventDescriptor(
      eventClass: viewDay.eventClass, eventID: viewDay.eventID,
      targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    request.setParam(NSAppleEventDescriptor(date: date), forKeyword: dateKeyword)
    return request
  }

  private static func showDay(_ date: Date, pid: pid_t, prompt: Bool) async {
    guard !Task.isCancelled,
      SystemAutomationPermissionRequester.permission(for: viewDay, prompt: prompt) == .granted,
      !Task.isCancelled,
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
    else { return }
    _ = try? dayRequest(date, pid: pid).sendEvent(options: [.neverInteract, .noReply], timeout: 1)
  }
}
