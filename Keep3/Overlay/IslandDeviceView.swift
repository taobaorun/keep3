import AppKit
import QuartzCore
import SwiftUI

/// Only the currently visible device and a possible outgoing crossfade are
/// kept decoded. Three-dimensional lighting and geometry are rendered offline.
@MainActor
enum IslandDeviceFrames {
  static let columns = 12
  static let count = columns * columns
  static let duration = 4.8
  private static let cache: NSCache<NSString, NSImage> = {
    let storage = NSCache<NSString, NSImage>()
    storage.countLimit = 2
    return storage
  }()

  static func index(_ seconds: TimeInterval) -> Int {
    guard seconds.isFinite, seconds >= 0 else { return 0 }
    return min(
      count - 1, Int(seconds.truncatingRemainder(dividingBy: duration) * Double(count) / duration))
  }

  static func atlas(_ kind: IslandDeviceKind) -> CGImage? {
    let key = kind.asset as NSString
    let image: NSImage
    if let existing = cache.object(forKey: key) {
      image = existing
    } else {
      guard let loaded = NSImage(named: kind.asset) else { return nil }
      image = loaded
      cache.setObject(image, forKey: key)
    }
    guard let grid = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      grid.width == grid.height, grid.width % columns == 0
    else { return nil }
    return grid
  }

  static func frame(_ kind: IslandDeviceKind, index: Int) -> CGImage? {
    guard (0..<count).contains(index), let grid = atlas(kind) else { return nil }
    let edge = grid.width / columns
    return grid.cropping(
      to: CGRect(x: index % columns * edge, y: index / columns * edge, width: edge, height: edge))
  }
}

struct IslandDeviceView: View {
  let kind: IslandDeviceKind
  let finish: IslandHeadphoneFinish
  var animate = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var visible = false

