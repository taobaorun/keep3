import SwiftUI

/// Render the actual display layout, scaled down only when the settings pane is narrower.
struct SurfacePreviewFrame<Content: View>: View {
  let display: DisplayDescriptor?
  let metrics: SurfaceMetrics
  var level: SurfaceLevel = .compact
  @ViewBuilder let content: (TopSurfacePresentationStyle, CGSize) -> Content

  var body: some View {
    let layout = display.map {
      DisplayGeometry(descriptor: $0, metrics: metrics).layout(level: level)
    }
    let size = layout?.surfaceFrameInPanel.size ?? metrics.compactSize
    let attached = layout?.obstructionSize != nil
    GeometryReader { proxy in
      content(layout?.presentationStyle ?? .floatingCapsule, size)
        .frame(width: size.width, height: size.height)
        .scaleEffect(min(1, proxy.size.width / max(1, size.width)), anchor: .top)
        .frame(
          width: proxy.size.width, height: proxy.size.height, alignment: attached ? .top : .center)
    }
    .frame(height: attached ? 74 : 84)
    .background {
      LinearGradient(
        colors: [.indigo.opacity(0.14), .secondary.opacity(0.09), .orange.opacity(0.13)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    }
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
  }
}

struct SurfacePreview: View {
  @ObservedObject var preferences: AppPreferences
  let display: DisplayDescriptor?
  @State private var sampleIndex = 0

  private static let samples = [
    sample(id: "8E7A5871-E676-43DC-B5E0-1B26258F09CE", title: "发出春季新品提案"),
    sample(id: "249381EC-5754-48D7-86D8-2FE377B1847A", title: "确认封面纸样"),
  ]

  var body: some View {
    let item = Self.samples[sampleIndex]
    let level: SurfaceLevel = preferences.showsFocusTitle ? .compact : .hardware
    let content = TopSurfaceContent(
      item: item,
      position: sampleIndex + 1,
      itemCount: Self.samples.count,
      isCurrentFocus: sampleIndex == 0,
      isExpanded: false,
      level: level,
      scene: sampleIndex == 0 ? .coast : .summit,
      appearance: SurfaceAppearance(
        backgroundOpacity: preferences.backgroundOpacity,
        itemSwitchEffect: preferences.itemSwitchEffect
      )
    )
    SurfacePreviewFrame(
      display: display, metrics: preferences.focusMetrics(on: display), level: level
    ) {
      style, size in
      TopSurfaceView(
        content: content,
        presentationStyle: style,
        surfaceSize: size,
        onActivateSurface: {},
        onRequestKeyboardNavigation: {},
        onSurfaceNavigation: { _ in },
        onNavigate: { _ in },
        onOpenItem: {},
        onOpenKeep3: {}
      )
    }
    .accessibilityLabel(preferences.showsFocusTitle ? "顶部重点预览，\(item.title)" : "顶部重点标题已隐藏")
    .accessibilityIdentifier("settings.surfacePreview")
    .onChange(of: preferences.itemSwitchEffect) {
      sampleIndex = (sampleIndex + 1) % Self.samples.count
    }
  }

  private static func sample(id: String, title: String) -> FocusItem {
    guard let id = UUID(uuidString: id), let item = try? FocusItem(id: id, title: title) else {
      preconditionFailure("Invalid focus preview")
    }
    return item
  }
}
