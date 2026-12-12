import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case focusSurface
  case interaction
  case media
  case calendar

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general: "通用"
    case .focusSurface: "屏幕顶部"
    case .interaction: "交互"
    case .media: "正在播放"
    case .calendar: "日历"
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .focusSurface: "rectangle.topthird.inset.filled"
    case .interaction: "hand.tap"
    case .media: "music.note"
    case .calendar: "calendar"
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
