import SwiftUI

// The fixture is the supplied 1402 × 54 menu strip at 2×. The final two
// controls (input source and Control Center) stay in the simulated menu bar.
struct StatusIcon: Identifiable {
  let id: String
  let symbol: String
  let center: CGFloat
  let width: CGFloat

  init(_ name: String, _ symbol: String, _ center: CGFloat, _ width: CGFloat = 21) {
    id = name
    self.symbol = symbol
    self.center = center / 2
    self.width = width
  }

  static let apps = [
    Self("芸阁", "books.vertical.fill", 56),
    Self("Starpoint", "location.north.circle.fill", 132),
    Self("OrbStack", "circle.circle.fill", 208),
    Self("AD", "circle.hexagongrid.circle", 280),
    Self("蚂蚁钉", "bolt.circle", 346),
    Self("蚁家", "person.2.circle.fill", 412),
    Self("Rex", "terminal.fill", 484),
    Self("网易有道词典", "character.book.closed.fill", 560, 25),
    Self("Magpie", "bird.fill", 630),
  ]
  static let system = [
    Self("正在播放", "play.circle", 694),
    Self("电池", "battery.75percent", 858, 28),
    Self("Wi-Fi", "wifi", 938),
    Self("聚焦搜索", "magnifyingglass", 1006),
  ]
  static let input = Self("输入法", "keyboard", 772)
  static let controls = Self("控制中心", "switch.2", 1064)
  static let selectable = apps + system
  static let all = (selectable + [input, controls]).sorted { $0.center < $1.center }
}

enum PreviewGeometry {
  // Details and the icon drawer share one expanded width.
  static let width: CGFloat = 300
  static let notchWidth: CGFloat = 112
  static let shoulder: CGFloat = 8
  static let bodyWidth = width - 2 * shoulder
  static let contentWidth = bodyWidth - 32
  static func compactWidth(_ activity: Activity) -> CGFloat {
    switch activity {
    case .priorities: width
    case .player: notchWidth + 2 * 44
    case .calendar: 288
    }
  }

  static func outline(expanded: Bool) -> TopSurfaceShape {
    var shape = TopSurfaceShape(
      presentationStyle: .notchAttached(notchSize: CGSize(width: notchWidth, height: 29)),
      isExpanded: expanded)
    // The production outline normally widens its shoulders on expansion.
    // Keep the vertical edges fixed and animate only the bottom corner radius.
    shape.animatableData.first = shoulder
    return shape
  }
}

struct TrayState {
  var enabled = false
  enum Panel { case compact, drawer, details }
  var panel: Panel = .compact
  var session = SampleSession()

  var expanded: Bool { panel == .drawer }
  var height: CGFloat {
    switch panel {
    case .compact: 32
    case .drawer: 88
    case .details: session.activity == .calendar ? 118 : 160
    }
  }

  func hitsTrigger(x: CGFloat, y: CGFloat) -> Bool {
    let right = PreviewGeometry.compactWidth(session.activity) / 2 - PreviewGeometry.shoulder
    return panel == .compact && enabled && !collected.isEmpty
      && (right - 52...right).contains(x) && (0...10).contains(y)
  }

  mutating func toggleDetails() { panel = panel == .details ? .compact : .details }
  mutating func select(_ activity: Activity) {
    session.activity = activity
    if panel == .details { panel = .compact }
  }

  mutating func showDrawer(_ show: Bool) {
    guard panel != .details else { return }
    panel = show && !collected.isEmpty ? .drawer : .compact
  }

  var retained: Set<String> = []

  var collected: [StatusIcon] {
    enabled ? StatusIcon.selectable.filter { !retained.contains($0.id) } : []
  }

  var remaining: [StatusIcon] {
    StatusIcon.all.filter { icon in !collected.contains { $0.id == icon.id } }
  }

  mutating func enable(_ value: Bool) {
    enabled = value
    showDrawer(value)
  }

