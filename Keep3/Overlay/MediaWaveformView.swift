import AppKit
import QuartzCore
import SwiftUI

struct MediaWaveformStyle: Equatable {
  let barCount: Int
  let barWidth: CGFloat
  let spacing: CGFloat
  let minimumHeight: CGFloat
  let heightRange: CGFloat

  static let regular = MediaWaveformStyle(
    barCount: 9,
    barWidth: 2,
    spacing: 2,
    minimumHeight: 4,
    heightRange: 12
  )

  static let notchedCompact = MediaWaveformStyle(
    barCount: 6,
    barWidth: 1.5,
    spacing: 1.5,
    minimumHeight: 3,
    heightRange: 7
  )

  static let expanded = MediaWaveformStyle(
    barCount: 6,
    barWidth: 2,
    spacing: 2,
    minimumHeight: 4,
    heightRange: 10
  )

  var intrinsicWidth: CGFloat {
    guard barCount > 0 else {
      return 0
    }
    return (CGFloat(barCount) * barWidth)
      + (CGFloat(barCount - 1) * spacing)
  }

  var maximumHeight: CGFloat {
    minimumHeight + heightRange
  }
}

struct MediaWaveformView: View {
  let isPlaying: Bool
  let style: MediaWaveformStyle
  let accent: MediaArtworkAccent
  let scalarSeed: Int

  init(
    seed: String,
    isPlaying: Bool,
    style: MediaWaveformStyle = .regular,
    accent: MediaArtworkAccent
  ) {
    self.isPlaying = isPlaying
    self.style = style
    self.accent = accent
    scalarSeed = seed.utf8.reduce(0) {
      (($0 &* 31) &+ Int($1)) & 0x7FFF
    }
  }

  @Environment(\.islandOptions) private var render
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @Environment(\.hostedInIsland) private var hosted

  var body: some View {
    if hosted && isPlaying && !reduceMotion {
      WaveformLanes(style: style, accent: accent, seed: scalarSeed, meter: render.meter)
        .frame(width: style.intrinsicWidth, height: style.maximumHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    } else {
      staticOrPreview
    }
  }

  private var staticOrPreview: some View {
    TimelineView(
      .animation(
        minimumInterval: render.meter == nil ? 1 / 12 : 1 / 24,
        paused: reduceMotion || !isPlaying
      )
    ) { context in
      let bands = render.meter?.levels
      HStack(alignment: .center, spacing: style.spacing) {
        ForEach(0..<style.barCount, id: \.self) { index in
          Capsule()
            .frame(
              width: style.barWidth,
              height: level(
                at: index,
                date: context.date, bands: bands,
                animated: !reduceMotion && isPlaying
              )
            )
        }
      }
    }
    .foregroundStyle(
      Color(
        .sRGB,
        red: accent.red,
        green: accent.green,
        blue: accent.blue,
        opacity: accent.alpha
      )
    )
    .accessibilityHidden(true)
  }

  private func level(
    at index: Int,
    date: Date, bands: SIMD8<Float>?,
    animated: Bool
  ) -> CGFloat {
    let baseline = Double((scalarSeed + (index * 17)) % 9) / 8
    guard animated else {
      return style.minimumHeight
        + (CGFloat(baseline) * max(0, style.heightRange - 2))
    }
    if let bands {
      let lane = Int((Double(index) * 7 / Double(max(1, style.barCount - 1))).rounded())
      return style.minimumHeight + style.heightRange * CGFloat(bands[lane])
    }
    let phase =
      date.timeIntervalSinceReferenceDate * 5
      + Double(index) * 0.82
      + baseline
    return style.minimumHeight
      + (CGFloat((sin(phase) + 1) / 2) * style.heightRange)
  }
}

/// A changing bar should not invalidate the layout of the whole SwiftUI panel.
/// The meter stays on the audio queue; only its eight scalar levels cross over.
private struct WaveformLanes: NSViewRepresentable {
  let style: MediaWaveformStyle
  let accent: MediaArtworkAccent
  let seed: Int
  let meter: IslandAudioMeter?

  func makeNSView(context: Context) -> WaveformStrip { WaveformStrip(frame: .zero) }

  func updateNSView(_ view: WaveformStrip, context: Context) {
    view.configure(style: style, accent: accent, seed: seed, meter: meter)
  }

