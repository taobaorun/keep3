import AppKit
import SwiftUI

struct CalendarSettingsView: View {
  @ObservedObject var preferences: CalendarPreferences
  @ObservedObject var coordinator: CalendarSessionCoordinator
  let display: DisplayDescriptor?
  let metrics: SurfaceMetrics

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      preview

      GroupBox("日历事件") {
        VStack(alignment: .leading, spacing: 12) {
          Toggle(
            "启用日历组件",
            isOn: Binding(
              get: { preferences.isEnabled },
              set: { isEnabled in
                setEnabled(isEnabled)
              }
            )
          )
          .accessibilityIdentifier("settings.calendar.enabled")

          if let statusMessage {
            Label(statusMessage, systemImage: statusSymbol)
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          if coordinator.state == .needsPermission {
            Button("允许访问日历") {
              coordinator.requestAccessFromSettings()
            }
            .accessibilityIdentifier("settings.calendar.requestAccess")
          } else if coordinator.state == .denied {
            Button("打开系统隐私设置") {
              openSystemCalendarPrivacy()
            }
          } else if coordinator.state.isComponentAvailable {
            Button("刷新事件") {
              coordinator.refresh()
            }
          }

          Text("速览显示未来 24 小时内最多 5 项日程。展开后点日历图标选日期，查看当天全部安排。")
            .font(.caption)
            .foregroundStyle(.secondary)
          Text("从日程的“更多操作”关联重点，会后可回到对应卡片。只在本机保存关联标识的散列和重点编号。日程内容仅在内存中使用，隐藏和静音仅限本次运行。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var preview: some View {
    let payload = CalendarSurfacePayload(
      state: previewState,
      level: .compact,
      revision: 1
    )
    let presentation = CalendarSurfacePresentation(payload: payload)

    return SurfacePreviewFrame(display: display, metrics: metrics) { style, size in
      CalendarSurfaceView(
        payload: payload, presentationStyle: style, surfaceSize: size,
        onActivateSurface: {}, onRequestKeyboardNavigation: {}, onSurfaceNavigation: { _ in }
      )
    }
    .accessibilityLabel("日历外观预览，\(presentation.accessibilitySummary)")
    .accessibilityIdentifier("settings.calendar.preview")
  }

  private var previewState: CalendarSessionState {
    if coordinator.isAuthorized, case .content(_, let refreshing, let failure) = coordinator.state {
      return .content(
        events: coordinator.compactEvents, isRefreshing: refreshing, refreshFailure: failure)
    }
    if preferences.isEnabled {
      return coordinator.state.hasReadableContent ? .denied : coordinator.state
    }
    let now = Date()
    return .content(
      events: [
        CalendarEvent(
          id: "settings-preview",
          title: "产品设计评审",
          startDate: now.addingTimeInterval(45 * 60),
          endDate: now.addingTimeInterval(75 * 60),
          isAllDay: false
        )
      ],
      isRefreshing: false,
      refreshFailure: nil
    )
  }

  private var statusMessage: String? {
    switch coordinator.state {
    case .disabled, .needsPermission:
      nil
    case .requestingPermission:
      "正在等待授权…"
    case .restricted:
      "此 Mac 限制了日历访问。"
    case .denied:
      "日历访问未授权。"
    case .loading:
      "正在读取日程…"
    case .content(_, let isRefreshing, let failure):
      if isRefreshing {
        "正在刷新…"
      } else if failure != nil {
        "刷新失败，显示上次结果。"
      } else {
        nil
      }
    case .failed:
      "读取失败，请稍后重试。"
    }
  }

  private var statusSymbol: String {
    switch coordinator.state {
    case .content:
      "checkmark.circle"
    case .loading, .requestingPermission:
      "clock"
    case .denied, .restricted, .failed:
      "exclamationmark.triangle"
    case .disabled, .needsPermission:
      "calendar.badge.plus"
    }
  }

  private func setEnabled(_ isEnabled: Bool) {
    preferences.setEnabled(isEnabled)
    coordinator.setEnabled(isEnabled)
    if isEnabled {
      coordinator.requestAccessFromSettings()
    }
  }

  private func openSystemCalendarPrivacy() {
    guard
      let url = URL(
        string:
          "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
      )
    else {
      return
    }
    NSWorkspace.shared.open(url)
  }
}