  mutating func keepVisible(_ names: Set<String>) {
    retained = names
    showDrawer(true)
  }

  mutating func move(_ icon: StatusIcon) {
    guard enabled, StatusIcon.selectable.contains(where: { $0.id == icon.id }) else { return }
    keepVisible(retained.symmetricDifference([icon.id]))
  }
}

struct Glyph: View {
  let icon: StatusIcon
  // Draw the supplied menu strip as a sprite sheet with a transparent color key.
  private static let strip: NSImage? = {
    guard let url = Bundle.main.url(forResource: "MenuBar", withExtension: "png"),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == 1402, image.height == 54,
      let context = CGContext(
        data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let icons = context.makeImage()?.copy(maskingColorComponents: [0, 83, 0, 83, 0, 75])
    else { return nil }
    return NSImage(cgImage: icons, size: NSSize(width: 701, height: 27))
  }()

  var body: some View {
    if let strip = Self.strip {
      Image(nsImage: strip).resizable()
        .frame(width: 701, height: 27)
        .offset(x: 350.5 - icon.center, y: 1.5)
        .frame(width: icon.width, height: 22).clipped()
    } else {
      Image(systemName: icon.symbol).font(.system(size: 15, weight: .medium))
        .foregroundStyle(.white)
    }
  }
}

struct MenuPreview: View {
  @Binding var state: TrayState
  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @State private var hovered: String?
  @State private var inIsland = false
  private enum Dwell { case enter, leave }
  @State private var dwell: Dwell?

  private static let wallpaper: NSImage? = {
    let url = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Sonoma.heic")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let thumbnail = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 2600,
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: thumbnail, size: .zero)
  }()

