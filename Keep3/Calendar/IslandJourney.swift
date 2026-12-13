import CoreLocation
import Foundation
import MapKit

struct IslandTrip: Equatable {
  let occurrence: CalendarEvent.Occurrence
  let destination: CalendarDestination
  let transport: IslandTransport
}

@MainActor
protocol IslandRouteRequesting: AnyObject {
  func calculate(_ trip: IslandTrip, completion: @escaping @MainActor (TimeInterval?) -> Void)
  func cancel()
}

/// One trip at a time. The timeout covers both obtaining a location and the ETA.
/// Never keep a coordinate for a cancelled or replaced request.
@MainActor
final class IslandJourney {
  private struct Resolution {
    let trip: IslandTrip
    let attempted: Date
    let seconds: TimeInterval?
  }

  private let provider: any IslandRouteRequesting
  private let clock: any AppTimerScheduling
  private var token: UInt64 = 0
  private var timeout: (any AppTimerCancellation)?
  private var queue: [IslandTrip] = []
  private var plannedAt = Date.distantPast
  private var resolved: [CalendarEvent.Occurrence: Resolution] = [:]
  var estimates: [CalendarEvent.Occurrence: TimeInterval] { resolved.compactMapValues(\.seconds) }
  var pending: Set<CalendarEvent.Occurrence> { Set(queue.map(\.occurrence)) }
  var onUpdate: (String) -> Void = { _ in }

  init(
    provider: any IslandRouteRequesting = MapsRouteRequest(),
    clock: any AppTimerScheduling = TaskAppTimerScheduler()
  ) {
    self.provider = provider
    self.clock = clock
  }

  func plan(events: [CalendarEvent], options: IslandOptions, now: Date = .now) {
    guard options.departureReminder, options.estimateTravel else {
      stop()
      return
    }
    let trips = events.compactMap { event -> IslandTrip? in
      guard event.meeting == nil, !event.isAllDay, event.startDate > now,
        event.startDate.timeIntervalSince(now) <= 6 * 3600, let point = event.destination
      else { return nil }
      return IslandTrip(
        occurrence: event.occurrence, destination: point, transport: options.transport)
    }
    // Resolve eligible trips serially, including failures. Only a resolved
    // failure is eligible to use the manual time for a mapped event.
    plannedAt = now
    resolved = resolved.filter {
      trips.contains($0.value.trip) && (0..<900).contains(now.timeIntervalSince($0.value.attempted))
    }
    let waiting = trips.filter { resolved[$0.occurrence] == nil }
    if queue.first != waiting.first { cancelRequest() }
    queue = waiting
    startNext()
  }

  private func startNext() {
    guard timeout == nil, let next = queue.first else { return }
    let generation = token
    timeout = clock.schedule(after: 24) { [weak self] in
      self?.finish(nil, generation: generation)
    }
    provider.calculate(next) { [weak self] seconds in
      self?.finish(seconds, generation: generation)
    }
  }

  func stop() {
    cancelRequest()
    queue.removeAll()
    resolved.removeAll()
  }

  private func cancelRequest() {
    token &+= 1
    timeout?.cancel()
    timeout = nil
    provider.cancel()
  }

  private func finish(_ seconds: TimeInterval?, generation: UInt64) {
    guard generation == token, let trip = queue.first else { return }
    cancelRequest()
    queue.removeAll { $0.occurrence == trip.occurrence }
    let duration = seconds.flatMap { $0.isFinite && (1...86400).contains($0) ? $0 : nil }
    resolved[trip.occurrence] = Resolution(trip: trip, attempted: plannedAt, seconds: duration)
    if let duration {
      onUpdate("最近一次估算路程为 \(Int(ceil(duration / 60))) 分钟。")
    } else {
      onUpdate("最近一次路线不可用，该日程采用手动预留时间。")
    }
    // A synchronous update can replan or stop the queue.
    startNext()
  }
}

@MainActor
private final class MapsRouteRequest: NSObject, CLLocationManagerDelegate, IslandRouteRequesting {
  private var trip: IslandTrip?
  private var location: CLLocationManager?
  private var directions: MKDirections?
  private var completion: (@MainActor (TimeInterval?) -> Void)?

  func calculate(_ trip: IslandTrip, completion: @escaping @MainActor (TimeInterval?) -> Void) {
    cancel()
    self.trip = trip
    self.completion = completion
    let manager = CLLocationManager()
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    location = manager
    manager.delegate = self
    // Setting the delegate schedules the initial authorization callback.
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
  }

  func cancel() {
    completion = nil
    trip = nil
    location?.delegate = nil
    location?.stopUpdatingLocation()
    location = nil
    directions?.cancel()
    directions = nil
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let origin = ObjectIdentifier(manager)
    Task { @MainActor [weak self] in
      guard let self, let location = self.location, ObjectIdentifier(location) == origin else {
        return
      }
      switch location.authorizationStatus {
      case .authorizedAlways, .authorizedWhenInUse: location.requestLocation()
      case .restricted, .denied: self.completion?(nil)
      default: break
      }
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    let origin = ObjectIdentifier(manager)
    Task { @MainActor [weak self] in
      guard let self, let location = self.location, ObjectIdentifier(location) == origin else {
        return
      }
      self.completion?(nil)
    }
  }

  nonisolated func locationManager(
    _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
  ) {
    let origin = ObjectIdentifier(manager)
    guard let sample = locations.last, sample.horizontalAccuracy >= 0 else { return }
    let latitude = sample.coordinate.latitude
    let longitude = sample.coordinate.longitude
    Task { @MainActor [weak self] in
      guard let self, let location = self.location, ObjectIdentifier(location) == origin else {
        return
      }
      self.location?.delegate = nil
      self.location = nil
      self.estimate(from: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }
  }

  private func estimate(from start: CLLocationCoordinate2D) {
    guard let trip else { return }
    let query = MKDirections.Request()
    let destination = CLLocationCoordinate2D(
      latitude: trip.destination.latitude, longitude: trip.destination.longitude)
    guard CLLocationCoordinate2DIsValid(start), CLLocationCoordinate2DIsValid(destination) else {
      completion?(nil)
      return
    }
    query.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
    query.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
    query.arrivalDate = trip.occurrence.start
    switch trip.transport {
    case .drive: query.transportType = .automobile
    case .walk: query.transportType = .walking
    case .transit: query.transportType = .transit
    }
    let route = MKDirections(request: query)
    directions = route
    let identity = ObjectIdentifier(route)
    route.calculateETA { [weak self] result, _ in
      let seconds = result?.expectedTravelTime
      Task { @MainActor [weak self] in
        guard let self, let current = self.directions, ObjectIdentifier(current) == identity,
          self.trip == trip
        else { return }
        self.completion?(seconds)
      }
    }
  }
}
