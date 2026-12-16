import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case focusSurface
  case menuBar
  case interaction
  case media
  case calendar
  case systemAlerts
  case devices
  case sound
  case lockScreen
  case guide
  case permissions

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general: "通用"
    case .focusSurface: "屏幕顶部"
    case .menuBar: "菜单栏收纳"
    case .interaction: "交互"
    case .media: "正在播放"
    case .calendar: "日历"
    case .systemAlerts: "系统提示"
    case .devices: "设备与电量"
    case .sound: "声音"
    case .guide: "使用指南"
    case .permissions: "权限中心"
    case .lockScreen: "锁屏与天气"
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .focusSurface: "rectangle.topthird.inset.filled"
    case .menuBar: "menubar.rectangle"
    case .interaction: "hand.tap"
    case .media: "music.note"
    case .calendar: "calendar"
    case .systemAlerts: "dial.medium"
    case .devices: "headphones"
    case .sound: "waveform"
    case .guide: "hand.tap"
    case .permissions: "checkmark.shield"
    case .lockScreen: "lock"
    }
  }
}

struct SettingsSidebarView: View {
  @Binding var selection: SettingsCategory

  var body: some View {
    List(selection: $selection) {
      ForEach(SettingsCategory.allCases) { category in
        Label(category.title, systemImage: category.symbol)
          .tag(category)
          .accessibilityIdentifier("settings.category.\(category.rawValue)")
      }
    }
    .listStyle(.sidebar)
    .accessibilityLabel("设置分类")
  }
}
