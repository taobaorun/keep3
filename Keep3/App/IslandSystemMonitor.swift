import AppIntents
import AppKit
import ApplicationServices

/// A user-configured Focus filter does not need to read any system preference files.
struct Keep3FocusFilter: SetFocusFilterIntent {
  static let title: LocalizedStringResource = "过滤顶部提示"
  static let description = IntentDescription("启用此专注模式时，仅保留在 Keep3 设置中允许的提示。")

  @Parameter(title: "启用专注过滤", default: false)
  var filtering: Bool

  @Parameter(title: "专注类型", default: .other)
  var profile: IslandFocusProfile

  var displayRepresentation: DisplayRepresentation {
    if filtering { return DisplayRepresentation(title: "\(profile.title) · 仅显示允许的提示") }
    return DisplayRepresentation(title: "显示日常提示")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    NotificationCenter.default.post(
      name: .keep3FocusFilterChanged, object: FocusSelection(active: filtering, profile: profile))
    return .result()
  }

  static func currentSetting() async -> FocusSelection {
    guard let intent = try? await Self.current else { return .init(active: false, profile: .other) }
    return .init(active: intent.filtering, profile: intent.profile)
  }
}

extension Notification.Name {
  fileprivate static let keep3FocusFilterChanged = Notification.Name("Keep3FocusFilterChanged")
}

struct FocusSelection: Equatable, Sendable {
  let active: Bool
  let profile: IslandFocusProfile
}

struct IslandSystemState: Equatable {
  var power: IslandPowerReading?
  var output: IslandOutputReading?
  var headset: IslandHeadset?
  var brightness: Int?
  var devices: [IslandHeadset] = []
  var focused = false
  var focusProfile: IslandFocusProfile = .other
  var handlesKeys = false
}

/// Only the system-defined consumer controls are eligible. Normal keyboard
/// events never enter this event mask. Unhandled input always stays with macOS.
enum IslandAdjustmentKey: Int {
  case louder = 0
  case quieter = 1
  case brighter = 2
  case dimmer = 3
  case mute = 7

  static func decode(_ data: Int) -> (key: Self, pressed: Bool, repeatKey: Bool)? {
    let phase = (data >> 8) & 0xff
    guard phase == 0x0a || phase == 0x0b, let key = Self(rawValue: (data >> 16) & 0xffff)
    else { return nil }
    return (key, phase == 0x0a, data & 1 != 0)
  }

  var isVolume: Bool { self != .brighter && self != .dimmer }
}

@MainActor
private final class AdjustmentKeyMonitor {
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var consumed: Set<IslandAdjustmentKey> = []
  private var adjust: ((IslandAdjustmentKey, Float) -> Bool)?

  func start(adjust: @escaping (IslandAdjustmentKey, Float) -> Bool) -> Bool {
    if port != nil { return true }
    guard AXIsProcessTrusted() else { return false }
    let mask = CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: mask,
        callback: { _, type, event, info in
          guard let info, type.rawValue == NSEvent.EventType.systemDefined.rawValue else {
            return Unmanaged.passUnretained(event)
          }
          guard let native = NSEvent(cgEvent: event), native.type == .systemDefined,
            native.subtype.rawValue == 8
          else { return Unmanaged.passUnretained(event) }
          let data = native.data1
          let flags = native.modifierFlags
          let object = Unmanaged<AdjustmentKeyMonitor>.fromOpaque(info).takeUnretainedValue()
          let accepted = MainActor.assumeIsolated { object.accept(data: data, flags: flags) }
          return accepted ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
    else { return false }
    self.port = port
    self.source = source
    self.adjust = adjust
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    return true
  }

  private func accept(data: Int, flags: NSEvent.ModifierFlags) -> Bool {
    guard let input = IslandAdjustmentKey.decode(data) else { return false }
    if !input.pressed { return consumed.remove(input.key) != nil }
    let flags = flags.intersection([.option, .control, .shift, .command])
    guard flags.isEmpty || flags == [.option, .shift] else { return false }
    if input.key == .mute && input.repeatKey { return consumed.contains(.mute) }
    guard adjust?(input.key, flags.isEmpty ? 1.0 / 16 : 1.0 / 64) == true else { return false }
    consumed.insert(input.key)
    return true
  }

  func stop() {
    if let port { CGEvent.tapEnable(tap: port, enable: false) }
    if let source { CFRunLoopSourceInvalidate(source) }
    if let port { CFMachPortInvalidate(port) }
    self.source = nil
    self.port = nil
    adjust = nil
    consumed.removeAll()
  }
}

@MainActor
final class IslandSystemMonitor {
  var onChange: (IslandSystemState) -> Void = { _ in }
  var onNotice: (IslandNotice) -> Void = { _ in }
  var onChime: () -> Void = {}
  var canHandleKeys: () -> Bool = { false }
  private let output = IslandOutput()
  private let power = IslandPowerObserver()
  private lazy var brightness = IslandBrightness()
  private let keys = AdjustmentKeyMonitor()
  private var options = IslandOptions()
  private var brightnessPoll: Task<Void, Never>?
  private var headsetPoll: Task<Void, Never>?
  private var focusTask: Task<Void, Never>?
  private var focusObserver: NSObjectProtocol?
  private var chime: Task<Void, Never>?
  private var headsets: [IslandHeadset]?
  private var lastConnection: (String, ContinuousClock.Instant)?
  private var resample: Task<Void, Never>?
  private(set) var state = IslandSystemState()

