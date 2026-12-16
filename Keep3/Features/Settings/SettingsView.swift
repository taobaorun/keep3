import SwiftUI

struct SettingsView: View {
  @ObservedObject var preferences: AppPreferences
  @ObservedObject var mediaPreferences: MediaPreferences
  @ObservedObject var calendarPreferences: CalendarPreferences
  @ObservedObject var calendarCoordinator: CalendarSessionCoordinator
  @ObservedObject var launchAtLoginController: LaunchAtLoginController
  @ObservedObject var updateController: SparkleUpdateController
  @State private var selection: SettingsCategory = .general
  @State private var display = NSScreen.screens.first.map(DisplayDescriptor.init(screen:))

  var body: some View {
    HSplitView {
      SettingsSidebarView(selection: $selection)
        .frame(minWidth: 158, idealWidth: 180, maxWidth: 205)

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Text(selection.title)
            .font(.title.weight(.semibold))
          selectedSettings
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
      }
      .id(selection)
      .frame(minWidth: 510, maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minWidth: 720, minHeight: 520)
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
    ) { _ in
      display = previewDisplay(preferences.island.options)
    }
    .onReceive(preferences.island.$options) { options in
      display = previewDisplay(options)
    }
    .accessibilityIdentifier("settings.root")
  }

  private func previewDisplay(_ options: IslandOptions) -> DisplayDescriptor? {
    IslandDisplay.selected(IslandDisplay.current(), options: options).first?.descriptor.adjusted(
      options)
  }

  @ViewBuilder
  private var selectedSettings: some View {
    switch selection {
    case .general:
      generalSettings
    case .focusSurface:
      FocusSurfaceSettingsView(preferences: preferences, display: display)
      Button {
        selection = .menuBar
      } label: {
        HStack {
          Label("菜单栏收纳", systemImage: "menubar.rectangle")
          Spacer()
          Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }.padding(8).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("settings.menuBar.open")
      rotationSettings
      IslandDisplaySettings(model: preferences.island)
    case .menuBar:
      MenuBarSettings(preferences: preferences.island, store: preferences.island.menuBar)
    case .interaction:
      interactionSettings
      IslandInteractionSettings(model: preferences.island)
    case .media:
      MediaSettingsView(preferences: mediaPreferences, display: display)
      IslandPlaybackSettings(model: preferences.island, media: mediaPreferences)
    case .calendar:
      CalendarSettingsView(
        preferences: calendarPreferences,
        coordinator: calendarCoordinator,
        display: display, metrics: preferences.focusMetrics(on: display)
      )
      IslandCalendarSettings(model: preferences.island, coordinator: calendarCoordinator)
        .disabled(!calendarPreferences.isEnabled)
    case .systemAlerts:
      IslandSystemSettings(model: preferences.island)
    case .devices:
      IslandDeviceSettings(model: preferences.island)
    case .sound:
      IslandSoundSettings(model: preferences.island)
    case .guide:
      IslandGuideView(model: preferences.island, navigate: { selection = $0 })
    case .permissions:
      IslandPermissionCenter(
        model: preferences.island, media: mediaPreferences, navigate: { selection = $0 })
    case .lockScreen:
      IslandLockSettings(model: preferences.island)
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
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      HStack {
        Button("练习灵动岛手势", systemImage: "hand.tap") { selection = .guide }
          .accessibilityIdentifier("settings.practice")
        Button("查看权限", systemImage: "checkmark.shield") { selection = .permissions }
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
          Text("上下拖动排序，横向抽出归档（⇧⌘A）")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
