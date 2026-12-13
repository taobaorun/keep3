import AppKit
import SwiftUI

private struct IslandLockBackdropKey: EnvironmentKey {
  static let defaultValue = IslandLockBackdrop()
}

extension EnvironmentValues {
  var lockBackdrop: IslandLockBackdrop {
    get { self[IslandLockBackdropKey.self] }
    set { self[IslandLockBackdropKey.self] = newValue }
  }
}

struct IslandLockBackdropModifier: ViewModifier {
  @ObservedObject var source: IslandLockBackdropSource

  func body(content: Content) -> some View {
    content.environment(\.lockBackdrop, source.current)
  }
}

/// Derive conservative reserved areas from display geometry only. No inspection
/// of the clock, login controls, user names, picture or lock message is needed.
struct IslandLockLayout {
  let badge: SurfaceLayout?
  let status: CGRect?
  let player: CGRect?
  let controls: IslandLockControlLayout?
  let clockReserve: CGRect
  let userReserve: CGRect

  init(display: IslandDisplay, summary: IslandLockSummary, options: IslandOptions, preview: Bool) {
    let screen = display.descriptor.frame
    let descriptor = display.descriptor.adjusted(options)
    let safe = descriptor.safeAreaInsets
    badge =
      options.lockGlyph
      ? DisplayGeometry(descriptor: descriptor).islandNoticeLayout(.unlocked) : nil
    let hasStatus =
      !summary.items.isEmpty || preview
      || (options.lockWidgets
        && (options.lockBattery || options.lockDevices || options.lockFocus))
    let row = IslandLockPanel.placement(on: screen, preview: preview)
    let statusHeight = hasStatus ? row.height : 0
    let left = screen.minX + max(16, safe.left + 8)
    let right = screen.maxX - max(16, safe.right + 8)
    let center = (left + right) / 2
    let availableWidth = max(0, right - left)
    let width = min(availableWidth, 376)
    let hasPlayer = (summary.playback != nil || summary.awaitingTrack) && width >= 244

    // Keep the existing full/compact card breakpoints. Only spare space is
    // used to increase separation on tall, notched or unusually inset displays.
    let clock = max(screen.maxY - row.maxY, safe.top + min(96, screen.height * 0.2))
    let user = max(min(246, screen.height * 0.29), safe.bottom + min(112, screen.height * 0.22))
    let gap: CGFloat = 14
    let room = screen.height - clock - statusHeight - gap - user
    let volume = preview ? (!options.lockAllowsControls || options.lockVolume) : options.lockVolume
    let regular: CGFloat = volume ? 222 : 190
    let compact: CGFloat = volume ? 184 : 158
    let interactive = (preview || options.lockAllowsControls) && room >= compact
    let height = interactive ? (room >= regular ? regular : compact) : 158
    let slack = max(0, room - (hasPlayer ? height : 0))
    let tall = min(88, max(0, (screen.height - 1080) * 0.16))
    let topExtra = min(
      slack * 0.32,
      tall + min(20, safe.top / 2)
        + max(0, min(248, screen.height * 0.29) - clock))
    let bottomExtra = min(
      slack * 0.32,
      tall + min(18, safe.bottom / 2)
        + max(0, min(246, screen.height * 0.32) - user))
    clockReserve = CGRect(
      x: screen.minX, y: screen.maxY - clock - topExtra,
      width: screen.width, height: clock + topExtra)
    userReserve = CGRect(
      x: screen.minX, y: screen.minY, width: screen.width,
      height: user + bottomExtra)

    let statusWidth = min(availableWidth, row.width)
    let statusY = clockReserve.minY - statusHeight
    status =
      hasStatus && statusWidth >= 122 && statusY >= userReserve.maxY + gap
      ? CGRect(x: center - statusWidth / 2, y: statusY, width: statusWidth, height: statusHeight)
      : nil
    let safeTop = statusY - gap
    let bottom = userReserve.maxY
    guard hasPlayer, safeTop - bottom >= height - 0.001 else {
      player = nil
      controls = nil
      return
    }
    let x = min(right - width, max(left, center - width / 2 + options.lockPlayerX))
    let y = min(
      safeTop - height, max(bottom, (safeTop + bottom - height) / 2 + options.lockPlayerY))
    let frame = CGRect(x: x, y: y, width: width, height: height)
    player = frame
    controls = interactive ? IslandLockControlLayout(size: frame.size, volume: volume) : nil
  }
}

struct IslandLockGlyph: View {
  enum Motion { case close, open, preview, settled }
  let motion: Motion
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var raised: Bool
  @State private var seated = false

  init(_ motion: Motion) {
    self.motion = motion
    _raised = State(initialValue: motion != .open && motion != .settled)
  }

