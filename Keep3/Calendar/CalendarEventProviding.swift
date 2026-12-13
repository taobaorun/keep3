import Foundation

@MainActor
protocol CalendarEventProviding: AnyObject {
  func authorizationStatus() -> CalendarAuthorizationState
  func requestFullAccess() async throws -> Bool
  func calendarSources() async -> [CalendarSource]?
  func events(from startDate: Date, through endDate: Date, policy: CalendarReadPolicy) async throws
    -> [CalendarEvent]
}

extension CalendarEventProviding {
  func calendarSources() async -> [CalendarSource]? { nil }
}