  static func dismantleNSView(_ view: WaveformStrip, coordinator: ()) {
    view.stop()
  }
}

@MainActor
final class WaveformStrip: NSView {
  private var style = MediaWaveformStyle.regular
  private var accent = MediaArtworkAccent.fallback
  private var seed = 0
  private var meter: IslandAudioMeter?
  private var timer: Timer?
  private var bars: [CALayer] = []
  private var simulating = false
  private var currentSize: CGSize = .zero
  private static let pulseKey = "wave"

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: NSSize {
    NSSize(width: style.intrinsicWidth, height: style.maximumHeight)
  }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func configure(
    style: MediaWaveformStyle, accent: MediaArtworkAccent,
    seed: Int, meter: IslandAudioMeter?
  ) {
    let geometryChanged = self.style != style || bars.count != style.barCount
    let sourceChanged = geometryChanged || self.meter !== meter || self.seed != seed
    guard sourceChanged || self.accent != accent else { return }
    if sourceChanged { pause() }
    self.style = style
    self.accent = accent
    self.seed = seed
    self.meter = meter
    if geometryChanged {
      for bar in bars { bar.removeFromSuperlayer() }
      bars = (0..<style.barCount).map { _ in
        let bar = CALayer()
        bar.bounds = CGRect(x: 0, y: 0, width: style.barWidth, height: style.minimumHeight)
        bar.cornerRadius = style.barWidth / 2
        layer?.addSublayer(bar)
        return bar
      }
      invalidateIntrinsicContentSize()
      placeBars()
    }
    let color = NSColor(
      srgbRed: accent.red, green: accent.green, blue: accent.blue, alpha: accent.alpha
    ).cgColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for bar in bars { bar.backgroundColor = color }
    CATransaction.commit()
    if sourceChanged { resume() }
  }

  override func layout() {
    super.layout()
    if currentSize != bounds.size { placeBars() }
  }

  private func placeBars() {
    currentSize = bounds.size
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (index, bar) in bars.enumerated() {
      let x =
        bounds.midX - style.intrinsicWidth / 2 + CGFloat(index) * (style.barWidth + style.spacing)
      bar.position = CGPoint(x: x + style.barWidth / 2, y: bounds.midY)
    }
    CATransaction.commit()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { pause() } else { resume() }
  }

  override func viewDidHide() {
    super.viewDidHide()
    pause()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    resume()
  }

  func stop() {
    pause()
    meter = nil
  }

  private func pause() {
    timer?.invalidate()
    timer = nil
    stopSimulating()
  }

  private func resume() {
    guard window != nil, !isHiddenOrHasHiddenAncestor, !bars.isEmpty else { return }
    guard meter != nil else {
      simulate()
      return
    }
    guard timer == nil else { return }
    updateLevels()
    let clock = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] timer in
      guard let self else {
        timer.invalidate()
        return
      }
      MainActor.assumeIsolated {
        if self.window?.isVisible == true { self.updateLevels() }
      }
    }
    clock.tolerance = 0.002
    RunLoop.main.add(clock, forMode: .common)
    timer = clock
  }

  private func updateLevels() {
    guard let levels = meter?.levels else {
      simulate()
      return
    }
    stopSimulating()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (index, bar) in bars.enumerated() {
      let lane = Int((Double(index) * 7 / Double(max(1, style.barCount - 1))).rounded())
      let height = style.minimumHeight + style.heightRange * CGFloat(levels[lane])
      if abs(bar.bounds.height - height) > 0.03 { bar.bounds.size.height = height }
    }
    CATransaction.commit()
  }

  private func simulate() {
    guard !simulating else { return }
    simulating = true
    for (index, bar) in bars.enumerated() {
      let phase = Double(index) * 0.82 + Double((seed + index * 17) % 9) / 8
      let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
      animation.duration = 2 * Double.pi / 5
      animation.repeatCount = .infinity
      animation.values = (0...32).map { n in
        let amplitude = (sin(phase + Double(n) * Double.pi / 16) + 1) / 2
        return style.minimumHeight + style.heightRange * CGFloat(amplitude)
      }
      bar.add(animation, forKey: Self.pulseKey)
    }
  }

  private func stopSimulating() {
    guard simulating else { return }
    simulating = false
    for bar in bars { bar.removeAnimation(forKey: Self.pulseKey) }
  }
}