  var body: some View {
    ZStack {
      Path { p in
        p.move(to: CGPoint(x: 6, y: 10))
        p.addLine(to: CGPoint(x: 6, y: 6.7))
        p.addCurve(
          to: CGPoint(x: 14, y: 6.7), control1: CGPoint(x: 6, y: 1.1),
          control2: CGPoint(x: 14, y: 1.1))
        p.addLine(to: CGPoint(x: 14, y: 10))
      }
      .stroke(.white, style: StrokeStyle(lineWidth: 1.85, lineCap: .round))
      .rotationEffect(.degrees(raised ? -30 : 0), anchor: UnitPoint(x: 0.3, y: 0.5))
      .offset(y: raised ? -0.7 : 0)
      RoundedRectangle(cornerRadius: 2.3, style: .continuous)
        .fill(.white).frame(width: 13, height: 9.8).offset(y: 4.2)
    }
    .frame(width: 20, height: 20)
    .scaleEffect(reduced ? 1 : seated ? 1 : 0.93)
    .accessibilityLabel(raised ? "已解锁" : "已锁定")
    .task(id: motion) {
      if reduced || motion == .settled {
        seated = true
        raised = motion == .open
        return
      }
      do { try await Task.sleep(for: .milliseconds(36)) } catch { return }
      withAnimation(.spring(response: 0.29, dampingFraction: 0.77)) {
        raised = motion == .open
        seated = true
      }
      if motion == .preview {
        do { try await Task.sleep(for: .seconds(3.20)) } catch { return }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) { raised = true }
      }
    }
  }
}

struct IslandLockCap: View {
  let style: TopSurfacePresentationStyle
  let size: CGSize
  let motion: IslandLockGlyph.Motion

  var body: some View {
    ZStack {
      IslandLockGlyph(motion)
        .position(x: centerX, y: size.height / 2)
    }
    .frame(width: size.width, height: size.height)
    .standaloneIsland(TopSurfaceShape(presentationStyle: style, isExpanded: false))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("island.lock.cap")
    .allowsHitTesting(false)
  }

  var centerX: CGFloat {
    if case .notchAttached(let camera) = style {
      return (size.width - camera.width) / 4 + 2
    }
    return size.width / 2
  }
}

struct IslandLockStatusRow: View {
  let items: [IslandLockSummary.Item]
  var preview = false
  @Environment(\.accessibilityReduceTransparency) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.lockBackdrop) private var backdrop
  private var solid: Bool { reduced || contrast == .increased }

  var body: some View {
    VStack(spacing: 6) {
      if preview {
        Text("锁屏预览").font(.system(size: 11, weight: .medium))
          .padding(.horizontal, 9).padding(.vertical, 2)
          .background(.black.opacity(solid ? 1 : 0.65), in: Capsule())
      }
      if !items.isEmpty {
        ViewThatFits(in: .horizontal) {
          row(items, spacing: 21).fixedSize()
          row(items, spacing: 11).fixedSize()
          VStack(spacing: 4) {
            let n = (items.count + 1) / 2
            row(Array(items.prefix(n)), spacing: 12)
            if items.count > n { row(Array(items.dropFirst(n)), spacing: 12) }
          }
        }
        .padding(.horizontal, 17).padding(.vertical, 8)
        .background(
          .black.opacity(solid ? 1 : 0.58 + 0.11 * backdrop.shading),
          in: RoundedRectangle(cornerRadius: 21, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 21, style: .continuous)
            .strokeBorder(
              .white.opacity(solid ? 0.55 : 0.16 + 0.09 * backdrop.shading), lineWidth: 0.65)
        }
      }
    }
    .foregroundStyle(.white)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("island.lockSummary")
  }

  private func row(_ fields: [IslandLockSummary.Item], spacing: CGFloat) -> some View {
    HStack(spacing: spacing) {
      ForEach(fields) { field in
        HStack(spacing: 5) {
          Image(systemName: field.symbol).font(.system(size: 14, weight: .regular))
          Text(field.text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            .monospacedDigit().truncationMode(.tail)
        }
        .shadow(color: .black.opacity(0.56), radius: 3, y: 1)
        .accessibilityElement(children: .combine)
      }
    }
  }
}

