import AppKit

/// Variations of the three resonances used by the lock. Short cues keep
/// their own contour so an event is recognizable without looking up.
enum IslandChime: String, CaseIterable, Codable, Sendable, Identifiable {
  case charging, battery, powerMode, connected, headsetLow, focus, sleep, calendar, departure, hour

  var id: String { rawValue }
  var title: String {
    switch self {
    case .charging: "接入电源"
    case .battery: "电量低"
    case .powerMode: "低电量模式"
    case .connected: "设备连接与切换"
    case .headsetLow: "耳机电量低"
    case .focus: "专注模式"
    case .sleep: "进入睡眠专注"
    case .calendar: "日程提醒"
    case .departure: "出发提醒"
    case .hour: "整点报时"
    }
  }

  init?(_ notice: IslandNotice, profile: IslandFocusProfile) {
    switch notice {
    case .volume, .brightness, .unlocked: return nil
    case .charging: self = .charging
    case .batteryLow: self = .battery
    case .lowPower: self = .powerMode
    case .connected: self = .connected
    case .accessoryLow: self = .headsetLow
    case .focus(let on): self = on && profile == .sleep ? .sleep : .focus
    case .calendar: self = .calendar
    case .departure: self = .departure
    }
  }

  func enabled(using options: IslandOptions) -> Bool {
    self == .hour ? options.hourlyChime : options.sound && !options.mutedChimes.contains(self)
  }

  private var score: [(ms: Double, hz: Double, strength: Double, decay: Double)] {
    switch self {
    case .charging: [(1, 385, 0.75, 29), (62, 616, 0.72, 48)]
    case .battery: [(1, 462, 0.78, 16), (97, 346.5, 0.88, 47)]
    case .powerMode: [(1, 539, 0.73, 22), (56, 462, 0.67, 31)]
    case .connected: [(1, 616, 0.64, 14), (48, 924, 0.56, 32)]
    case .headsetLow: [(1, 770, 0.61, 18), (74, 462, 0.75, 32)]
    case .focus: [(1, 462, 0.69, 60), (12, 693, 0.32, 43)]
    case .sleep: [(1, 385, 0.53, 57), (84, 308, 0.55, 62)]
    case .calendar: [(1, 616, 0.68, 32), (110, 770, 0.62, 51)]
    case .departure: [(1, 462, 0.72, 22), (64, 462, 0.51, 17), (149, 693, 0.7, 47)]
    case .hour: [(1, 616, 0.59, 84), (9, 924, 0.24, 59), (110, 308, 0.34, 57)]
    }
  }

  var wave: Data {
    let notes = score.map {
      IslandLockCue.Knock(start: $0.ms / 1000, hz: $0.hz, gain: $0.strength, decay: $0.decay / 1000)
    }
    let ms = score.map { $0.ms + $0.decay * 5 }.max() ?? 300
    return IslandLockCue.render(strikes: notes, milliseconds: Int(max(180, ms)), level: 5500)
  }
}

@MainActor
final class IslandChimePlayer {
  private var cache: [IslandChime: NSSound] = [:]
  private var lastPlayed: (IslandChime, ContinuousClock.Instant)?

  func play(_ cue: IslandChime, preview: Bool = false) {
    if !preview, let previous = lastPlayed, previous.0 == cue,
      previous.1.duration(to: .now) < .milliseconds(800)
    {
      return
    }
    stop()
    if cache[cue] == nil { cache[cue] = NSSound(data: cue.wave) }
    cache[cue]?.currentTime = 0
    cache[cue]?.play()
    lastPlayed = (cue, .now)
  }

  func stop() {
    for sound in cache.values where sound.isPlaying { sound.stop() }
  }
}
