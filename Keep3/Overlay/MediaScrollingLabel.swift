import SwiftUI

struct MediaLabelScrollPlan: Equatable {
  let distance: CGFloat
  fileprivate let pause: TimeInterval = 1.4
  fileprivate var travel: TimeInterval { max(1.2, Double(distance) / 26) }

  init(textWidth: CGFloat, availableWidth: CGFloat, enabled: Bool, reduceMotion: Bool) {
    guard enabled, !reduceMotion, textWidth.isFinite, availableWidth.isFinite,
      availableWidth > 0, textWidth > availableWidth + 1
    else {
      distance = 0
      return
    }
    distance = textWidth - availableWidth
  }

  func offset(at elapsed: TimeInterval) -> CGFloat {
    guard distance > 0, elapsed.isFinite, elapsed > 0 else { return 0 }
    let half = pause + travel
    let time = elapsed.truncatingRemainder(dividingBy: 2 * half)
    let fraction = min(1, max(0, ((time < half ? time : time - half) - pause) / travel))
    return distance * (time < half ? fraction : 1 - fraction)
  }
}

/// Measure the rendered glyphs with the inherited font. A short label has no
/// timeline, and VoiceOver always reads one complete, stationary string.
struct MediaScrollingLabel: View {
  let text: String
  let enabled: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var layoutDirection
  @State private var textWidth: CGFloat = 0
  @State private var availableWidth: CGFloat = 0

  var body: some View {
    let line = Text(verbatim: text).lineLimit(1)
    if enabled && !reduceMotion {
      let plan = MediaLabelScrollPlan(
        textWidth: textWidth, availableWidth: availableWidth, enabled: enabled,
        reduceMotion: reduceMotion)
      line.opacity(plan.distance > 0 ? 0 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          availableWidth = $0
        }
        .overlay(alignment: .leading) {
          line.fixedSize().hidden()
            .onGeometryChange(for: CGFloat.self) {
              $0.size.width
            } action: {
              textWidth = $0
            }
        }
        .overlay(alignment: .leading) {
          if plan.distance > 0 {
            MovingLine(plan: plan, width: availableWidth, rtl: layoutDirection == .rightToLeft) {
              line.fixedSize()
            }
            .id(text)
            .id(plan.distance)
          }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityAddTraits(.isStaticText)
        .help(text)
    } else {
      line.truncationMode(.tail).help(text)
    }
  }

  private struct MovingLine<Content: View>: View {
    let plan: MediaLabelScrollPlan
    let width: CGFloat
    let rtl: Bool
    @ViewBuilder let content: () -> Content
    @State private var atEnd = false
    @State private var leftEdge = 1.0
    @State private var rightEdge = 0.0

    var body: some View {
      content()
        .offset(x: atEnd ? (rtl ? plan.distance : -plan.distance) : 0)
        .frame(width: width, alignment: .leading)
        .mask {
          LinearGradient(
            stops: [
              .init(color: .white.opacity(leftEdge), location: 0),
              .init(color: .white, location: 0.06),
              .init(color: .white, location: 0.94),
              .init(color: .white.opacity(rightEdge), location: 1),
            ],
            startPoint: .leading, endPoint: .trailing)
        }
        .task {
          let edge = min(plan.travel / 2, plan.travel * 7 / plan.distance)
          do {
            while !Task.isCancelled {
              try await Task.sleep(for: .seconds(plan.pause))
              withAnimation(.linear(duration: plan.travel)) { atEnd.toggle() }
              withAnimation(.linear(duration: edge)) {
                if atEnd { leftEdge = 0 } else { rightEdge = 0 }
              }
              try await Task.sleep(for: .seconds(plan.travel - edge))
              withAnimation(.linear(duration: edge)) {
                if atEnd { rightEdge = 1 } else { leftEdge = 1 }
              }
              try await Task.sleep(for: .seconds(edge))
            }
          } catch {}
        }
    }
  }
}
