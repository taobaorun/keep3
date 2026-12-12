import SwiftUI

struct FocusSurfaceSettingsView: View {
  @ObservedObject var preferences: AppPreferences
  let display: DisplayDescriptor?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var widthRange: ClosedRange<CGFloat>? {
    display.flatMap { DisplayGeometry(descriptor: $0).focusWidthRange }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      SurfacePreview(preferences: preferences, display: display)
      Toggle(
        "显示重点标题",
        isOn: Binding(
          get: { preferences.showsFocusTitle }, set: { preferences.setShowsFocusTitle($0) })
      )
      .accessibilityIdentifier("settings.showsFocusTitle")

      if !preferences.showsFocusTitle {
        Text("悬停在屏幕顶部可预览。")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      GroupBox {
        VStack(alignment: .leading, spacing: 12) {
          if let widths = widthRange {
            notchedWidthPicker(widths)
          } else {
            floatingControls
          }

          Divider()
          Picker(
            "重点切换",
            selection: Binding(
              get: { preferences.itemSwitchEffect }, set: { preferences.setItemSwitchEffect($0) })
          ) {
            Text("即时").tag(FocusItemSwitchEffect.instant)
            Text("卡片折叠").tag(FocusItemSwitchEffect.cardFlip)
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("settings.itemSwitchEffect")
          if reduceMotion && preferences.itemSwitchEffect == .cardFlip {
            Text("已开启“减少动态效果”，改用淡入淡出。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .disabled(!preferences.showsFocusTitle)
    }
  }

  @ViewBuilder
  private func notchedWidthPicker(_ range: ClosedRange<CGFloat>) -> some View {
    if range.upperBound - range.lowerBound >= 2 {
      Picker(
        "显示宽度",
        selection: Binding(
          get: { preferences.notchedWidth }, set: { preferences.setNotchedWidth($0) })
      ) {
        ForEach(NotchedWidth.allCases, id: \.self) { width in
          Text("\(width.label) · \(Int(width.width(in: range))) pt").tag(width)
        }
      }
      .accessibilityIdentifier("settings.notchedWidth")
    } else {
      Text("显示宽度　\(Int(range.lowerBound)) pt").monospacedDigit()
    }
  }

  private var floatingControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("悬浮宽度　\(Int(preferences.capsuleWidth)) pt").monospacedDigit()
      Slider(
        value: Binding(get: { preferences.capsuleWidth }, set: { preferences.setCapsuleWidth($0) }),
        in: AppPreferences.capsuleWidthRange, step: 10
      )
      .accessibilityLabel("悬浮宽度")
      .accessibilityValue("\(Int(preferences.capsuleWidth)) pt")
      .accessibilityIdentifier("settings.capsuleWidth")
      Text("背景不透明度　\(Int(preferences.backgroundOpacity * 100))%").monospacedDigit()
      Slider(
        value: Binding(
          get: { preferences.backgroundOpacity }, set: { preferences.setBackgroundOpacity($0) }),
        in: AppPreferences.backgroundOpacityRange, step: 0.01
      )
      .disabled(reduceTransparency)
      .accessibilityLabel("背景不透明度")
      .accessibilityIdentifier("settings.backgroundOpacity")
      if reduceTransparency {
        Text("已开启“减少透明度”。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

extension NotchedWidth {
  fileprivate var label: String {
    switch self {
    case .compact: "紧凑"
    case .standard: "标准"
    case .wide: "宽松"
    }
  }
}
