import SwiftUI

struct CalendarEventRowPresentation: Equatable, Identifiable, Sendable {
  let id: String
  let timeLabel: String
  let statusLabel: String
  let dayLabel: String
  let startsNewDayGroup: Bool
  let title: String
  let isOngoing: Bool
  let isAllDay: Bool

  var compactMetadata: String {
    "\(statusLabel) \(timeLabel)"
  }

  /// The physical-notch layout has only one narrow wing for metadata. Keep
  /// day context when it changes, while avoiding a redundant "today" or
  /// "ongoing" label that would crowd the icon and time.
  var notchedCompactMetadata: String {
    if isOngoing {
      return timeLabel
    }
    if isAllDay || dayLabel != "今天" {
      return "\(dayLabel) \(timeLabel)"
    }
    return timeLabel
  }

  var accessibilityLabel: String {
    "\(statusLabel)，\(timeLabel)，\(title)"
  }
}

struct CalendarSurfacePresentation: Equatable, Sendable {
  let level: SurfaceLevel
  let rows: [CalendarEventRowPresentation]
  let compactTime: String?
  let compactTitle: String
  let statusMessage: String?
  let isRefreshing: Bool
  let hasRefreshFailure: Bool

  init(
    payload: CalendarSurfacePayload,
    now: Date = Date(),
    calendar: Calendar = .current,
    locale: Locale = .current
  ) {
    level = payload.level

    let events = Array(payload.state.events.prefix(5))
    var previousDay: Date?
    rows = events.map { event in
      let day = calendar.startOfDay(for: max(event.startDate, now))
      let row = Self.row(
        for: event,
        day: day,
        startsNewDayGroup: previousDay != day,
        now: now,
        calendar: calendar,
        locale: locale
      )
      previousDay = day
      return row
    }
    compactTime = rows.first?.compactMetadata
    compactTitle = rows.first?.title ?? Self.message(for: payload.state)

    switch payload.state {
    case .content(let events, let isRefreshing, let refreshFailure):
      statusMessage = events.isEmpty ? "未来 24 小时没有安排" : nil
      self.isRefreshing = isRefreshing
      hasRefreshFailure = refreshFailure != nil
    default:
      statusMessage = Self.message(for: payload.state)
      isRefreshing = false
      hasRefreshFailure = false
    }
  }

  var isExpanded: Bool {
    level == .expanded
  }

  var primaryRow: CalendarEventRowPresentation? {
    rows.first
  }

  var secondaryRows: [CalendarEventRowPresentation] {
    Array(rows.dropFirst())
  }

  var accessibilitySummary: String {
    if rows.isEmpty {
      return statusMessage ?? compactTitle
    }
    return rows.map(\.accessibilityLabel).joined(separator: "；")
  }

  private static func row(
    for event: CalendarEvent,
    day: Date,
    startsNewDayGroup: Bool,
    now: Date,
    calendar: Calendar,
    locale: Locale
  ) -> CalendarEventRowPresentation {
    let isOngoing =
      !event.isAllDay
      && event.startDate <= now
      && event.endDate > now
    let timeLabel: String
    let dayLabel = formattedDay(
      day,
      now: now,
      calendar: calendar,
      locale: locale
    )
    let statusLabel: String
    if event.isAllDay {
      timeLabel = "全天"
      statusLabel = dayLabel
    } else if isOngoing {
      timeLabel =
        "至 "
        + formattedTime(
          event.endDate,
          calendar: calendar,
          locale: locale
        )
      statusLabel = "进行中"
    } else {
      timeLabel = formattedTime(
        event.startDate,
        calendar: calendar,
        locale: locale
      )
      statusLabel = dayLabel
    }
    return CalendarEventRowPresentation(
      id: event.id,
      timeLabel: timeLabel,
      statusLabel: statusLabel,
      dayLabel: dayLabel,
      startsNewDayGroup: startsNewDayGroup,
      title: event.title,
      isOngoing: isOngoing,
      isAllDay: event.isAllDay
    )
  }

