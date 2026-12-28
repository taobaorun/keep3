import Foundation

enum IslandNotice: Equatable, Sendable {
  case volume(level: Int, muted: Bool)
  case brightness(Int)
  case charging(Int)
  case batteryLow(Int)
  case lowPower(Bool)
  case connected(String)
  case accessoryLow(String, Int)
  case focus(Bool)
  case unlocked
  case departure(CalendarEvent)
  case calendar(CalendarEvent)

  var deviceName: String? {
    switch self {
    case .connected(let name), .accessoryLow(let name, _): name
    default: nil
    }
  }

  var isAdjustment: Bool {
    switch self {
    case .volume, .brightness: true
    default: false
    }
  }

  var isCalendar: Bool {
    switch self {
    case .departure, .calendar: true
    default: false
    }
  }

  var calendarEvent: CalendarEvent? {
    switch self {
    case .calendar(let event), .departure(let event): event
    default: nil
    }
  }

  var symbol: String {
    switch self {
    case .volume(let level, let muted):
      muted || level == 0
        ? "speaker.slash.fill" : level < 40 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"
    case .brightness: "sun.max.fill"
    case .charging: "battery.100percent.bolt"
    case .batteryLow: "battery.25percent"
    case .lowPower: "leaf.fill"
    case .connected, .accessoryLow: "headphones"
    case .unlocked: "lock.open.fill"
    case .focus(let active): active ? "moon.fill" : "moon"
    case .departure: "figure.walk"
    case .calendar: "calendar"
    }
  }

  var label: String {
    switch self {
    case .volume(_, let muted): muted ? "已静音" : "音量"
    case .brightness: "亮度"
    case .charging: "已接入电源"
    case .batteryLow: "电量低"
    case .lowPower(let enabled): enabled ? "已开启低电量模式" : "已关闭低电量模式"
    case .connected: "已连接"
    case .accessoryLow: "耳机电量低"
    case .unlocked: "已解锁"
    case .focus(let active): active ? "专注模式已开启" : "专注模式已关闭"
    case .departure: "该出发了"
    case .calendar(let event):
      event.isStartReminder ? "现在开始" : event.startDate.formatted(date: .omitted, time: .shortened)
    }
  }

  var percentage: Int? {
    switch self {
    case .volume(let p, let muted): muted ? 0 : p
    case .brightness(let p), .charging(let p), .batteryLow(let p), .accessoryLow(_, let p): p
    default: nil
    }
  }

  var detail: String {
    switch self {
    case .connected(let device): device
    case .accessoryLow(let device, let value): "\(device) · \(value)%"
    case .departure(let event), .calendar(let event): event.title
    default: percentage.map { "\($0)%" } ?? ""
    }
  }

  func duration(using options: IslandOptions) -> TimeInterval {
    switch self {
    case .volume, .brightness: options.gauge(for: self).duration
    case .charging, .batteryLow, .lowPower: options.batteryAlertDuration ?? options.alertDuration
    case .focus: options.focusAlertDuration ?? options.alertDuration
    case .calendar: options.calendarPeekDuration
    case .departure: options.departureDuration
    case .unlocked: 0.82
    default: options.alertDuration
    }
  }

  func isAllowed(using options: IslandOptions, focused: Bool) -> Bool {
    switch self {
    case .volume: options.notifyVolume && (!focused || options.allowAdjustmentsDuringFocus)
    case .brightness:
      options.notifyBrightness
        && (!focused || (options.allowBrightnessDuringFocus ?? options.allowAdjustmentsDuringFocus))
    case .lowPower: options.notifyLowPower && (!focused || options.allowBatteryDuringFocus)
    case .charging, .batteryLow:
      options.notifyBattery && (!focused || options.allowBatteryDuringFocus)
    case .connected:
      (options.notifyDevices || options.notifyRoutes)
        && (!focused || options.allowDevicesDuringFocus)
    case .accessoryLow:
      options.notifyDevices && (!focused || options.allowDevicesDuringFocus)
    case .focus: options.notifyFocus
    case .unlocked: options.lockWidgets && options.lockGlyph
    case .calendar(let event):
      (event.isStartReminder ? options.calendarAtStart : options.calendarPeek)
        && (!focused || options.allowCalendarDuringFocus)
    case .departure: options.departureReminder && (!focused || options.allowCalendarDuringFocus)
    }
  }
}

/// Notices occupy the view without owning the selection. Expiry re-renders from
/// live state so an old song, dismissed priority or revoked event cannot be restored.
@MainActor
final class IslandTimeline {
  private let scheduler: any AppTimerScheduling
  private let onChange: () -> Void
  private(set) var notice: IslandNotice?
  private var generation: UInt64 = 0
  private var closeTimer: (any AppTimerCancellation)?
  private var pendingHover: (any AppTimerCancellation)?
  private var hoverGeneration: UInt64 = 0
  private var deferredMeeting: (priority: UUID, deadline: ContinuousClock.Instant)?

