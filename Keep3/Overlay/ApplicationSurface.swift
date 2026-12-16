import AppKit
import SwiftUI

enum MenuBarGeometry {
  /// Compact activities use their own metrics, including asymmetric media transitions.
  static func aligned(
    _ layout: SurfaceLayout, level: SurfaceLevel, display: DisplayDescriptor, focus: SurfaceMetrics
  ) -> SurfaceLayout {
    guard level == .expanded else { return layout }
    let reference = DisplayGeometry(descriptor: display, metrics: focus).compactFrame
    let media = DisplayGeometry(descriptor: display, metrics: .media).compactFrame
    let width = min(display.frame.width, max(300, reference.width, media.width))
    let height = layout.surfaceFrameInPanel.height
    let aligned = CGRect(
      x: reference.midX - width / 2, y: reference.maxY - height, width: width, height: height)
    return layout.withEnvelope(layout.panelFrame.union(aligned), active: aligned)
  }
}

struct ApplicationGridLayout {
  let width: CGFloat
  let count: Int

  var columns: Int { min(7, max(1, Int((width - 42) / 52))) }
  var capacity: Int { columns * 2 }
  var pages: Int { max(1, (count + capacity - 1) / capacity) }
  var cellWidth: CGFloat { min(58, max(1, (width - 42) / CGFloat(columns))) }

  func clamped(_ page: Int) -> Int { min(pages - 1, max(0, page)) }
  func rows(page: Int) -> [Range<Int>] {
    let start = clamped(page) * capacity
    let size = min(capacity, count - start)
    guard size > 0 else { return [] }
    guard size > columns else { return [start..<(start + size)] }
    let split = start + (size + 1) / 2
    return [start..<split, split..<(start + size)]
  }

  static func height(camera: CGFloat) -> CGFloat { camera + 140 }
}

struct ApplicationSurface: View {
  @ObservedObject var store: MenuBarStore
  let size: CGSize
  let camera: CGFloat
  let open: (MenuBarIcon) -> Void
  @State private var hovered: CGWindowID?
  @State private var distance: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  private var grid: ApplicationGridLayout {
    .init(width: size.width, count: store.icons.count)
  }

  private var caption: String? {
    if let hovered, let icon = store.icons.first(where: { $0.id == hovered }) { return icon.label }
    return nil
  }

  var body: some View {
    let icons = store.icons
    let page = grid.clamped(store.applicationPage)
    VStack(spacing: 0) {
      if icons.isEmpty {
        Text(store.mode == .unavailable ? "图标已保留在菜单栏" : "在设置的「菜单栏收纳」中选择应用").font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 1) {
          ForEach(grid.rows(page: page), id: \.lowerBound) { range in
            HStack(spacing: 0) {
              ForEach(icons[range]) { icon in
                tile(icon)
              }
            }
          }
        }
        .id(page)
        .transition(reducedMotion ? .identity : .opacity)
        .offset(x: reducedMotion ? 0 : min(18, max(-18, distance * 0.22)))
        .frame(width: size.width - 18, height: 105)
        .contentShape(Rectangle())
        .simultaneousGesture(
          DragGesture(minimumDistance: 6)
            .onChanged { value in distance = value.translation.width }
            .onEnded { value in
              let delta = value.translation
              if abs(delta.width) >= 24 && abs(delta.width) > abs(delta.height) {
                store.pageApplications(delta.width < 0 ? .next : .previous, width: size.width)
              }
              withAnimation(reducedMotion ? nil : .easeOut(duration: 0.14)) { distance = 0 }
            }
        )
        .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: page)
        .onChange(of: page) { hovered = nil }
        ZStack {
          if let caption {
            Text(caption).lineLimit(1).truncationMode(.middle).font(
              .system(size: 12, weight: .medium))
          } else if grid.pages > 1 {
            HStack(spacing: 6) {
              ForEach(0..<grid.pages, id: \.self) { index in
                Circle().fill(.white.opacity(index == page ? 0.9 : 0.3)).frame(width: 5, height: 5)
              }
            }
            .accessibilityLabel("第 \(page + 1) 页，共 \(grid.pages) 页")
          }
        }
        .frame(width: size.width - 54, height: 20)
        .foregroundStyle(.white.opacity(0.8))
      }
    }
    .padding(.top, camera + 3)
    .padding(.bottom, 12)
    .frame(width: size.width, height: size.height)
    .environment(\.colorScheme, .dark)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("应用")
    .accessibilityIdentifier("island.applications")
    .task { store.refreshSettings() }
    .onChange(of: grid.pages) {
      store.clampApplicationPage(width: size.width)
    }
  }

  private func tile(_ icon: MenuBarIcon) -> some View {
    let active = hovered == icon.id
    return Group {
      if let symbol = icon.systemSymbol {
        Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
          .foregroundStyle(.white).frame(width: 36, height: 36)
          .background(
            Color.blue.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      } else if let image = icon.fallback {
        Image(nsImage: image).resizable().scaledToFit().frame(width: 40, height: 40)
      } else {
        Image(systemName: "app.dashed").font(.title).foregroundStyle(.secondary)
      }
    }
    .scaleEffect(active && !reducedMotion ? 1.08 : 1.0)
    .frame(width: grid.cellWidth, height: 51)
    .contentShape(Rectangle())
    .animation(reducedMotion ? nil : .easeOut(duration: 0.12), value: active)
    .onHover { inside in
      if inside { hovered = icon.id } else if active { hovered = nil }
    }
    .onTapGesture {
      guard !NSEvent.modifierFlags.contains(.control), abs(distance) < 6 else { return }
      open(icon)
    }
    .accessibilityLabel(icon.label)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { open(icon) }
  }
}