  var body: some View {
    ZStack {
      if visible, animate, !reduced, let grid = IslandDeviceFrames.atlas(kind) {
        DeviceTurntable(kind: kind, finish: finish, grid: grid)
      } else if let image = IslandDeviceFrames.frame(kind, index: 0) {
        Image(decorative: image, scale: 2).resizable().interpolation(.high).scaledToFit()
          .colorMultiply(kind == .band ? finish.tint : .white)
      } else {
        Image(systemName: kind.systemSymbol).resizable().scaledToFit().foregroundStyle(.white)
      }
    }
    .onAppear { visible = true }
    .onDisappear { visible = false }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct DeviceTurntable: NSViewRepresentable {
  let kind: IslandDeviceKind
  let finish: IslandHeadphoneFinish
  let grid: CGImage

  func makeNSView(context: Context) -> IslandDeviceTurntableView {
    IslandDeviceTurntableView(frame: .zero)
  }

  func updateNSView(_ view: IslandDeviceTurntableView, context: Context) {
    view.configure(kind: kind, finish: finish, grid: grid)
  }

  static func dismantleNSView(_ view: IslandDeviceTurntableView, coordinator: ()) {
    view.stop()
  }
}

/// Move the sampling rectangle on a single texture. Playback never needs to
/// re-layout the settings form or decode another image on each display tick.
@MainActor
final class IslandDeviceTurntableView: NSView {
  private let sprite = CALayer()
  private var model: IslandDeviceKind?
  private var finish: IslandHeadphoneFinish?
  private static let key = "turntable"
  private static let cells: [NSValue] = {
    let n = IslandDeviceFrames.columns
    let step = 1 / CGFloat(n)
    // Layers in this unflipped AppKit view count from the bottom, while the
    // atlas and the static CGImage crop count rows from the top.
    return (0..<IslandDeviceFrames.count).map { index in
      NSValue(
        rect: CGRect(
          x: CGFloat(index % n) * step, y: CGFloat(n - 1 - index / n) * step,
          width: step, height: step))
    }
  }()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setAccessibilityElement(false)
    sprite.contentsRect = Self.cells[0].rectValue
    layer?.addSublayer(sprite)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let side = min(bounds.width, bounds.height)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sprite.frame = CGRect(
      x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    CATransaction.commit()
  }

  func configure(kind: IslandDeviceKind, finish: IslandHeadphoneFinish, grid: CGImage) {
    let tint = kind == .band ? finish : .automatic
    guard kind != model || self.finish != tint else { return }
    model = kind
    self.finish = tint
    let image: CGImage
    if tint == .automatic || tint == .silver {
      image = grid
    } else {
      let renderer = ImageRenderer(
        content: Image(decorative: grid, scale: 1).colorMultiply(tint.tint))
      image = renderer.cgImage ?? grid
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sprite.contents = image
    CATransaction.commit()
    resume()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stop() } else { resume() }
  }

  override func viewDidHide() {
    super.viewDidHide()
    stop()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    resume()
  }

  func stop() {
    sprite.removeAnimation(forKey: Self.key)
  }

  private func resume() {
    guard window != nil, !isHiddenOrHasHiddenAncestor, sprite.contents != nil,
      sprite.animation(forKey: Self.key) == nil
    else { return }
    let spin = CAKeyframeAnimation(keyPath: "contentsRect")
    spin.values = Self.cells
    spin.calculationMode = .discrete
    spin.duration = IslandDeviceFrames.duration
    spin.repeatCount = .infinity
    sprite.add(spin, forKey: Self.key)
  }
}

struct IslandDeviceNotice: View {
  let notice: IslandNotice
  let style: TopSurfacePresentationStyle
  let size: CGSize
  @Environment(\.islandOptions) private var render

  private var name: String { notice.deviceName ?? "" }
  private var reading: IslandHeadset? { render.device?.name == name ? render.device : nil }
  private var displayName: String { reading?.displayName ?? name }
  private var kind: IslandDeviceKind { reading?.kind ?? render.outputKind ?? .detect(name) }
  private var finish: IslandHeadphoneFinish {
    render.preferences.headphoneFinish == .automatic
      ? .infer(name) : render.preferences.headphoneFinish
  }
  private var low: Bool {
    if case .accessoryLow = notice { return true }
    return false
  }
  private var charges: [(String, Int)] {
    guard render.preferences.showDeviceCharge else { return [] }
    if let levels = reading?.displayLevels, !levels.isEmpty { return levels }
    if case .accessoryLow(_, let charge) = notice { return [("电量", charge)] }
    return []
  }
  private var label: String {
    if low { return "耳机电量低" }
    return render.outputName == name && render.preferences.notifyRoutes ? "音频输出" : "已连接"
  }

  var body: some View {
    Group {
      if case .notchAttached(let camera) = style {
        let wing = max(0, (size.width - camera.width) / 2)
        ZStack(alignment: .topLeading) {
          HStack(spacing: 0) {
            art(size: min(size.height - 7, wing - 12)).frame(width: wing, height: size.height)
            Color.clear.frame(width: camera.width, height: camera.height)
            status.frame(width: wing, height: camera.height)
          }
          VStack(spacing: 1) {
            title
            if !charges.isEmpty { levels }
          }
          .frame(
            width: max(0, size.width - wing * 1.25 - 10),
            height: max(0, size.height - camera.height)
          )
          .offset(x: wing * 0.86, y: camera.height - 2)
        }
      } else {
        HStack(spacing: 10) {
          art(size: min(44, size.height - 4))
          VStack(alignment: .leading, spacing: 2) {
            title
            if !charges.isEmpty { levels }
          }
          Spacer(minLength: 2)
          status
        }.padding(.horizontal, 14)
      }
    }
    .frame(width: size.width, height: size.height)
    .foregroundStyle(.white)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      ([label, displayName] + charges.map { "\($0.0) \($0.1)%" }).joined(separator: "，"))
  }

  private var status: some View {
    let silver = Color(.sRGB, red: 194 / 255, green: 200 / 255, blue: 208 / 255)
    return Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(
      low ? .red : silver
    )
    .lineLimit(1).minimumScaleFactor(0.8)
  }
  private var title: some View {
    Text(verbatim: displayName).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
      .truncationMode(.middle).minimumScaleFactor(0.84)
  }
  private var levels: some View {
    HStack(spacing: 8) {
      ForEach(charges, id: \.0) { (part, percent) in
        HStack(spacing: 2) {
          Text(part).foregroundStyle(.white.opacity(0.68))
          Text("\(percent)%").foregroundStyle(
            percent <= Int(render.preferences.lowDeviceBattery) ? .red : .white)
        }
      }
    }.font(.system(size: 10, weight: .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(
      0.8)
  }

  @ViewBuilder private func art(size: CGFloat) -> some View {
    if render.preferences.deviceStyle == .symbol {
      Image(systemName: kind.systemSymbol).font(.system(size: min(20, max(12, size * 0.7))))
        .frame(width: max(0, size))
    } else {
      IslandDeviceView(kind: kind, finish: finish)
        .frame(width: max(0, size), height: max(0, size))
    }
  }
}

/// Scale feedback is triggered on every accepted key repeat, including when
/// the actual system value can no longer change.
struct IslandGaugeView: View {
  let percent: Int
  let gauge: IslandGauge
  let pulse: UInt64
  @Environment(\.accessibilityReduceMotion) private var reduced
  private var animation: Animation? {
    if reduced { return nil }
    switch gauge.response {
    case .instant: return nil
    case .fast: return .easeOut(duration: 0.095)
    case .smooth: return .spring(response: 0.31, dampingFraction: 0.91)
    }
  }

  private var fill: AnyShapeStyle {
    switch gauge.style {
    case .white: AnyShapeStyle(Color.white)
    case .accent: AnyShapeStyle(Color.accentColor)
    case .glow:
      AnyShapeStyle(
        LinearGradient(colors: [.cyan, .white], startPoint: .leading, endPoint: .trailing))
    case .gradient:
      AnyShapeStyle(
        LinearGradient(
          colors: [.cyan, .mistBlue, .yellow], startPoint: .leading, endPoint: .trailing))
    }
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.24))
        Capsule().fill(fill).frame(
          width: geometry.size.width * CGFloat(min(100, max(0, percent))) / 100
        )
        .shadow(color: gauge.style == .glow ? .cyan : .clear, radius: 4)
      }
      .animation(animation, value: percent)
      .keyframeAnimator(
        initialValue: 1.0, trigger: !reduced && (percent == 100 || percent == 0) ? pulse : 0
      ) { bar, amount in
        bar.scaleEffect(
          x: amount, y: 1 + (amount - 1) * 3.0, anchor: percent == 0 ? .trailing : .leading)
      } keyframes: { _ in
        LinearKeyframe(1.048, duration: 0.065)
        SpringKeyframe(1.0, duration: 0.24, spring: .bouncy)
      }
    }.frame(height: 4.5)
  }
}
