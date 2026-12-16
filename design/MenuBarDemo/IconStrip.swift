import SwiftUI

struct StripLayout {
  let count: Int
  let step: CGFloat = 36
  let arrowWidth: CGFloat = 33
  let gap: CGFloat = 2
  var content: CGFloat { CGFloat(count) * step }
  var overflows: Bool { content > PreviewGeometry.contentWidth }
  var viewport: CGFloat {
    // Reserve the arrows inside the outline and show part of the next icon.
    overflows ? PreviewGeometry.bodyWidth - 2 * (arrowWidth + gap + 5) : content
  }
  var limit: CGFloat { content - viewport }

  func page(from offset: CGFloat, forward: Bool) -> Int {
    let start = Int((min(limit, max(0, offset)) / step).rounded())
    let pageSize = max(1, Int(viewport / step))
    return max(0, min(count - 1, start + (forward ? pageSize : -pageSize)))
  }
}

struct IconStrip: View {
  let icons: [StatusIcon]
  @Binding var hovered: String?
  let onMove: (StatusIcon) -> Void
  @State private var offset: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  private var layout: StripLayout { StripLayout(count: icons.count) }
  private var previous: Bool { layout.overflows && offset > 0.5 }
  private var next: Bool { layout.overflows && offset < layout.limit - 0.5 }

  var body: some View {
    ScrollViewReader { reader in
      HStack(spacing: layout.gap) {
        if layout.overflows { arrow(forward: false, reader: reader) }
        ScrollView(.horizontal) {
          HStack(spacing: 0) {
            ForEach(icons) { icon in
              Button {
                hovered = nil
                onMove(icon)
              } label: {
                Glyph(icon: icon)
                  .scaleEffect(1.08)
                  .frame(width: layout.step - 2, height: 36)
                  .background(
                    .white.opacity(hovered == icon.id ? 0.17 : 0),
                    in: RoundedRectangle(cornerRadius: 10)
                  )
                  .frame(width: layout.step, height: 40)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel(icon.id + "，留在菜单栏")
              .onHover { inside in
                if inside { hovered = icon.id } else if hovered == icon.id { hovered = nil }
              }
              .id(icon.id)
            }
          }
          .scrollTargetLayout()
          .onGeometryChange(for: CGFloat.self) { proxy in
            -proxy.frame(in: .named("iconViewport")).minX
          } action: { position in
            offset = position
          }
        }
        .coordinateSpace(name: "iconViewport")
        .scrollIndicators(.never, axes: .horizontal)
        .scrollTargetBehavior(.viewAligned)
        .scrollDisabled(!layout.overflows)
        .frame(width: layout.viewport, height: 42)
        .mask {
          HStack(spacing: 0) {
            LinearGradient(
              colors: [previous ? .clear : .white, .white],
              startPoint: .leading, endPoint: .trailing
            ).frame(width: 21)
            Color.white
            LinearGradient(
              colors: [.white, next ? .clear : .white],
              startPoint: .leading, endPoint: .trailing
            ).frame(width: 21)
          }
        }
        if layout.overflows { arrow(forward: true, reader: reader) }
      }
      .onChange(of: icons.map(\.id)) { before, after in
        if let added = after.first(where: { !before.contains($0) }) {
          reader.scrollTo(added, anchor: .center)
        }
      }
    }
  }

  private func arrow(forward: Bool, reader: ScrollViewProxy) -> some View {
    let enabled = forward ? next : previous
    return Button {
      let target = layout.page(from: offset, forward: forward)
      withAnimation(reducedMotion ? nil : .easeOut(duration: 0.25)) {
        reader.scrollTo(icons[target].id, anchor: .leading)
      }
    } label: {
      Image(systemName: forward ? "chevron.right" : "chevron.left")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.22))
        .frame(width: layout.arrowWidth, height: 40)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .accessibilityLabel(forward ? "下一组图标" : "上一组图标")
  }
}