/// Original sample art shared by the appearance picker and desktop demo.
private struct LockExampleArtwork: View {
  var body: some View {
    Canvas { context, size in
      let w = size.width
      let h = size.height
      let rect = CGRect(origin: .zero, size: size)
      context.fill(
        Path(rect),
        with: .linearGradient(
          Gradient(colors: [
            Color(red: 0.20, green: 0.25, blue: 0.52), Color(red: 0.91, green: 0.45, blue: 0.39),
            Color(red: 1, green: 0.78, blue: 0.49),
          ]),
          startPoint: .zero, endPoint: CGPoint(x: 0, y: 0.76 * h)))
      context.fill(
        Path(ellipseIn: CGRect(x: w * 0.52, y: h * 0.33, width: w * 0.25, height: h * 0.25)),
        with: .color(Color(red: 1, green: 0.92, blue: 0.74)))
      for i in 0...2 {
        let n = CGFloat(i)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h * (0.47 + n * 0.16)))
        p.addCurve(
          to: CGPoint(x: w, y: h * (0.68 + n * 0.07)),
          control1: CGPoint(x: w * 0.29, y: h * (0.55 + n * 0.15)),
          control2: CGPoint(x: w * 0.36, y: h * (0.8 - n * 0.07)))
        p.addLine(to: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: 0, y: h))
        p.closeSubpath()
        context.fill(
          p,
          with: .color(
            [
              Color(red: 0.36, green: 0.37, blue: 0.56), Color(red: 0.19, green: 0.36, blue: 0.53),
              Color(red: 0.10, green: 0.20, blue: 0.35),
            ][i]))
      }
    }
  }
}

struct IslandLockCardSurface: View {
  let material: IslandLockMaterial
  @Environment(\.accessibilityReduceTransparency) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.lockBackdrop) private var backdrop

  private var solid: Bool { reduced || contrast == .increased }
  private let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)

  var body: some View {
    ZStack {
      if solid {
        shape.fill(Color(white: 0.12))
      } else {
        switch material {
        case .clear:
          shape.fill(
            LinearGradient(
              colors: [
                .black.opacity(0.59 + 0.08 * backdrop.shading),
                .black.opacity(0.63 + 0.10 * backdrop.shading),
              ],
              startPoint: .topLeading, endPoint: .bottomTrailing))
        case .glass:
          shape.fill(.ultraThinMaterial)
          shape.fill(
            LinearGradient(
              colors: [.white.opacity(0.09), .black.opacity(0.20), .black.opacity(0.10)],
              startPoint: .topLeading, endPoint: .bottomTrailing))
          shape.fill(.black.opacity(0.23 + 0.065 * backdrop.shading))
          shape.strokeBorder(.white.opacity(0.23), lineWidth: 3).blur(radius: 3)
        case .frosted:
          shape.fill(.thickMaterial)
          shape.fill(Color(white: 0.16).opacity(0.36))
          shape.fill(.black.opacity(0.12 * backdrop.shading))
        }
      }
      shape.strokeBorder(
        LinearGradient(
          stops: [
            .init(color: .white.opacity(0.63), location: 0),
            .init(color: .white.opacity(0.13), location: 0.32),
            .init(color: .white.opacity(0.09), location: 0.68),
            .init(color: .white.opacity(0.37), location: 1),
          ], startPoint: .topLeading, endPoint: .bottomTrailing),
        lineWidth: solid || material == .glass ? 1.3 : 0.75)
    }
    .environment(\.colorScheme, .dark)
    .shadow(color: .black.opacity(solid ? 0 : 0.13), radius: 8, y: 4)
    .accessibilityHidden(true)
  }
}

struct IslandLockMusicCard: View {
  let track: IslandLockTrack
  let material: IslandLockMaterial
  var sampleTime: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header(compact: false)
      if let total = track.duration, let start = track.position(at: sampleTime ?? .now) {
        if sampleTime != nil {
          progress(start, of: total).accessibilityIdentifier("island.lock.sampleProgress")
        } else {
          TimelineView(.periodic(from: .now, by: 1)) { time in
            progress(track.position(at: time.date) ?? start, of: total)
          }
        }
      }
    }
    .foregroundStyle(.white)
    .shadow(color: .black.opacity(0.38), radius: 2, y: 1)
    .padding(.horizontal, 19)
    .padding(.vertical, 17)
    .frame(maxWidth: 352)
    .background { IslandLockCardSurface(material: material) }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("island.lock.music")
    .allowsHitTesting(false)
  }

  func header(compact: Bool) -> some View {
    HStack(spacing: 13) {
      cover
        .frame(width: compact ? 40 : 54, height: compact ? 40 : 54)
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
          RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
        }
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: compact ? 2 : 4) {
        Text(track.title)
          .font(.system(size: compact ? 14 : 16, weight: .semibold))
          .lineLimit(1)
        Text(track.artist.flatMap { $0.isEmpty ? nil : $0 } ?? (track.playing ? "正在播放" : "已暂停"))
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.white.opacity(0.93)).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: track.playing ? "waveform" : "pause.fill")
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(.white.opacity(0.9))
        .accessibilityLabel(track.playing ? "正在播放" : "已暂停")
    }
  }

  @ViewBuilder
  private var cover: some View {
    if track.example {
      LockExampleArtwork()
    } else if let image = MediaArtworkDecoder.decode(track.artwork) {
      Image(decorative: image, scale: 1).resizable().scaledToFill()
    } else {
      ZStack {
        Color.white.opacity(0.15)
        Image(systemName: "music.note").font(.system(size: 23, weight: .light))
      }
    }
  }

  private func progress(_ position: TimeInterval, of total: TimeInterval) -> some View {
    VStack(spacing: 6) {
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Capsule().fill(.white.opacity(0.28))
          Capsule().fill(.white.opacity(0.95)).frame(width: geometry.size.width * position / total)
        }
      }.frame(height: 4)
      HStack {
        Text(MediaSurfacePresentation.timeLabel(position))
        Spacer()
        Text("−" + MediaSurfacePresentation.timeLabel(max(0, total - position)))
      }
      .font(.system(size: 11, weight: .medium)).monospacedDigit()
      .foregroundStyle(.white.opacity(0.86))
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("播放进度")
    .accessibilityValue((position / total).formatted(.percent.precision(.fractionLength(0))))
  }
}

