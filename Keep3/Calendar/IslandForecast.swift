import CoreLocation
import Foundation

struct IslandForecast: Equatable, Sendable {
  let city: String
  let temperature: Int
  let code: Int
  let sunrise: String?
  let sunset: String?
  let rain: Int?

  static func query(_ city: String) -> URL? {
    let trimmed = city.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 60 else { return nil }
    var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
    components?.queryItems = [
      .init(name: "name", value: trimmed), .init(name: "count", value: "1"),
      .init(name: "language", value: "zh"),
    ]
    return components?.url
  }

  func text(_ style: IslandWeatherStyle) -> String {
    switch style {
    case .daylight:
      if let sunrise, let sunset { return "\(city)  ↑ \(sunrise)  ↓ \(sunset)" }
    case .rain:
      if let rain { return "\(city)  今日降水概率 \(rain)%" }
    case .current: break
    }
    return "\(city)  \(temperature)°  \(condition)"
  }

  private var condition: String {
    switch code {
    case 0: "晴"
    case 1, 2: "多云"
    case 3: "阴"
    case 45, 48: "雾"
    case 51...57: "毛毛雨"
    case 61...67, 80...82: "雨"
    case 71...77, 85, 86: "雪"
    case 95...99: "雷雨"
    default: "室外"
    }
  }

  private static func weatherSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 15
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return URLSession(
      configuration: configuration, delegate: IslandWeatherRedirectPolicy(), delegateQueue: nil)
  }

  static func load(city: String) async throws -> Self {
    guard let search = query(city) else { throw URLError(.badURL) }
    let session = weatherSession()
    defer { session.invalidateAndCancel() }
    let geocoded = try await fetch(search, session: session)
    let matches = try JSONDecoder().decode(Geocoding.self, from: geocoded)
    guard let place = matches.results?.first, (-90...90).contains(place.latitude),
      (-180...180).contains(place.longitude)
    else { throw URLError(.cannotFindHost) }
    try Task.checkCancellation()
    return try await weather(
      latitude: place.latitude, longitude: place.longitude, city: place.name, session: session)
  }

  static func nearbyQuery(latitude: Double, longitude: Double) -> URL? {
    guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
    return forecastURL(
      latitude: (latitude * 10).rounded() / 10, longitude: (longitude * 10).rounded() / 10)
  }

  @MainActor
  static func nearby() async throws -> Self {
    let sensor = IslandWeatherSensor()
    let point = try await sensor.position()
    try Task.checkCancellation()
    guard sensor.isAuthorized else { throw CLError(.denied) }
    guard let endpoint = nearbyQuery(latitude: point.latitude, longitude: point.longitude) else {
      throw URLError(.badURL)
    }
    let session = weatherSession()
    defer { session.invalidateAndCancel() }
    let data = try await fetch(endpoint, session: session)
    try Task.checkCancellation()
    return try decode(data: data, city: "附近")
  }

  private static func forecastURL(latitude: Double, longitude: Double) -> URL? {
    var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
    url?.queryItems = [
      .init(name: "latitude", value: String(latitude)),
      .init(name: "longitude", value: String(longitude)),
      .init(name: "current", value: "temperature_2m,weather_code"),
      .init(name: "daily", value: "sunrise,sunset,precipitation_probability_max"),
      .init(name: "forecast_days", value: "1"), .init(name: "timezone", value: "auto"),
    ]
    return url?.url
  }

  private static func weather(
    latitude: Double, longitude: Double, city: String, session: URLSession
  ) async throws -> Self {
    guard let endpoint = forecastURL(latitude: latitude, longitude: longitude) else {
      throw URLError(.badURL)
    }
    return try decode(data: await fetch(endpoint, session: session), city: city)
  }

  private static func fetch(_ url: URL, session: URLSession) async throws -> Data {
    let (data, response) = try await session.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 128 * 1024,
      response.url?.host == url.host, response.url?.scheme == "https"
    else { throw URLError(.badServerResponse) }
    return data
  }

  static func decode(data: Data, city: String) throws -> Self {
    let forecast = try JSONDecoder().decode(Response.self, from: data)
    let t = forecast.current.temperature
    guard (-150...100).contains(t) else { throw URLError(.cannotParseResponse) }
    func time(_ array: [String]?) -> String? {
      guard let date = array?.first, let stamp = date.split(separator: "T").last,
        stamp.count == 5, stamp.contains(":")
      else { return nil }
      return String(stamp)
    }
    let rain = forecast.daily?.maxPrecipitationProbability?.first ?? nil
    return Self(
      city: String(city.prefix(28)), temperature: Int(t.rounded()),
      code: forecast.current.weatherCode, sunrise: time(forecast.daily?.sunrise),
      sunset: time(forecast.daily?.sunset), rain: rain.flatMap { (0...100).contains($0) ? $0 : nil }
    )
  }

  private struct Geocoding: Decodable {
    struct Match: Decodable {
      let name: String
      let latitude: Double
      let longitude: Double
    }
    let results: [Match]?
  }
  private struct Response: Decodable {
    struct Current: Decodable {
      let temperature: Double
      let weatherCode: Int
      enum CodingKeys: String, CodingKey {
        case temperature = "temperature_2m"
        case weatherCode = "weather_code"
      }
    }
    struct Daily: Decodable {
      let sunrise: [String]?
      let sunset: [String]?
      let maxPrecipitationProbability: [Int?]?
      enum CodingKeys: String, CodingKey {
        case sunrise, sunset
        case maxPrecipitationProbability = "precipitation_probability_max"
      }
    }
    let current: Current
    let daily: Daily?
  }
}