  var body: some View {
    GeometryReader { frame in
      let size = frame.size
      let tray = state.collected
      let visible = state.remaining
      let width =
        state.panel == .compact
        ? PreviewGeometry.compactWidth(state.session.activity) : PreviewGeometry.width
      let height = state.height
      let pitch = min(
        34, (size.width / 2 - PreviewGeometry.width / 2 - 151) / CGFloat(visible.count))
      let open = state.expanded
      ZStack(alignment: .topLeading) {
        wallpaper(size: size).onTapGesture { state.panel = .compact }
        systemBar
          .frame(width: size.width, height: 29)
          .background(.black.opacity(0.42))
          .onTapGesture { state.panel = .compact }
        ZStack(alignment: .top) {
          ActivityHeader(session: $state.session) {
            dwell = nil
            state.toggleDetails()
          }
          .frame(height: 32)
          if open {
            IconStrip(icons: tray, hovered: $hovered) { state.move($0) }
              .frame(width: width, height: 42)
              .padding(.top, 33)
              .transition(appearance)
          } else if state.panel == .details {
            ActivityDetails(session: $state.session) { state.panel = .compact }
              .frame(height: height - 46)
              .padding(.top, 32)
              .transition(appearance)
          }
        }
        .frame(width: width, height: height, alignment: .top)
        .background(.black)
        .clipShape(PreviewGeometry.outline(expanded: state.panel != .compact))
        .shadow(
          color: .black.opacity(state.panel == .compact ? 0.13 : 0.28),
          radius: state.panel == .compact ? 3 : 12, y: 4
        )
        .position(x: size.width / 2, y: height / 2)
        if open, let hovered, tray.contains(where: { $0.id == hovered }) {
          hint(hovered + " · 点按留在菜单栏")
            .position(x: size.width / 2, y: 111)
        }
        ForEach(StatusIcon.all) { icon in
          let stored = tray.contains { $0.id == icon.id }
          let barIndex = visible.firstIndex(where: { $0.id == icon.id }) ?? 0
          let barX = size.width - 143 - pitch * (CGFloat(visible.count - barIndex) - 0.5)
          let active = hovered == icon.id && !stored
          let movable = state.enabled && StatusIcon.selectable.contains { $0.id == icon.id }
          Button {
            state.move(icon)
            hovered = nil
          } label: {
            Glyph(icon: icon)
              .scaleEffect(min(0.90, pitch / 28))
              .frame(width: pitch, height: 28)
              .contentShape(Rectangle())
              .background(.white.opacity(active ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 9))
          }
          .buttonStyle(.plain)
          .allowsHitTesting(!stored && movable)
          .accessibilityHidden(stored || !movable)
          .accessibilityLabel(icon.id + "，收进灵动岛")
          .onHover { inside in
            if inside && movable && !stored {
              hovered = icon.id
            } else if hovered == icon.id && !stored {
              hovered = nil
            }
          }
          .opacity(stored ? 0 : 1)
          .position(x: stored ? size.width / 2 + 71 : barX, y: 14.5)
          if active && movable {
            hint(icon.id + " · 点按收进灵动岛")
              .position(x: min(size.width - 110, barX), y: 53)
          }
        }
      }
      .animation(reducedMotion ? nil : .spring(duration: 0.42, bounce: 0.10), value: state.enabled)
      .animation(reducedMotion ? nil : .spring(duration: 0.34, bounce: 0.06), value: state.panel)
      .animation(reducedMotion ? nil : .easeInOut(duration: 0.19), value: state.session.activity)
      .animation(reducedMotion ? nil : .spring(duration: 0.36, bounce: 0.05), value: state.retained)
      .onChange(of: state.enabled) { clearHover() }
      .onChange(of: state.session.activity) { clearHover() }
      .onChange(of: state.panel) {
        if !state.expanded { clearHover() }
      }
      .onContinuousHover { phase in
        guard state.enabled, !tray.isEmpty, state.panel != .details else { return }
        if case .active(let point) = phase {
          let x = point.x - size.width / 2
          if open && abs(x) <= width / 2 && point.y <= height {
            inIsland = true
            dwell = nil
            return
          }
          if state.hitsTrigger(x: x, y: point.y) {
            dwell = .enter
            return
          }
        }
        dwell = open && inIsland ? .leave : nil
      }
      .task(id: dwell) {
        guard let action = dwell else { return }
        do {
          try await Task.sleep(for: .milliseconds(action == .enter ? 250 : 300))
        } catch { return }
        guard dwell == action, !Task.isCancelled, state.panel != .details else { return }
        inIsland = action == .enter
        state.showDrawer(inIsland)
        dwell = nil
      }
    }
    .clipped()
  }

  private var appearance: AnyTransition {
    reducedMotion ? .opacity : .opacity.combined(with: .offset(y: 5))
  }

  private func clearHover() {
    inIsland = false
    hovered = nil
    dwell = nil
  }

  private func hint(_ label: String) -> some View {
    Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
      .padding(.horizontal, 11).padding(.vertical, 6)
      .background(.black.opacity(0.85), in: Capsule())
      .allowsHitTesting(false).transition(.opacity)
  }

  private func wallpaper(size: CGSize) -> some View {
    ZStack {
      LinearGradient(
        colors: [.indigo, .blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
      if let image = Self.wallpaper {
        Image(nsImage: image).resizable().scaledToFill()
          .frame(width: size.width, height: size.height).clipped()
      }
    }
    .frame(width: size.width, height: size.height)
    .contentShape(Rectangle())
  }

  private var systemBar: some View {
    HStack(spacing: 19) {
      Image(systemName: "apple.logo").font(.system(size: 14))
      Text("访达").bold()
      ForEach(["文件", "编辑", "显示", "前往", "窗口", "帮助"], id: \.self) { Text($0) }
      Spacer()
      Text("12月15日 周二  10:24").monospacedDigit()
    }
    .font(.system(size: 12, weight: .medium))
    .foregroundStyle(.white).padding(.horizontal, 15)
    .shadow(color: .black.opacity(0.25), radius: 1)
  }
}
