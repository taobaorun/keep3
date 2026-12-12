import SwiftUI

// Keep artwork attached to an item through reorders without changing the saved document.
struct CardScenes {
  private var assignments: [UUID: CardScene] = [:]

  mutating func update(_ ids: [UUID]) {
    assignments = assignments.filter { ids.contains($0.key) }
    for id in ids where assignments[id] == nil {
      assignments[id] = available.first
    }
  }

  var available: [CardScene] {
    CardScene.allCases.filter { !assignments.values.contains($0) }
  }

  subscript(_ id: UUID) -> CardScene {
    assignments[id] ?? available.first ?? .coast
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
  static let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
  let scene: CardScene
  let expanded: Bool
  var firstEntry = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let shape = Self.shape
    let dark = scheme == .dark
    shape.fill(scene.color(dark: dark, accent: false))
      .overlay {
        if contrast == .standard && !reduceTransparency {
          GeometryReader { proxy in
            let width = proxy.size.width * (firstEntry ? 0.55 : expanded ? 0.44 : 0.4)
            Image(scene.rawValue)
              .resizable()
              .scaledToFill()
              .frame(width: width, height: proxy.size.height)
              .clipped()
              .opacity(expanded ? 1 : 0.76)
              .mask(
                LinearGradient(
                  stops: [
                    .init(color: .clear, location: expanded ? 0.10 : 0),
                    .init(color: .black, location: expanded ? 0.79 : 0.73),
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
        shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.05))
      }
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}

/// Cast the shadow from the card silhouette so the editor and its text stay sharp.
struct CardLift: ViewModifier, @preconcurrency Animatable {
  var progress: Double
  let expanded: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.displayScale) private var displayScale

  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let lift = progress.clamped(to: 0...1)
    let dark = scheme == .dark
    let shape = CardArtwork.shape
    let pixel = 1 / displayScale
    content
      .background {
        if lift > 0 {
          shape.inset(by: pixel).fill(.black)
            .shadow(color: .black.opacity((dark ? 0.28 : 0.11) * lift), radius: 3, y: 2 * lift)
            .shadow(
              color: .black.opacity((dark ? 0.42 : 0.16) * lift),
              radius: 4 + 10 * lift, y: 8 * lift
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .overlay {
        if lift > 0 {
          shape.strokeBorder(
            LinearGradient(
              colors: [.white.opacity(dark ? 0.26 : 0.86), .clear, .black.opacity(0.11)],
              startPoint: .top, endPoint: .bottom
            ), lineWidth: pixel
          )
          .opacity(lift)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
      .scaleEffect(reduceMotion ? 1 : 1 + 0.012 * lift)
      // Stay above the neighbouring cards until the return animation has landed.
      .zIndex(lift > 0 ? 3 : expanded ? 2 : 1)
  }
}

struct CardPrimaryButtonStyle: ButtonStyle {
  let accent: Color
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isEnabled) private var enabled
  @Environment(\.reduceCardMotion) private var reduceMotion
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    let ink: Color = scheme == .dark ? .black : .white
    return configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(enabled ? ink : .primary.opacity(0.62))
      .padding(.horizontal, 15)
      .frame(height: 36)
      .background {
        shape.fill(enabled ? accent : .primary.opacity(0.05))
        if enabled && hovering { shape.fill(.white.opacity(0.08)) }
        shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.09))
      }
      .contentShape(shape)
      .opacity(configuration.isPressed ? 0.8 : 1)
      .scaleEffect(!reduceMotion && configuration.isPressed ? 0.97 : 1)
      .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
      .animation(.easeOut(duration: 0.12), value: hovering)
      .onHover { hovering = $0 }
  }
}

struct EditorIconStyle: ButtonStyle {
  var onArtwork = false
  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: onArtwork ? 13 : 16, weight: .medium))
      .frame(width: 32, height: 32)
      .contentShape(Circle())
      .background {
        if onArtwork && (reduceTransparency || contrast == .increased) {
          Circle().fill(Color(nsColor: .controlBackgroundColor))
        } else if onArtwork {
          Circle().fill(.regularMaterial)
        }
        Circle().fill(.primary.opacity(enabled && hovering ? 0.09 : 0))
      }
      .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.7 : 1)
      .scaleEffect(!reduceMotion && configuration.isPressed ? 0.96 : 1)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
      .animation(.easeOut(duration: 0.12), value: hovering)
      .onHover { hovering = $0 }
  }
}

/// The pocket stays in the vacated slot while the card follows the pointer.
struct ArchivePocket: View {
  let pull: CardPull
  let scene: CardScene
  @Environment(\.colorScheme) private var scheme
  @Environment(\.reduceCardMotion) private var reduceMotion

  var body: some View {
    let accent = scene.color(dark: scheme == .dark, accent: true)
    let progress = pull.progress
    let instruction = Text(pull.ready ? "松开归档" : "继续抽出")
      .font(.callout.weight(.semibold))
      .foregroundStyle(accent)
      .opacity(Double(((abs(pull.offset) - 110) / 20).clamped(to: 0...1)))
    HStack(spacing: 9) {
      if pull.offset < 0 { instruction }
      ZStack {
        Circle().strokeBorder(accent.opacity(0.2), lineWidth: 1.5)
        Circle().trim(from: 0, to: progress)
          .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .rotationEffect(.degrees(-90))
        if pull.ready { Circle().fill(accent) }
        Image(systemName: pull.ready ? "archivebox.fill" : "archivebox")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(pull.ready ? (scheme == .dark ? Color.black : .white) : accent)
      }
      .frame(width: 34, height: 34)
      .scaleEffect(!reduceMotion && pull.ready ? 1.08 : 1)
      if pull.offset >= 0 { instruction }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: pull.ready)
    .padding(.horizontal, 18)
    .frame(
      maxWidth: .infinity, maxHeight: .infinity,
      alignment: pull.offset < 0 ? .trailing : .leading
    )
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(pull.ready ? "松开归档" : "继续抽出")
    .accessibilityIdentifier("editor.archivePocket")
  }
}
