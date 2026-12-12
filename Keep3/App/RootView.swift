import SwiftUI

enum InteractionMotion {
  static let pressInDuration: TimeInterval = 0.1
  static let pressOutDuration: TimeInterval = 0.16
  static let transientEntranceDuration: TimeInterval = 0.18
  static let transientExitDuration: TimeInterval = 0.12
  static let stateChangeDuration: TimeInterval = 0.16
  static let reducedMotionDuration: TimeInterval = 0.12

  static func strongEaseOut(duration: TimeInterval) -> Animation {
    .timingCurve(0.23, 1, 0.32, 1, duration: duration)
  }
}

extension EnvironmentValues {
  @Entry var reduceCardMotion = false
}

struct RootView: View {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  let model: AppModel
  @ObservedObject var preferences: AppPreferences
  let onHistory: () -> Void
  let onSettings: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .frame(width: 25, height: 25)
          .accessibilityLabel("Keep3")
          .accessibilityIdentifier("editor.brandLogo")
        Text("Keep3")
          .font(.system(size: 16, weight: .semibold))
          .accessibilityIdentifier("editor.brandName")
      }
      .frame(maxWidth: .infinity)
      .overlay(alignment: .trailing) {
        HStack(spacing: 8) {
          Button("历史记录", systemImage: "clock.arrow.circlepath", action: onHistory)
            .accessibilityIdentifier("editor.history")
            .help("历史记录与导出")
          Button("设置", systemImage: "gearshape", action: onSettings)
            .accessibilityIdentifier("editor.settings")
            .help("设置  ⌘,")
        }
        .font(.body)
        .labelStyle(.iconOnly)
        .buttonStyle(EditorButtonStyle(iconOnly: true))
      }
      .padding(.horizontal, 21)
      .frame(height: 58)
      EditorView(model: model)
    }
    .environment(\.reduceCardMotion, systemReduceMotion || !preferences.isCardMotionEnabled)
    .modifier(EditorCanvas())
    .frame(minWidth: 720, minHeight: 520)
    .ignoresSafeArea()
    .tint(Color("AccentColor"))
  }
}
