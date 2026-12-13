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
  @Environment(\.colorScheme) private var scheme
  let model: AppModel
  @ObservedObject var preferences: AppPreferences
  let onHistory: () -> Void
  let onSettings: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .frame(width: 21, height: 21)
          .accessibilityLabel("Keep3")
          .accessibilityIdentifier("editor.brandLogo")
        Text("Keep3")
          .font(.system(size: 14, weight: .semibold))
          .accessibilityIdentifier("editor.brandName")
      }
      .frame(maxWidth: .infinity)
      .overlay(alignment: .leading) {
        if preferences.offersGestureTour {
          HStack(spacing: 4) {
            Button("试试手势", systemImage: "hand.tap") {
              preferences.offersGestureTour = false
              preferences.showsGestureTour = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("editor.tryGestures")
            Button("关闭引导", systemImage: "xmark") { preferences.offersGestureTour = false }
              .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
          }
        }
      }
      .overlay(alignment: .trailing) {
        HStack(spacing: 2) {
          Button("历史记录", systemImage: "clock.arrow.circlepath", action: onHistory)
            .accessibilityIdentifier("editor.history")
            .help("历史记录与导出")
          Button("设置", systemImage: "gearshape", action: onSettings)
            .accessibilityIdentifier("editor.settings")
            .help("设置  ⌘,")
        }
        .font(.body)
        .labelStyle(.iconOnly)
        .buttonStyle(EditorIconStyle())
      }
      .padding(.horizontal, 21)
      .frame(height: 58)
      EditorView(model: model, preferences: preferences)
    }
    .environment(\.reduceCardMotion, systemReduceMotion || !preferences.isCardMotionEnabled)
    .background(
      scheme == .dark
        ? Color(red: 0.14, green: 0.14, blue: 0.16)
        : Color(red: 0.98, green: 0.977, blue: 0.972)
    )
    .frame(minWidth: 720, minHeight: 520)
    .ignoresSafeArea()
    .sheet(isPresented: $preferences.showsGestureTour) { IslandWelcome(preferences: preferences) }
    .tint(Color("AccentColor"))
  }
}
