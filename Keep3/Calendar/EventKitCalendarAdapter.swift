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
      destination: input.destination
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
          destination: destination
        )
      )
    }
    return Task.isCancelled ? [] : projected
  }
}