  private static func formattedDay(
    _ date: Date,
    now: Date,
    calendar: Calendar,
    locale: Locale
  ) -> String {
    if calendar.isDate(date, inSameDayAs: now) {
      return "今天"
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(date, inSameDayAs: tomorrow)
    {
      return "明天"
    }

    var format = Date.FormatStyle()
      .month(.abbreviated)
      .day()
      .locale(locale)
    format.calendar = calendar
    return date.formatted(format)
  }

  private static func formattedTime(
    _ date: Date,
    calendar: Calendar,
    locale: Locale
  ) -> String {
    var format = Date.FormatStyle()
      .hour(.twoDigits(amPM: .abbreviated))
      .minute(.twoDigits)
      .locale(locale)
    format.calendar = calendar
    return date.formatted(format)
  }

  private static func message(
    for state: CalendarSessionState
  ) -> String {
    switch state {
    case .disabled:
      "日历未开启"
    case .needsPermission:
      "在设置中允许日历"
    case .requestingPermission:
      "正在请求日历权限"
    case .restricted:
      "日历访问受限"
    case .denied:
      "日历权限已关闭"
    case .loading:
      "正在读取日历"
    case .content(let events, _, _):
      events.isEmpty ? "未来 24 小时没有安排" : events[0].title
    case .failed:
      "暂时无法读取日历"
    }
  }
}

struct CalendarSurfaceView: View {
  let payload: CalendarSurfacePayload
  let presentationStyle: TopSurfacePresentationStyle
  let surfaceSize: CGSize
  let onActivateSurface: () -> Void
  let onRequestKeyboardNavigation: () -> Void
  let onSurfaceNavigation: (SurfaceGestureIntent) -> Void

  var onLeftHover: (Bool) -> Void = { _ in }
  var onJoinMeeting: (CalendarEvent) -> Void = { _ in }
  var onOpenCalendar: (CalendarEvent?) -> Void = { _ in }
  var onAgenda: (CalendarAgendaAction) -> Void = { _ in }
  @Environment(\.islandOptions) private var render
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let presentation = CalendarSurfacePresentation(payload: payload)

    Group {
      switch payload.level {
      case .hardware:
        Color.clear
      case .compact:
        compactContent(presentation)
          .overlay(alignment: .leading) { calendarSourceTarget }
          .overlay(alignment: .trailing) {
            if let event = payload.state.events.first, event.meeting != nil {
              meetingButton(event).padding(.trailing, 9)
            }
          }
      case .expanded:
        CalendarAgendaView(
          payload: payload, presentation: presentation,
          onJoin: onJoinMeeting, onOpen: onOpenCalendar, onAction: onAgenda
        )
        .padding(.horizontal, presentationStyle.isAttached ? 28 : 16)
        .padding(.top, expandedTopInset + 10)
        .padding(.bottom, 13)
      }
    }
    .foregroundStyle(.white)
    .frame(width: surfaceSize.width, height: surfaceSize.height)
    .standaloneIsland(surfaceShape, opacity: reduceTransparency ? 1 : 0.96)
    .animation(
      reduceMotion ? nil : .easeInOut(duration: 0.2),
      value: payload.revision
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      payload.level == .expanded && payload.agenda.month != nil
        ? "月历与日程" : presentation.accessibilitySummary
    )
    .modifier(
      SurfaceAccessibilityNavigationModifier(
        component: .calendar,
        level: payload.level,
        onNavigate: onSurfaceNavigation
      )
    )
  }