enum IslandLocationAccess { case pending, allowed, denied }

@MainActor
protocol IslandWeatherAuthorizing: AnyObject {
  var state: IslandLocationAccess { get }
  var onChange: (() -> Void)? { get set }
}

/// Monitor only the authorization state, without starting updates or asking
/// for permission. The sensor separately requests a single fresh location.
@MainActor
private final class IslandWeatherPermission: NSObject, IslandWeatherAuthorizing,
  CLLocationManagerDelegate
{
  private let manager: CLLocationManager
  var onChange: (() -> Void)?
  var state: IslandLocationAccess {
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: .allowed
    case .notDetermined: .pending
    default: .denied
    }
  }
  init(manager: CLLocationManager = CLLocationManager()) {
    self.manager = manager
    super.init()
    manager.delegate = self
  }
  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor [weak self] in self?.onChange?() }
  }
}

@MainActor
final class IslandForecastSource {
  private var task: Task<Void, Never>?
  private var permission: (any IslandWeatherAuthorizing)?
  private let makePermission: @MainActor () -> any IslandWeatherAuthorizing
  var onRevoke: (() -> Void)?
  var canShowNearby: Bool { permission?.state == .allowed }
  private var holdingDisplay = false
  private var lastAccess: IslandLocationAccess?

  private enum Target: Equatable {
    case city(String)
    case nearby
  }
  private var target: Target?
  var loadNearby: @MainActor @Sendable () async throws -> IslandForecast = IslandForecast.nearby
  private var style: IslandWeatherStyle = .current
  private var forecast: IslandForecast?
  private var message: String?
  var onUpdate: (String?, String?) -> Void = { _, _ in }

  private let load: @Sendable (String) async throws -> IslandForecast

  init(
    authorization: (any IslandWeatherAuthorizing)? = nil,
    load: @escaping @Sendable (String) async throws -> IslandForecast = IslandForecast.load(city:)
  ) {
    self.load = load
    self.makePermission = { authorization ?? IslandWeatherPermission() }
  }

  func configure(_ options: IslandOptions) {
    let next: Target?
    if !options.weatherEnabled {
      next = nil
    } else if options.automaticWeatherLocation {
      next = .nearby
    } else {
      next = options.weatherCity.isEmpty ? nil : .city(options.weatherCity)
    }
    let styleChanged = style != options.weatherStyle
    style = options.weatherStyle
    guard next != target || holdingDisplay else {
      if styleChanged { publish() }
      return
    }
    stop()
    guard let next else {
      publish()
      return
    }
    target = next
    if next == .nearby {
      let watcher = makePermission()
      permission = watcher
      watcher.onChange = { [weak self, weak watcher] in
        guard let self, let watcher, self.permission === watcher else { return }
        self.authorizationChanged()
      }
      lastAccess = watcher.state
      guard lastAccess != .denied else {
        revoke()
        return
      }
    }
    begin(next)
  }