  func update(_ value: IslandOptions) {
    options = value
    configurePower()
    configureAudio()
    configureBrightness()
    configureHeadsets()
    configureFocus()
    if options.replaceSystemHUD && (options.notifyVolume || options.notifyBrightness)
      && AXIsProcessTrusted()
    {
      state.handlesKeys = keys.start { [weak self] key, amount in
        self?.handle(key, step: amount) ?? false
      }
    } else {
      keys.stop()
      state.handlesKeys = false
    }
    configureChime()
    onChange(state)
  }

  func stop() {
    keys.stop()
    brightnessPoll?.cancel()
    brightnessPoll = nil
    headsetPoll?.cancel()
    headsetPoll = nil
    headsets = nil
    resample?.cancel()
    resample = nil
    lastConnection = nil
    chime?.cancel()
    chime = nil
    focusTask?.cancel()
    focusTask = nil
    if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
    focusObserver = nil
    output.stop()
    power.stop()
    state = .init()
  }

  func setVolume(_ volume: Double) {
    if options.showOutputSlider { _ = output.setVolume(volume) }
  }

  private func configurePower() {
    if !options.notifyBattery && !options.notifyLowPower
      && !(options.lockWidgets && options.lockBattery)
    {
      power.stop()
      state.power = nil
      return
    }
    power.onChange = { [weak self] reading in
      guard let self else { return }
      let notice = reading.change(from: state.power, threshold: Int(options.lowBattery))
      state.power = reading
      onChange(state)
      if let notice { onNotice(notice) }
    }
    power.start()
  }

  private func configureAudio() {
    guard
      options.notifyVolume || options.showOutputSlider || options.notifyDevices
        || options.notifyRoutes
        || (options.lockWidgets && options.lockDevices)
    else {
      output.stop()
      state.output = nil
      return
    }
    output.onChange = { [weak self] reading in
      guard let self else { return }
      let previous = state.output
      let notice = reading?.change(from: previous)
      state.output = reading
      if let reading, let previous, let name = reading.name,
        reading.device != previous.device || name != previous.name
      {
        if options.notifyDevices && reading.wireless {
          sampleHeadsets()
          resample?.cancel()
          resample = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard self?.options.notifyDevices == true else { return }
            self?.sampleHeadsets()
          }
        }
        onChange(state)
        if options.notifyRoutes || (reading.wireless && options.notifyDevices) { connected(name) }
      } else {
        onChange(state)
        if let notice { onNotice(notice) }
      }
    }
    output.start()
  }

  private func connected(_ name: String) {
    if let lastConnection, lastConnection.0 == name,
      lastConnection.1.duration(to: .now) < .seconds(3)
    {
      return
    }
    lastConnection = (name, .now)
    onNotice(.connected(name))
  }

