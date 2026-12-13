import AppKit
import Foundation

enum IslandLockCue: String, CaseIterable, Equatable, Sendable {
  case lock, unlock

  var title: String { self == .lock ? "锁定音效" : "解锁音效" }

  func enabled(in options: IslandOptions) -> Bool {
    options.lockWidgets && (self == .lock ? options.lockSound : options.unlockSound)
  }

  /// 三叩 — the same three resonances (3:4:5) close in, then open out.
  /// Synthesize every sample here. No recordings or system sound assets.
  struct Knock {
    let start: Double
    let hz: Double
    let gain: Double
    let decay: Double
    var finish: IslandLockCue? = nil

    func sample(at time: Double) -> Double {
      let t = time - start
      guard t > 0 else { return 0 }
      // A small pitch fall as the wood is struck, then a tuned ceramic ring.
      let phase = 2 * Double.pi * hz * (t + 0.00012 * (1 - exp(-t / 0.0018)))
      let contact = (1 - exp(-t / 0.00028)) * exp(-t / 0.0041)
      let wood =
        0.67 * sin(phase * 2.72) + 0.35 * sin(phase * 4.04)
        - 0.32 * sin(phase * 5.16) + 0.22 * sin(phase * 6.63)
      let attack = 1 - exp(-t / 0.00125)
      var ring = (0.72 * sin(phase) + 0.24 * sin(phase * 2.005)) * exp(-t / decay)
      ring += 0.13 * sin(phase * 2.72) * exp(-t / 0.015)
      switch finish {
      case .lock: ring += 0.53 * sin(phase * 0.5) * exp(-t / 0.036)
      case .unlock: ring += 0.12 * sin(phase * 1.988) * exp(-t / 0.045)
      case nil: break
      }
      return gain * (contact * wood + attack * ring)
    }
  }

  private var knocks: [Knock] {
    switch self {
    case .lock:
      [
        Knock(start: 0.001, hz: 770, gain: 0.62, decay: 0.012),
        Knock(start: 0.057, hz: 616, gain: 0.72, decay: 0.014),
        Knock(start: 0.099, hz: 462, gain: 1, decay: 0.027, finish: .lock),
      ]
    case .unlock:
      [
        Knock(start: 0.001, hz: 462, gain: 0.88, decay: 0.016),
        Knock(start: 0.043, hz: 616, gain: 0.73, decay: 0.018),
        Knock(start: 0.112, hz: 770, gain: 0.75, decay: 0.035, finish: .unlock),
      ]
    }
  }

  var wave: Data {
    Self.render(
      strikes: knocks, milliseconds: self == .lock ? 270 : 300,
      level: self == .lock ? 5940.0 : 6180.0)
  }

  static func render(strikes: [Knock], milliseconds: Int, level: Double) -> Data {
    let rate = 48_000
    let count = rate * milliseconds / 1000
    var data = Data()
    func integer<I: FixedWidthInteger>(_ value: I) {
      var little = value.littleEndian
      withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
    data.reserveCapacity(44 + count * 2)
    data.append(contentsOf: "RIFF".utf8)
    integer(UInt32(36 + count * 2))
    data.append(contentsOf: "WAVEfmt ".utf8)
    integer(UInt32(16))
    integer(UInt16(1))
    integer(UInt16(1))
    integer(UInt32(rate))
    integer(UInt32(rate * 2))
    integer(UInt16(2))
    integer(UInt16(16))
    data.append(contentsOf: "data".utf8)
    integer(UInt32(count * 2))

    let fadeFrames = rate * 15 / 1000
    for i in 0..<count {
      let time = Double(i) / Double(rate)
      let sample = strikes.reduce(0.0) { $0 + $1.sample(at: time) }
      let x = min(1, Double(count - 1 - i) / Double(fadeFrames))
      let fade = x * x * (3 - 2 * x)
      integer(Int16(clamping: Int((sample * level * fade).rounded())))
    }
    return data
  }
}

@MainActor
final class IslandLockAudio {
  private var voices: [IslandLockCue: NSSound] = [:]

  func play(_ cue: IslandLockCue) {
    stop()
    if voices[cue] == nil { voices[cue] = NSSound(data: cue.wave) }
    voices[cue]?.currentTime = 0
    voices[cue]?.play()
  }

  func stop() {
    for voice in voices.values where voice.isPlaying { voice.stop() }
  }
}
