import AppKit
import CoreAudio
import os

/// Only the eight smoothed magnitudes cross the real-time boundary. There is
/// no PCM history. The callback never waits for the user interface.
final class IslandAudioMeter: Sendable, Equatable {
  static func == (lhs: IslandAudioMeter, rhs: IslandAudioMeter) -> Bool { lhs === rhs }
  private let values = OSAllocatedUnfairLock<SIMD8<Float>?>(initialState: nil)

  var levels: SIMD8<Float>? { values.withLock { $0 } }

  func ingest(_ samples: UnsafeBufferPointer<Float>, coefficients: SIMD8<Float>) {
    guard samples.count >= 32 else { return }
    let count = min(samples.count, 1024)
    var first = SIMD8<Float>(repeating: 0)
    var second = SIMD8<Float>(repeating: 0)
    for index in 0..<count {
      let sample = samples[index]
      guard sample.isFinite else { return }
      let value = coefficients * first - second + SIMD8<Float>(repeating: sample)
      second = first
      first = value
    }
    let energy = first * first + second * second - coefficients * first * second
    var next = SIMD8<Float>(repeating: 0)
    for lane in 0..<8 {
      let magnitude = sqrt(max(0, energy[lane])) / Float(count)
      next[lane] = min(1, sqrt(magnitude * 7))
    }
    _ = values.withLockIfAvailable { [next] old in
      var smoothed = next
      if let previous = old {
        for lane in 0..<8 {
          smoothed[lane] = max(next[lane], previous[lane] * 0.87)
        }
      }
      old = smoothed
    }
  }

  static func coefficients(rate: Double) -> SIMD8<Float> {
    var response = SIMD8<Float>(repeating: 0)
    for (lane, frequency) in [90.0, 180, 360, 720, 1400, 2700, 5000, 9000].enumerated() {
      response[lane] = Float(2 * cos(2 * .pi * min(frequency, rate * 0.45) / rate))
    }
    return response
  }
}

protocol PlayerTapConfiguring: Sendable {
  @available(macOS 14.2, *)
  func configure(pid: pid_t?, meter: IslandAudioMeter?, generation: UInt64) async -> Bool
}

private actor PlayerAudioTap: PlayerTapConfiguring {
  private var tap = AudioObjectID(kAudioObjectUnknown)
  private var device = AudioDeviceID(kAudioObjectUnknown)
  private var callback: AudioDeviceIOProcID?
  private var lastGeneration: UInt64 = 0
  private let queue = DispatchQueue(label: "dev.keep3.waveform", qos: .userInitiated)

  @available(macOS 14.2, *)
  func configure(pid: pid_t?, meter: IslandAudioMeter?, generation: UInt64) -> Bool {
    guard generation >= lastGeneration else { return false }
    lastGeneration = generation
    close()
    guard let pid, let meter, !Task.isCancelled else { return false }
    var owner = pid
    var property = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var process = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &property,
        UInt32(MemoryLayout<pid_t>.size), &owner, &size, &process) == noErr,
      process != kAudioObjectUnknown
    else { return false }
    let description = CATapDescription(monoMixdownOfProcesses: [process])
    description.name = "Keep3 播放器波形"
    description.isPrivate = true
    description.muteBehavior = .unmuted
    guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return false }
    var ready = false
    defer { if !ready { close() } }
    var format = AudioStreamBasicDescription()
    property.mSelector = kAudioTapPropertyFormat
    size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &format) == noErr,
      format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 1,
      format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
      format.mSampleRate.isFinite, format.mSampleRate >= 8000
    else { return false }

    let config: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Keep3 播放器波形",
      kAudioAggregateDeviceUIDKey: "dev.keep3.meter." + UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [
          kAudioSubTapUIDKey: description.uuid.uuidString,
          kAudioSubTapDriftCompensationKey: true,
        ]
      ],
    ]
    guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &device) == noErr,
      !Task.isCancelled
    else { return false }
    let response = IslandAudioMeter.coefficients(rate: format.mSampleRate)
    let registered = AudioDeviceCreateIOProcIDWithBlock(&callback, device, queue) {
      _, input, _, _, _ in
      guard input.pointee.mNumberBuffers > 0 else { return }
      let buffer = input.pointee.mBuffers
      guard buffer.mNumberChannels == 1, let bytes = buffer.mData else { return }
      let samples = UnsafeBufferPointer(
        start: bytes.assumingMemoryBound(to: Float.self),
        count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
      meter.ingest(samples, coefficients: response)
    }
    guard registered == noErr, let callback, !Task.isCancelled,
      AudioDeviceStart(device, callback) == noErr
    else { return false }
    ready = true
    return true
  }

  @available(macOS 14.2, *)
  private func close() {
    if let callback {
      AudioDeviceStop(device, callback)
      AudioDeviceDestroyIOProcID(device, callback)
      self.callback = nil
    }
    if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
    if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    device = AudioDeviceID(kAudioObjectUnknown)
    tap = AudioObjectID(kAudioObjectUnknown)
  }
}

@MainActor
final class PlayerSpectrum {
  private let session: any PlayerTapConfiguring
  private var process: pid_t?
  private var generation: UInt64 = 0
  private var task: Task<Void, Never>?
  var onUpdate: (IslandAudioMeter?, String?) -> Void = { _, _ in }

  init(session: any PlayerTapConfiguring = PlayerAudioTap()) {
    self.session = session
  }

  func update(source: String?, enabled: Bool) {
    guard enabled else {
      stop()
      return
    }
    guard #available(macOS 14.2, *) else {
      onUpdate(nil, "此系统使用模拟波形。")
      return
    }
    guard let source,
      let running = NSRunningApplication.runningApplications(withBundleIdentifier: source)
        .first(where: { !$0.isTerminated && $0.processIdentifier != getpid() })
    else {
      stop()
      onUpdate(nil, "正在等待可用的播放器。")
      return
    }
    connect(to: running.processIdentifier)
  }

  @available(macOS 14.2, *)
  func connect(to pid: pid_t) {
    guard process != pid else { return }
    generation &+= 1
    let token = generation
    task?.cancel()
    process = pid
    let tap = session
    let meter = IslandAudioMeter()
    onUpdate(nil, "正在连接播放器…")
    task = Task { [weak self] in
      let available = await tap.configure(pid: pid, meter: meter, generation: token)
      guard let self, self.generation == token, !Task.isCancelled else { return }
      if available {
        self.onUpdate(meter, "已连接当前播放器。无音频输入时使用模拟波形。")
      } else {
        self.onUpdate(nil, "尚未获得音频或来源不支持。当前显示模拟波形。")
      }
    }
  }

  func stop() {
    guard process != nil else { return }
    process = nil
    generation &+= 1
    let token = generation
    task?.cancel()
    if #available(macOS 14.2, *) {
      let tap = session
      task = Task { _ = await tap.configure(pid: nil, meter: nil, generation: token) }
    }
    onUpdate(nil, nil)
  }
}