  private func configureBrightness() {
    guard options.notifyBrightness else {
      brightnessPoll?.cancel()
      brightnessPoll = nil
      state.brightness = nil
      return
    }
    guard brightnessPoll == nil else { return }
    sampleBrightness()
    brightnessPoll = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(200), tolerance: .milliseconds(50)) } catch {
          return
        }
        guard let self else { return }
        self.sampleBrightness()
      }
    }
  }

  private func sampleBrightness() {
    let value = brightness.value.map { Int(($0 * 100).rounded()) }
    let previous = state.brightness
    guard previous != value else { return }
    state.brightness = value
    onChange(state)
    if let value, previous != nil { onNotice(.brightness(value)) }
  }

  private func configureHeadsets() {
    guard options.notifyDevices else {
      headsetPoll?.cancel()
      headsetPoll = nil
      headsets = nil
      state.headset = nil
      state.devices = []
      resample?.cancel()
      resample = nil
      return
    }
    guard headsetPoll == nil else { return }
    headsetPoll = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        self?.sampleHeadsets()
        do { try await Task.sleep(for: .seconds(12), tolerance: .seconds(2)) } catch { return }
      }
    }
  }

  private func sampleHeadsets() {
    let current = IslandHeadset.connected()
    let prior = headsets
    guard prior != current else { return }
    headsets = current
    state.devices = current
    state.headset = current.first(where: { $0.name == state.output?.name }) ?? current.first
    onChange(state)
    guard let prior else { return }
    for device in current {
      guard let notice = device.change(from: prior, threshold: Int(options.lowDeviceBattery))
      else { continue }
      if case .connected(let name) = notice { connected(name) } else { onNotice(notice) }
    }
  }

  private func configureFocus() {
    // An explicitly linked Focus may silence other notices even when
    // the user has switched off the Focus-change banner itself.
    guard focusObserver == nil else { return }
    focusObserver = NotificationCenter.default.addObserver(
      forName: .keep3FocusFilterChanged, object: nil, queue: .main
    ) { [weak self] note in
      guard let selection = note.object as? FocusSelection else { return }
      MainActor.assumeIsolated {
        guard let self else { return }
        self.focusTask?.cancel()
        guard selection.active != self.state.focused || selection.profile != self.state.focusProfile
        else { return }
        self.state.focused = selection.active
        if selection.active { self.state.focusProfile = selection.profile }
        self.onChange(self.state)
        self.onNotice(.focus(selection.active))
      }
    }
    focusTask = Task { @MainActor [weak self] in
      let filtering = await Keep3FocusFilter.currentSetting()
      guard let self, !Task.isCancelled else { return }
      self.state.focused = filtering.active
      self.state.focusProfile = filtering.profile
      self.onChange(self.state)
    }
  }

  private func configureChime() {
    chime?.cancel()
    guard options.hourlyChime else {
      chime = nil
      return
    }
    chime = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard
          let next = Calendar.current.nextDate(
            after: .now, matching: DateComponents(minute: 0, second: 0),
            matchingPolicy: .nextTime)
        else { return }
        do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch {
          return
        }
        guard let self else { return }
        if !self.state.focused && abs(next.timeIntervalSinceNow) < 10 {
          self.onChime()
        }
      }
    }
  }

  private func handle(_ key: IslandAdjustmentKey, step: Float) -> Bool {
    let focused = options.rule(for: state.focusProfile)
    guard canHandleKeys(), options.replaceSystemHUD,
      !state.focused || (key.isVolume ? focused.volume : focused.brightness)
    else { return false }
    if key.isVolume {
      guard options.notifyVolume, let current = state.output, let volume = current.volume,
        current.adjustable
      else { return false }
      if key == .mute { return output.setMuted(!current.muted) }
      let result = output.setVolume(Double(volume + (key == .louder ? step : -step)))
      if result, state.output?.level == current.level, let level = current.level {
        onNotice(.volume(level: level, muted: state.output?.muted ?? false))
      }
      return result
    }
    guard options.notifyBrightness else { return false }
    let previous = state.brightness
    guard brightness.adjust(by: key == .brighter ? step : -step) else { return false }
    sampleBrightness()
    if let previous, state.brightness == previous { onNotice(.brightness(previous)) }
    return true
  }
}
