import SwiftUI

extension EnvironmentValues {
  @Entry fileprivate var editorCanvasSize: CGSize = .zero
}

struct EditorCanvas: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    GeometryReader { proxy in
      content
        .environment(\.editorCanvasSize, proxy.size)
        .background {
          if !reduceTransparency && contrast == .standard {
            Rectangle().fill(
              ShaderLibrary.editorBackdrop(
                .float2(proxy.size), .float(scheme == .dark ? 1 : 0)
              )
            )
          }
        }
        .coordinateSpace(name: "editor.canvas")
    }
  }
}

struct EditorGlass: View {
  enum Kind {
    case control, accent
  }

  var kind: Kind = .control
  var radius: CGFloat = 16

  @Environment(\.editorCanvasSize) private var canvasSize
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var tint: Color {
    switch kind {
    case .control:
      scheme == .dark ? .white.opacity(0.10) : .white.opacity(0.36)
    case .accent:
      Color("AccentColor").opacity(0.96)
    }
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
    if reduceTransparency || contrast == .increased || canvasSize == .zero {
      shape
        .fill(kind == .accent ? Color("AccentColor") : Color(nsColor: .textBackgroundColor))
        .overlay(shape.strokeBorder(.primary.opacity(0.5)))
    } else {
      GeometryReader { proxy in
        let frame = proxy.frame(in: .named("editor.canvas"))
        shape.fill(
          ShaderLibrary.editorLens(
            .float2(proxy.size), .float2(frame.origin), .float2(canvasSize),
            .float(min(radius, min(proxy.size.width, proxy.size.height) / 2)),
            .float(scheme == .dark ? 1 : 0), .color(tint)
          )
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.10), radius: 3, y: 2)
      }
    }
  }
}

struct EditorButtonStyle: ButtonStyle {
  var accent = false
  var iconOnly = false

  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  @State private var pointer: CGPoint?

  func makeBody(configuration: Configuration) -> some View {
    let pressed = configuration.isPressed
    let hovered = pointer != nil && isEnabled
    configuration.label
      .font(.callout.weight(.medium))
      .foregroundStyle(accent && isEnabled ? Color.white : .primary)
      .padding(.horizontal, iconOnly ? 0 : 13)
      .frame(minWidth: 32, minHeight: 32)
      .contentShape(Capsule())
      .background {
        EditorGlass(kind: accent ? .accent : .control)
          .opacity(accent && !isEnabled ? 0 : 1)
          .scaleEffect(accent && !isEnabled && !reduceMotion ? 0.55 : 1)
          .overlay {
            if hovered && reduceMotion {
              Capsule().fill(.white.opacity(0.10))
            } else if let pointer, isEnabled {
              Circle()
                .fill(
                  RadialGradient(
                    colors: [.white.opacity(accent ? 0.1 : 0.24), .clear],
                    center: .center, startRadius: 0, endRadius: 38
                  )
                )
                .frame(width: 76, height: 76)
                .position(pointer)
                .clipShape(Capsule())
            }
          }
          .allowsHitTesting(false)
      }
      .opacity(!isEnabled ? 0.48 : pressed ? 0.8 : 1)
      .scaleEffect(reduceMotion || !isEnabled ? 1 : pressed ? 0.96 : hovered ? 1.035 : 1)
      .animation(
        reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.16),
        value: hovered
      )
      .animation(
        reduceMotion ? nil : .spring(duration: pressed ? 0.1 : 0.28, bounce: 0.18),
        value: pressed
      )
      .onContinuousHover { phase in
        switch phase {
        case .active(let point):
          pointer = reduceMotion ? .zero : point
        case .ended:
          pointer = nil
        }
      }
  }
}

enum CardScene: String, CaseIterable {
  case coast = "CardCoast"
  case summit = "CardSummit"
  case forest = "CardForest"

  func color(dark: Bool, accent: Bool) -> Color {
    let hex: Int
    switch self {
    case .coast: hex = accent ? (dark ? 0xffb994 : 0x9b4425) : (dark ? 0x3d2b2b : 0xfff3e5)
    case .summit: hex = accent ? (dark ? 0xbcbbff : 0x555897) : (dark ? 0x282844 : 0xeeeefe)
    case .forest: hex = accent ? (dark ? 0x9edfc7 : 0x28685c) : (dark ? 0x1b3438 : 0xe9f6ef)
    }
    return Color(
      red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
}

struct CardNumber: View {
  let position: Int
  let scene: CardScene
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(String(format: "%02d", position))
      .font(.custom("Georgia-Italic", size: 25))
      .foregroundStyle(scene.color(dark: scheme == .dark, accent: true))
      .frame(width: 40)
  }
}

struct CardArtwork: View {
  let scene: CardScene
  let expanded: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
    let dark = scheme == .dark
    shape.fill(scene.color(dark: dark, accent: false))
      .overlay {
        if contrast == .standard && !reduceTransparency {
          GeometryReader { proxy in
            let width = proxy.size.width * (expanded ? 0.45 : 0.39)
            Image(scene.rawValue)
              .resizable()
              .scaledToFill()
              .frame(width: width, height: proxy.size.height)
              .clipped()
              .mask(
                LinearGradient(
                  stops: [
                    .init(color: .clear, location: expanded ? 0.22 : 0),
                    .init(color: .black, location: expanded ? 0.82 : 0.72),
                  ],
                  startPoint: .leading, endPoint: .trailing
                )
              )
              .frame(width: proxy.size.width, alignment: .trailing)
          }
          .clipShape(shape)
        }
      }
      .overlay {
        shape.strokeBorder(
          LinearGradient(
            colors: [
              .white.opacity(dark ? 0.35 : 0.95), .white.opacity(0.12), .white.opacity(0.52),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing
          ), lineWidth: 1.2)
        if contrast == .increased { shape.strokeBorder(.primary.opacity(0.7)) }
      }
      .shadow(color: .black.opacity(dark ? 0.18 : 0.09), radius: expanded ? 8 : 5, y: 4)
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}

struct CardActionStyle: ButtonStyle {
  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 9)
      .frame(minWidth: 31, minHeight: 31)
      .background(.regularMaterial, in: Capsule())
      .overlay(Capsule().strokeBorder(.white.opacity(0.5)))
      .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.74 : 1)
      .scaleEffect(
        reduceMotion || !enabled ? 1 : configuration.isPressed ? 0.96 : hovered ? 1.05 : 1
      )
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
      .animation(.easeOut(duration: 0.15), value: hovered)
      .onHover { hovered = $0 }
  }
}
