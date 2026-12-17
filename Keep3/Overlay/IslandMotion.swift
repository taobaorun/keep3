import AppKit
import SwiftUI

extension TopSurfacePanelContent {
  var hasPreview: Bool {
    switch self {
    case .media(let payload): payload.trackPeek != nil
    case .notice(let notice): notice.isCalendar
    default: false
    }
  }
}

extension TopSurfacePresentationStyle {
  var isAttached: Bool {
    if case .notchAttached = self { return true }
    return false
  }
}

extension EnvironmentValues {
  @Entry var hostedInIsland = false
}

/// Preferences and standalone previews have no parent window to draw the island.
private struct StandaloneOutline: ViewModifier {
  let shape: TopSurfaceShape
  let opacity: Double
  @Environment(\.hostedInIsland) private var hosted

  @ViewBuilder
  func body(content: Content) -> some View {
    if hosted {
      content
    } else {
      content.background(Color.black.opacity(opacity)).clipShape(shape)
    }
  }
}

extension View {
  func standaloneIsland(_ shape: TopSurfaceShape, opacity: Double = 1) -> some View {
    modifier(StandaloneOutline(shape: shape, opacity: opacity))
  }
}

/// The shape owns its dimensions. A view changing identity may fade out but
/// never takes the island background, its clipping path or its anchor with it.
struct IslandOutline: Shape {
  private(set) var shape: TopSurfaceShape
  private(set) var box: CGRect

  init(
    layout: SurfaceLayout, content: TopSurfacePanelContent, fixedWidth: Bool = false
  ) {
    let expanded = content.level == .expanded
    shape = TopSurfaceShape(
      presentationStyle: layout.presentationStyle, isExpanded: expanded,
      isQuickPeek: content.hasPreview)
    if fixedWidth && layout.presentationStyle.isAttached {
      shape.animatableData.first = TopSurfaceShape.compactShoulder
    }
    let frame = layout.surfaceFrameInPanel
    let extra = expanded && !fixedWidth ? shape.shoulder : 0
    box = CGRect(
      x: frame.minX - extra, y: layout.panelFrame.height - frame.maxY,
      width: frame.width + 2 * extra, height: frame.height)
  }

  typealias Pair = AnimatablePair<CGFloat, CGFloat>
  var animatableData: AnimatablePair<AnimatablePair<Pair, Pair>, Pair> {
    get {
      .init(
        .init(.init(box.origin.x, box.origin.y), .init(box.width, box.height)), shape.animatableData
      )
    }
    set {
      let frame = newValue.first
      box = CGRect(
        x: frame.first.first, y: frame.first.second,
        width: frame.second.first, height: frame.second.second)
      shape.animatableData = newValue.second
    }
  }

  func path(in rect: CGRect) -> Path {
    shape.path(in: box.offsetBy(dx: rect.minX, dy: rect.minY))
  }
}

private struct IslandTranslation: ViewModifier {
  let blur: CGFloat
  let offset: CGFloat
  let opacity: Double
  func body(content: Content) -> some View {
    content.offset(y: offset).blur(radius: blur).opacity(opacity)
  }
}

extension AnyTransition {
  static var islandSwap: Self {
    let idle = IslandTranslation(blur: 0, offset: 0, opacity: 1)
    let enter = IslandTranslation(blur: 4, offset: 7, opacity: 0)
    let leave = IslandTranslation(blur: 3, offset: -6, opacity: 0)
    return .asymmetric(
      insertion: .modifier(active: enter, identity: idle)
        .animation(.easeOut(duration: 0.16).delay(0.045)),
      removal: .modifier(active: leave, identity: idle)
        .animation(.easeOut(duration: 0.105)))
  }
}