  private func authorizationChanged() {
    guard let permission else { return }
    let state = permission.state
    let hadAccess = lastAccess == .allowed
    lastAccess = state
    if state == .denied || (state == .pending && hadAccess) {
      revoke()
    } else if state == .allowed && target == .nearby && task == nil && !holdingDisplay {
      begin(.nearby)
    }
  }

  private func revoke() {
    task?.cancel()
    task = nil
    forecast = nil
    message = "定位权限已关闭。可在权限中心检查，或改为手动城市。"
    publish()
    onRevoke?()
  }

  private func begin(_ next: Target) {
    message = "正在查询天气…"
    publish()
    task = Task { [weak self, load, loadNearby] in
      while !Task.isCancelled && self != nil {
        do {
          let result: IslandForecast
          switch next {
          case .city(let city): result = try await load(city)
          case .nearby:
            guard self?.permission?.state != .denied else {
              self?.revoke()
              return
            }
            result = try await loadNearby()
          }
          guard let self, !Task.isCancelled, self.target == next else { return }
          guard next != .nearby || self.canShowNearby else {
            self.revoke()
            return
          }
          self.forecast = result
          self.message = nil
          self.publish()
        } catch {
          guard let self, !Task.isCancelled, self.target == next else { return }
          self.message = next == .nearby ? "附近天气暂时不可用。请检查定位权限和网络，或切换至手动城市。" : "天气暂时不可用。请核对城市名或稍后重试。"
          self.forecast = nil
          self.publish()
        }
        do { try await Task.sleep(for: .seconds(1800), tolerance: .seconds(30)) } catch { return }
      }
    }
  }

  func stop(keepingLockPermission: Bool = false) {
    holdingDisplay = keepingLockPermission && canShowNearby
    if !holdingDisplay {
      permission?.onChange = nil
      permission = nil
      lastAccess = nil
    }
    task?.cancel()
    task = nil
    target = nil
    forecast = nil
    message = nil
  }

  private func publish() {
    let text = target == .nearby && !canShowNearby ? nil : forecast?.text(style)
    onUpdate(text, text ?? message)
  }
}

private final class IslandWeatherRedirectPolicy: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

/// One short request per refresh. Drop the precise sample as soon as the
/// coarse forecast URL is built. Cancelling or locking stops the manager.
@MainActor
private final class IslandWeatherSensor: NSObject, CLLocationManagerDelegate {
  var isAuthorized: Bool {
    switch CLLocationManager().authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: true
    default: false
    }
  }
  private var manager: CLLocationManager?
  private var reply: CheckedContinuation<CLLocationCoordinate2D, Error>?
  private var timeout: Task<Void, Never>?

  func position() async throws -> CLLocationCoordinate2D {
    try await withTaskCancellationHandler(
      operation: {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
          reply = continuation
          let sensor = CLLocationManager()
          manager = sensor
          sensor.desiredAccuracy = kCLLocationAccuracyKilometer
          sensor.delegate = self
          if sensor.authorizationStatus == .notDetermined { sensor.requestWhenInUseAuthorization() }
          timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(24)) } catch { return }
            self?.finish(.failure(URLError(.timedOut)))
          }
        }
      },
      onCancel: {
        Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
      })
  }

  private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
    timeout?.cancel()
    timeout = nil
    manager?.delegate = nil
    manager?.stopUpdatingLocation()
    manager = nil
    let continuation = reply
    reply = nil
    continuation?.resume(with: result)
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor [weak self] in
      guard let self, let sensor = self.manager else { return }
      switch sensor.authorizationStatus {
      case .authorizedAlways, .authorizedWhenInUse: sensor.requestLocation()
      case .denied, .restricted: self.finish(.failure(CLError(.denied)))
      default: break
      }
    }
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    Task { @MainActor [weak self] in self?.finish(.failure(error)) }
  }
  nonisolated func locationManager(
    _ manager: CLLocationManager, didUpdateLocations samples: [CLLocation]
  ) {
    guard let sample = samples.last, sample.horizontalAccuracy >= 0,
      abs(sample.timestamp.timeIntervalSinceNow) < 600,
      CLLocationCoordinate2DIsValid(sample.coordinate)
    else { return }
    let coord = sample.coordinate
    Task { @MainActor [weak self] in self?.finish(.success(coord)) }
  }
}