  init(scheduler: any AppTimerScheduling = TaskAppTimerScheduler(), onChange: @escaping () -> Void)
  {
    self.scheduler = scheduler
    self.onChange = onChange
  }

  @discardableResult
  func present(_ next: IslandNotice, options: IslandOptions) -> Bool {
    // Keep the current slot until it expires. Rejected calendar work remains
    // eligible and is retried by CalendarAlertPlan.
    if next.isCalendar, notice != nil { return false }
    cancelHover()
    generation &+= 1
    let noticeGeneration = generation
    closeTimer?.cancel()
    notice = next
    closeTimer = scheduler.schedule(after: next.duration(using: options)) { [weak self] in
      guard let self, self.generation == noticeGeneration, self.notice == next else { return }
      self.clear()
    }
    onChange()
    return true
  }

  func clear(notify: Bool = true) {
    cancelHover()
    if !notify { cancelDeferredMeeting() }
    generation &+= 1
    closeTimer?.cancel()
    closeTimer = nil
    guard notice != nil else { return }
    notice = nil
    if notify { onChange() }
  }

  /// Keep only the last verified priority while a transient notice owns the
  /// surface. Repeated volume changes must not extend the original deadline.
  func deferMeetingIfBusy(_ priority: UUID, now: ContinuousClock.Instant = .now) -> Bool {
    guard notice != nil else { return false }
    deferredMeeting = (priority, now + .seconds(20))
    return true
  }

  func takeDeferredMeeting(now: ContinuousClock.Instant = .now) -> UUID? {
    guard notice == nil, let deferredMeeting else { return nil }
    self.deferredMeeting = nil
    return now <= deferredMeeting.deadline ? deferredMeeting.priority : nil
  }

  func cancelDeferredMeeting() {
    deferredMeeting = nil
  }

  func scheduleHover(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
    cancelHover()
    guard notice == nil else { return }
    let scheduledHover = hoverGeneration
    pendingHover = scheduler.schedule(after: delay) { [weak self] in
      guard let self, self.hoverGeneration == scheduledHover, self.notice == nil else { return }
      self.pendingHover = nil
      action()
    }
  }

  func cancelHover() {
    hoverGeneration &+= 1
    pendingHover?.cancel()
    pendingHover = nil
  }
}

enum ExpandedSurfaceChoice: Equatable, Sendable {
  case priorities, player
  case otherPlayer(String)
  case pair, calendar, applications

  var otherPlayerID: String? {
    if case .otherPlayer(let id) = self { return id }
    return nil
  }

  // A concrete process belongs only to this expansion. The resting selection
  // can remember player vs. pair, never a background process.
  var preferredMediaPage: Self? {
    switch self {
    case .player, .otherPlayer: .player
    case .pair: .pair
    default: nil
    }
  }

  // Applications is a temporary expanded page. It never becomes a resting activity.
  var owner: SurfaceComponentID? {
    switch self {
    case .player, .otherPlayer, .pair: .media
    case .priorities: .priorities
    case .calendar: .calendar
    case .applications: nil
    }
  }

  static func choices(
    available: Set<SurfaceComponentID>, pairing: IslandPairing,
    calendarAuthorized: Bool, applicationsEnabled: Bool = false,
    players: MediaPlayerSelection? = nil
  ) -> [Self] {
    var result: [Self] = []
    if available.contains(.priorities) { result.append(.priorities) }
    if available.contains(.media) {
      if let players {
        for id in players.pageIDs {
          result.append(id == players.primary.session.sessionID ? .player : .otherPlayer(id))
        }
      } else {
        result.append(.player)
      }
      if available.contains(.calendar), calendarAuthorized, pairing != .off {
        result.append(.pair)
      }
    }
    if available.contains(.calendar) { result.append(.calendar) }
    if applicationsEnabled && !result.isEmpty { result.append(.applications) }
    return result
  }

  static func resolve(
    selected: SurfaceComponentID, override: Self?, available: [Self],
    options: IslandOptions, isPlaying: Bool, hasImminentEvent: Bool
  ) -> Self {
    if let override, override == .applications || override.owner == selected,
      available.contains(override)
    {
      return override
    }
    switch selected {
    case .priorities: return .priorities
    case .calendar: return .calendar
    case .media:
      let active = isPlaying && hasImminentEvent
      let idle = options.restingChoice == .pair && (options.pinRestingChoice || !isPlaying)
      return available.contains(.pair) && (active || idle || options.pairing == .always)
        ? .pair : .player
    }
  }

  func neighbour(_ direction: SurfaceNavigationDirection, in choices: [Self]) -> Self? {
    guard choices.count >= 2, let index = choices.firstIndex(of: self) else { return nil }
    return choices[(index + (direction == .next ? 1 : -1) + choices.count) % choices.count]
  }
}
