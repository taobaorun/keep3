import CryptoKit
import Foundation

struct CalendarEvent: Identifiable, Equatable, Sendable {
  static let maximumTitleLength = 160
  static let maximumIdentifierLength = 255

  let id: String
  // EventKit's eventIdentifier remains the identity for links and deduplication.
  // Calendar.app resolves a separate local item identifier and occurrence.
  let calendarItemIdentifier: String?
  let occurrenceDate: Date?
  let title: String
  let startDate: Date
  let endDate: Date
  let isAllDay: Bool
  let source: CalendarSource?
  let meeting: MeetingLink?
  let hasDestination: Bool
  let destination: CalendarDestination?
  var isStartReminder = false

  init(
    id: String,
    title: String,
    startDate: Date,
    endDate: Date,
    isAllDay: Bool,
    source: CalendarSource? = nil,
    meeting: MeetingLink? = nil,
    hasDestination: Bool = false,
    destination: CalendarDestination? = nil,
    calendarItemIdentifier: String? = nil,
    occurrenceDate: Date? = nil
  ) {
    self.calendarItemIdentifier = calendarItemIdentifier
    self.occurrenceDate = occurrenceDate
    if id.count > Self.maximumIdentifierLength {
      // Two identifiers can share a long prefix. Keep their occurrence keys distinct.
      let suffix = Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
      self.id = String(id.prefix(Self.maximumIdentifierLength - suffix.count)) + suffix
    } else {
      self.id = id.isEmpty ? UUID().uuidString : id
    }

    let normalizedTitle = title.trimmingCharacters(
      in: .whitespacesAndNewlines
    )
    self.title =
      normalizedTitle.isEmpty
      ? "未命名日程"
      : String(normalizedTitle.prefix(Self.maximumTitleLength))
    self.startDate = startDate
    self.endDate = max(endDate, startDate)
    self.isAllDay = isAllDay
    self.source = source
    self.meeting = meeting
    self.hasDestination = hasDestination || destination != nil
    self.destination = destination
  }
}

struct CalendarDestination: Equatable, Sendable {
  let latitude: Double
  let longitude: Double
}

enum CalendarAuthorizationState: Equatable, Sendable {
  case notDetermined
  case restricted
  case denied
  case fullAccess
}

enum CalendarSessionFailure: Equatable, Sendable {
  case authorizationRequestFailed
  case queryFailed
}

enum CalendarSessionState: Equatable, Sendable {
  case disabled
  case needsPermission
  case requestingPermission
  case restricted
  case denied
  case loading
  case content(
    events: [CalendarEvent],
    isRefreshing: Bool,
    refreshFailure: CalendarSessionFailure?
  )
  case failed(CalendarSessionFailure)

  var events: [CalendarEvent] {
    guard case .content(let events, _, _) = self else {
      return []
    }
    return events
  }

  var isComponentAvailable: Bool {
    switch self {
    case .loading, .content, .failed:
      true
    case .disabled, .needsPermission, .requestingPermission, .restricted,
      .denied:
      false
    }
  }
}

extension CalendarSessionState {
  var hasReadableContent: Bool {
    if case .content = self { return true }
    return false
  }
}