struct IslandLockPlayerWidget: View {
  @ObservedObject var feed: IslandLockTrackFeed
  let material: IslandLockMaterial
  var layout: IslandLockControlLayout?
  var separateControls = false

  var body: some View {
    if let track = feed.track {
      if let layout, track.controls != nil {
        IslandLockInteractiveCard(
          feed: feed, material: material, layout: layout, separateControls: separateControls)
      } else {
        IslandLockMusicCard(track: track, material: material)
      }
    }
  }
}

/// Used for preferences and rendering tests only. The lock display uses
/// separate compact panels, with no imitation of system login controls.
struct IslandLockExample: View {
  let material: IslandLockMaterial
  var bright = false
  var stationary = true
  var feed: IslandLockTrackFeed?
  var items: [IslandLockSummary.Item]?
  private static let track = IslandLockTrack.demo()

  var body: some View {
    ZStack {
      LinearGradient(
        colors: bright
          ? [Color(red: 0.71, green: 0.88, blue: 0.93), Color(red: 1, green: 0.81, blue: 0.69)]
          : [Color(red: 0.12, green: 0.12, blue: 0.31), Color(red: 0.39, green: 0.23, blue: 0.54)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
      // Draw inside the preview bounds so decorative shapes extending past
      // the crop cannot expand the accessibility frame over nearby switches.
      Canvas { ctx, size in
        let w = size.width
        let h = size.height
        let lower = CGRect(x: -0.39 * w, y: h * 0.44, width: w * 1.18, height: h * 1.32)
        let high = CGRect(x: w * 0.58, y: -w * 0.48, width: w * 0.8, height: w * 0.8)
        ctx.fill(
          Path(ellipseIn: lower),
          with: .linearGradient(
            Gradient(
              colors: bright
                ? [.white.opacity(0.92), .white.opacity(0.16)]
                : [.indigo.opacity(0.95), .purple.opacity(0.18)]),
            startPoint: CGPoint(x: 0, y: lower.minY), endPoint: CGPoint(x: w * 0.4, y: lower.maxY)))
        ctx.fill(
          Path(ellipseIn: high),
          with: .linearGradient(
            Gradient(
              colors: bright
                ? [.cyan.opacity(0.34), .white.opacity(0.05)]
                : [.pink.opacity(0.5), .orange.opacity(0.15)]),
            startPoint: CGPoint(x: high.minX, y: high.midY),
            endPoint: CGPoint(x: high.maxX, y: high.maxY)))
      }
      .accessibilityHidden(true)
      VStack(spacing: feed == nil ? 12 : 4) {
        IslandLockStatusRow(
          items: items ?? [
            .init(symbol: "battery.100percent", text: "86%"),
            .init(symbol: "moon.fill", text: "专注"),
            .init(symbol: "cloud.sun", text: "21°"),
            .init(symbol: "headphones", text: "耳机"),
          ])
        if let feed {
          IslandLockInteractiveCard(
            feed: feed, material: material,
            layout: .init(size: .init(width: 376, height: 222), volume: true)
          )
          .accessibilityIdentifier("island.lock.sample.music")
        } else {
          IslandLockMusicCard(
            track: Self.track, material: material,
            sampleTime: stationary ? Self.track.sampledAt : nil)
        }
      }.padding(.horizontal, 14)
    }
    .environment(\.lockBackdrop, .init(luminance: bright ? 0.92 : 0.04))
    .frame(height: feed == nil ? 215 : 300)
    .clipShape(.rect(cornerRadius: 16))
    .allowsHitTesting(feed != nil)
    .accessibilityElement(children: feed == nil ? .ignore : .contain)
    .accessibilityIdentifier("island.lock.example")
  }
}