@MainActor
final class IslandSnapshotStore {
  struct Key: Equatable {
    enum Region { case calendar, controls }
    let region: Region
    let revision: UInt64
    let signature: Int
    let size: CGSize
    let scale: CGFloat
  }
  private struct Entry {
    let key: Key
    let image: CGImage
    var cost: Int { image.bytesPerRow * image.height }
  }
  private var entries: [Entry] = []
  private(set) var cost = 0
  var count: Int { entries.count }
  static let maxCost = 16 * 1024 * 1024
  static let maxCount = 8

  func lookup(_ key: Key) -> CGImage? { entries.last(where: { $0.key == key })?.image }

  func insert(_ image: CGImage, for key: Key) {
    let entry = Entry(key: key, image: image)
    guard entry.cost <= Self.maxCost, lookup(key) == nil else { return }
    entries.append(entry)
    cost += entry.cost
    while cost > Self.maxCost || entries.count > Self.maxCount {
      cost -= entries.removeFirst().cost
    }
  }

  func clear() {
    entries.removeAll()
    cost = 0
  }
}

extension EnvironmentValues {
  @Entry var islandSnapshots: IslandSnapshotStore? = nil
}

/// Only the static controls or calendar body can be frozen. Transport time, live
/// audio and the main hit targets remain separate from the cached bitmap.
private struct FrozenIslandRegion: ViewModifier {
  let region: IslandSnapshotStore.Key.Region
  let size: CGSize
  let revision: UInt64
  let signature: Int
  @Environment(\.islandSnapshots) private var cache
  @Environment(\.islandTransitionInFlight) private var moving
  @Environment(\.isTopSurfaceKeyboardNavigationActive) private var keyboard
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.displayScale) private var scale
  @Environment(\.islandOptions) private var render

  func body(content: Content) -> some View {
    let key = IslandSnapshotStore.Key(
      region: region, revision: revision,
      signature: signature, size: size, scale: scale)
    let enabled = !keyboard && !reduced && !NSWorkspace.shared.isVoiceOverEnabled
    Group {
      if moving && enabled, let image = cache?.lookup(key) {
        Image(decorative: image, scale: scale)
          .resizable().frame(width: size.width, height: size.height)
          .allowsHitTesting(false)
      } else {
        content
      }
    }
    .task(id: enabled && !moving ? key : nil) {
      guard enabled, !moving, let cache, cache.lookup(key) == nil,
        size.width > 0, size.height > 0, size.width * size.height * scale * scale < 4_194_304
      else { return }
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      guard !Task.isCancelled else { return }
      let renderer = ImageRenderer(
        content:
          content
          .environment(\.islandOptions, render)
          .environment(\.displayScale, scale)
          .environment(\.colorScheme, .dark)
          .foregroundStyle(.white)
          .frame(width: size.width, height: size.height))
      renderer.proposedSize = ProposedViewSize(size)
      renderer.scale = scale
      if let image = renderer.cgImage { cache.insert(image, for: key) }
    }
  }
}

extension View {
  func freezeOnIslandTransition(
    _ region: IslandSnapshotStore.Key.Region, size: CGSize, revision: UInt64, signature: Int
  ) -> some View {
    modifier(
      FrozenIslandRegion(region: region, size: size, revision: revision, signature: signature))
  }
}

/// Feather the backdrop just below the island. The edges fade to zero
/// inside the hosting window, so no second rounded rectangle is visible.
struct IslandDiffusion: NSViewRepresentable {
  final class Material: NSVisualEffectView {
    private let fade = CAGradientLayer()

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      blendingMode = .behindWindow
      material = .underWindowBackground
      state = .active
      wantsLayer = true
      fade.type = .radial
      fade.startPoint = CGPoint(x: 0.5, y: 0.5)
      fade.endPoint = CGPoint(x: 1, y: 1)
      fade.colors = [0.33, 0.12, 0].map { CGColor(gray: 0, alpha: $0) }
      fade.locations = [0, 0.52, 1]
      layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fade.frame = bounds
      CATransaction.commit()
    }
  }

  func makeNSView(context: Context) -> Material { Material(frame: .zero) }
  func updateNSView(_ nsView: Material, context: Context) {}
}
