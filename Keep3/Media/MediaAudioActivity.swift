import AppKit
import CoreAudio

/// Core Audio reports active streams, including those of apps that don't
/// publish a Now Playing session. No tap or recording device is opened.
struct MediaAudioStream: Hashable, Sendable {
  enum Direction { case input, output }
  let pid: pid_t
  let bundleID: String
  let direction: Direction
  var isMediaApp = false
  var objectID = AudioObjectID(kAudioObjectUnknown)

  func interruptionDelay(
    for player: String, pid playerPID: pid_t, frontmostBundleID: String? = nil
  ) -> TimeInterval? {
    let id = bundleID.lowercased()
    let source = player.lowercased()
    guard pid > 0, pid != getpid(), pid != playerPID,
      id != source, !id.hasPrefix(source + "."),
      !(source.hasPrefix("com.apple.safari") && id.hasPrefix("com.apple.webkit.")),
      id != "dev.keep3.keep3", id != "com.apple.controlcenter.keep3mediaservice",
      id != "com.apple.audio.coreaudiod", id != "com.apple.notificationcenterui",
      id != "com.apple.usernoted", id != "com.apple.systemuiserver"
    else { return nil }

    // A meeting can start with a silent participant. Only communications
    // apps qualify on input alone. Ordinary message sounds still get a grace period.
    let role = MediaApplicationRole(id)
    if role == .meeting { return 0.15 }
    if direction == .input { return role == .communication ? 0.15 : nil }
    // Dedicated players may claim Now Playing immediately after opening
    // their output. Other apps get time to finish a short notification.
    if isMediaApp
      || ["com.apple.quicktimeplayerx", "com.apple.podcasts", "com.spotify.client"].contains(id)
    {
      return 0
    }
    if let frontmost = frontmostBundleID?.lowercased(),
      id == frontmost || id.hasPrefix(frontmost + ".")
    {
      return 1.2
    }
    // AVAudioPlayer can keep a background process's output open for over
    // two seconds after a brief alert. A call's input still takes priority.
    return 3
  }
}

@MainActor
protocol MediaAudioObserving: AnyObject {
  var frontmostBundleID: String? { get }
  func start(onChange: @escaping (Set<MediaAudioStream>) -> Void)
  func isActive(_ stream: MediaAudioStream) -> Bool
  func stop()
}

@MainActor
final class CoreAudioActivityObserver: MediaAudioObserving {
  var frontmostBundleID: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
  private var observation: Task<Void, Never>?

  func start(onChange: @escaping (Set<MediaAudioStream>) -> Void) {
    stop()
    observation = Task {
      let session = AudioProcessObservation()
      let events = await session.start()
      for await streams in events {
        guard !Task.isCancelled else { break }
        onChange(streams)
      }
      await session.stop()
    }
  }

  func isActive(_ stream: MediaAudioStream) -> Bool {
    AudioProcessObservation.read(stream.objectID).contains(stream)
  }

  func stop() {
    observation?.cancel()
    observation = nil
  }

  deinit { observation?.cancel() }
}

/// Enumerating and subscribing to all HAL processes can take several frames.
/// Each playback session owns its listeners and delivers the baseline first.
private actor AudioProcessObservation {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private let queue = DispatchQueue(label: "dev.keep3.media.audio-activity")
  private var listeners:
    [AudioObjectID: (AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = [:]
  private var streams: [AudioObjectID: Set<MediaAudioStream>] = [:]
  private var output: AsyncStream<Set<MediaAudioStream>>.Continuation?

  func start() -> AsyncStream<Set<MediaAudioStream>> {
    let (events, continuation) = AsyncStream<Set<MediaAudioStream>>.makeStream()
    output = continuation
    listen(system, property: Self.address(kAudioHardwarePropertyProcessObjectList))
    reloadProcesses()
    output?.yield(active)
    return events
  }

  func stop() {
    output?.finish()
    output = nil
    for id in Array(listeners.keys) { removeListener(for: id) }
    streams.removeAll()
  }

  private var active: Set<MediaAudioStream> { Set(streams.values.joined()) }

  private func reloadProcesses() {
    var property = Self.address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    let stride = MemoryLayout<AudioObjectID>.stride
    guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
      Int(size).isMultiple(of: stride)
    else { return }
    var objects = [AudioObjectID](repeating: 0, count: Int(size) / stride)
    if !objects.isEmpty {
      let status = objects.withUnsafeMutableBytes { bytes in
        guard let base = bytes.baseAddress else {
          return OSStatus(kAudioHardwareBadPropertySizeError)
        }
        return AudioObjectGetPropertyData(system, &property, 0, nil, &size, base)
      }
      guard status == noErr else { return }
    }
    let processes = Set(objects.prefix(Int(size) / stride)).subtracting([
      system, kAudioObjectUnknown,
    ])
    let known = Set(streams.keys)
    for id in known.subtracting(processes) {
      removeListener(for: id)
      streams[id] = nil
    }
    for id in processes.subtracting(known) {
      guard !Task.isCancelled else { return }
      // Some clients notify only the aggregate running or device properties.
      var property = Self.address(kAudioObjectPropertySelectorWildcard)
      property.mScope = kAudioObjectPropertyScopeWildcard
      listen(id, property: property)
      streams[id] = Self.read(id)
    }
  }

  private func listen(_ object: AudioObjectID, property: AudioObjectPropertyAddress) {
    var property = property
    let listener: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
      Task { [weak self] in await self?.changed(object) }
    }
    if AudioObjectAddPropertyListenerBlock(object, &property, queue, listener) == noErr {
      listeners[object] = (property, listener)
    }
  }

  private func changed(_ object: AudioObjectID) {
    guard let output else { return }
    let before = active
    if object == system {
      reloadProcesses()
    } else if streams[object] != nil {
      streams[object] = Self.read(object)
    }
    let after = active
    if after != before { output.yield(after) }
  }

  private func removeListener(for id: AudioObjectID) {
    guard let (address, listener) = listeners.removeValue(forKey: id) else { return }
    var property = address
    AudioObjectRemovePropertyListenerBlock(id, &property, queue, listener)
  }

  private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress
  {
    .init(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }

  static func read(_ object: AudioObjectID) -> Set<MediaAudioStream> {
    func number(_ selector: AudioObjectPropertySelector) -> UInt32 {
      var property = address(selector)
      var value: UInt32 = 0
      var size = UInt32(MemoryLayout.size(ofValue: value))
      guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr
      else { return 0 }
      return value
    }

    let input = number(kAudioProcessPropertyIsRunningInput) != 0
    let output = number(kAudioProcessPropertyIsRunningOutput) != 0
    guard input || output, let pid = pid_t(exactly: number(kAudioProcessPropertyPID)), pid > 0
    else { return [] }

    var property = address(kAudioProcessPropertyBundleID)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout.size(ofValue: value))
    let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value)
    let identifier = status == noErr ? value?.takeRetainedValue() as String? : nil
    let app = NSRunningApplication(processIdentifier: pid)
    let bundleID =
      identifier.flatMap { $0.isEmpty ? nil : $0 }
      ?? app?.bundleIdentifier ?? ""
    var result = Set<MediaAudioStream>()
    if input {
      result.insert(.init(pid: pid, bundleID: bundleID, direction: .input, objectID: object))
    }
    if output {
      let category =
        app?.bundleURL.flatMap(Bundle.init(url:))?
        .object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
      result.insert(
        .init(
          pid: pid, bundleID: bundleID, direction: .output,
          isMediaApp: category == "public.app-category.music"
            || category == "public.app-category.video", objectID: object))
    }
    return result
  }
}
