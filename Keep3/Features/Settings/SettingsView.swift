import SwiftUI

struct SettingsView: View {
  @ObservedObject var preferences: AppPreferences
  @ObservedObject var mediaPreferences: MediaPreferences
  @ObservedObject var calendarPreferences: CalendarPreferences
  @ObservedObject var calendarCoordinator: CalendarSessionCoordinator
  @ObservedObject var launchAtLoginController: LaunchAtLoginController
  @ObservedObject var updateController: SparkleUpdateController
  @State private var selection: SettingsCategory = .general

  var body: some View {
    HSplitView {
      SettingsSidebarView(selection: $selection)
        .frame(minWidth: 220, idealWidth: 240, maxWidth: 280)

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Label(selection.title, systemImage: selection.symbol)
            .font(.largeTitle.weight(.semibold))
          selectedSettings
        }
        .padding(28)
      }
      .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minWidth: 720, minHeight: 520)
    .accessibilityIdentifier("settings.root")
  }

  @ViewBuilder
  private var selectedSettings: some View {
    switch selection {
    case .general:
      generalSettings
    case .focusSurface:
      FocusSurfaceSettingsView(preferences: preferences)
    case .rotation:
      rotationSettings
    case .interaction:
      interactionSettings
    case .media:
      MediaSettingsView(preferences: mediaPreferences)
    case .calendar:
      CalendarSettingsView(
        preferences: calendarPreferences,
        coordinator: calendarCoordinator
      )
    }
  }

  private var generalSettings: some View {
    VStack(alignment: .leading, spacing: 20) {
      GroupBox("启动") {
        VStack(alignment: .leading, spacing: 8) {
          Toggle(
            "登录时启动 Keep3",
            isOn: Binding(
              get: { launchAtLoginController.isOn },
              set: { launchAtLoginController.setEnabled($0) }
            )
          )
          .accessibilityIdentifier("settings.launchAtLogin")

          if let message = launchAtLoginController.message {
            Label(message, systemImage: "info.circle")
              .font(.caption)
              .foregroundStyle(.secondary)
              .accessibilityLabel("登录时启动提示：\(message)")
          }
        }
      }

      UpdateSettingsView(updateController: updateController)
    }
  }

  private var rotationSettings: some View {
    GroupBox("轮播") {
      VStack(alignment: .leading, spacing: 12) {
        Toggle(
          "自动轮播",
          isOn: Binding(
            get: { preferences.isAutomaticRotationEnabled },
            set: { preferences.setAutomaticRotationEnabled($0) }
          )
        )
        .accessibilityIdentifier("settings.autoRotation")

        DurationSettingRow(
          title: "当前重点",
          identifier: "settings.currentDuration",
          value: Binding(
            get: { preferences.currentFocusDuration },
            set: { preferences.setCurrentFocusDuration($0) }
          ),
          range: RotationDurations.currentFocusRange,
          step: 10,
          isEnabled: preferences.isAutomaticRotationEnabled
        )
        DurationSettingRow(
          title: "其他重点",
          identifier: "settings.secondaryDuration",
          value: Binding(
            get: { preferences.secondaryDuration },
            set: { preferences.setSecondaryDuration($0) }
          ),
          range: RotationDurations.secondaryRange,
          step: 1,
          isEnabled: preferences.isAutomaticRotationEnabled
        )
      }
    }
  }

  private var interactionSettings: some View {
    VStack(alignment: .leading, spacing: 20) {
      GroupBox("重点卡片") {
        VStack(alignment: .leading, spacing: 8) {
          Toggle(
            "启用卡片动效",
            isOn: Binding(
              get: { preferences.isCardMotionEnabled },
              set: { preferences.setCardMotionEnabled($0) }
            )
          )
          .accessibilityIdentifier("settings.cardMotion")
          Text("展开、调整优先级、归档和删除时播放动效。系统开启“减少动态效果”时自动停用。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      GroupBox("顶部表面") {
        VStack(alignment: .leading, spacing: 10) {
          Label("悬停以预览，点击展开当前组件", systemImage: "cursorarrow.motionlines")
          Label("双指上下滑动切换层级和组件", systemImage: "arrow.up.arrow.down")
          Label("双指左右滑动切歌", systemImage: "arrow.left.arrow.right")
        }
      }
    }
  }

}

@MainActor
private struct DurationSettingRow: View {
  let title: String
  let identifier: String
  @Binding var value: TimeInterval
  let range: ClosedRange<TimeInterval>
  let step: TimeInterval
  let isEnabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title)
        Spacer()
        Text("\(Int(value)) 秒")
          .foregroundStyle(.secondary)
      }
      Slider(value: $value, in: range, step: step)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(value)) 秒")
    }
    .disabled(!isEnabled)
  }
}