  private var calendarSourceTarget: some View {
    Button {
      onOpenCalendar(payload.state.events.first)
    } label: {
      Color.clear.frame(width: 40, height: surfaceSize.height).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { inside in
      if !render.preferences.expandOnHover { onLeftHover(inside) }
    }
    .accessibilityLabel("打开日历")
    .accessibilityIdentifier("calendar.source")
  }

  private func meetingButton(_ event: CalendarEvent) -> some View {
    Button {
      onJoinMeeting(event)
    } label: {
      Image(systemName: "video.fill")
        .font(.system(size: 10, weight: .semibold)).padding(.horizontal, 7)
        .frame(height: 21).background(Color.mistBlue.opacity(0.22), in: Capsule())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .help("加入" + (event.meeting?.provider ?? "") + "会议")
    .accessibilityLabel("加入会议").accessibilityIdentifier("calendar.join")
  }

  @ViewBuilder
  private func compactContent(
    _ presentation: CalendarSurfacePresentation
  ) -> some View {
    switch presentationStyle {
    case .floatingCapsule:
      compactButton {
        HStack(spacing: 8) {
          calendarSymbolBadge(size: 22)
          if let time = presentation.compactTime {
            Text(time)
              .font(.system(size: 10.5, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.72))
              .lineLimit(1)
              .minimumScaleFactor(0.78)
          }
          Rectangle()
            .fill(.white.opacity(0.14))
            .frame(width: 0.5, height: 13)
            .accessibilityHidden(true)
          Text(presentation.compactTitle)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          refreshIndicator(isRefreshing: presentation.isRefreshing)
          if payload.state.events.first?.meeting != nil { Color.clear.frame(width: 26) }
        }
        .padding(.horizontal, 11)
      }
    case .notchAttached(let notchSize):
      let layout = NotchCompactContentLayout(
        surfaceSize: surfaceSize,
        obstructionSize: notchSize
      )
      compactButton {
        HStack(spacing: 0) {
          HStack(spacing: 5) {
            notchedCalendarSymbol(
              isOngoing: presentation.primaryRow?.isOngoing == true
            )
            if let row = presentation.primaryRow {
              Text(row.notchedCompactMetadata)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(.white.opacity(0.74))
            }
          }
          .padding(.leading, 7)
          .padding(.trailing, 9)
          .frame(
            width: layout.leftWingFrame.width,
            alignment: .trailing
          )

          Color.clear
            .frame(width: layout.obstructionFrame.width)
            .accessibilityHidden(true)

          Text(presentation.compactTitle)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.78)
            .padding(.leading, 9)
            .padding(.trailing, payload.state.events.first?.meeting == nil ? 7 : 36)
            .frame(
              width: layout.rightWingFrame.width,
              alignment: .leading
            )
        }
      }
    }
  }

  private func compactButton<Label: View>(
    @ViewBuilder label: () -> Label
  ) -> some View {
    Button(action: onActivateSurface) {
      label()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .buttonStyle(SurfacePressButtonStyle())
    .accessibilityIdentifier("calendar.compact")
  }

  private var indicator: Color {
    guard render.preferences.useCalendarColor, let event = payload.state.events.first,
      event.source?.rgb != nil
    else { return .white.opacity(0.76) }
    return event.color
  }

  private var calendarSymbol: some View {
    Image(systemName: "calendar")
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(indicator)
  }

  private func notchedCalendarSymbol(isOngoing: Bool) -> some View {
    Image(systemName: "calendar")
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(
        isOngoing
          ? Color.orange.opacity(0.9)
          : indicator
      )
      .accessibilityHidden(true)
  }

  private func calendarSymbolBadge(size: CGFloat) -> some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        .fill(.white.opacity(0.075))
      calendarSymbol
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private func refreshIndicator(isRefreshing: Bool) -> some View {
    if isRefreshing {
      ProgressView()
        .controlSize(.mini)
        .tint(.white.opacity(0.62))
        .accessibilityLabel("正在刷新")
    }
  }

  private var expandedTopInset: CGFloat {
    guard case .notchAttached(let notchSize) = presentationStyle else {
      return 0
    }
    return notchSize.height
  }

  private var surfaceShape: TopSurfaceShape {
    TopSurfaceShape(
      presentationStyle: presentationStyle,
      isExpanded: payload.level == .expanded
    )
  }
}
