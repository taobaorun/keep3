import SwiftUI

struct CalendarAgendaView: View {
  let payload: CalendarSurfacePayload
  let presentation: CalendarSurfacePresentation
  let onJoin: (CalendarEvent) -> Void
  let onOpen: (CalendarEvent?) -> Void
  let onAction: (CalendarAgendaAction) -> Void
  @Environment(\.islandOptions) private var render

  private var agenda: CalendarAgendaSnapshot { payload.agenda }
  private var month: CalendarMonth? { agenda.month }
  private var events: [CalendarEvent] { month == nil ? payload.state.events : agenda.dayEvents }
  private var loading: Bool {
    if let month { return month.isLoading }
    return payload.state == .loading || presentation.isRefreshing
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      toolbar
      if let month {
        CalendarMonthGrid(month: month, options: render.preferences, onAction: onAction)
      }
      if events.isEmpty {
        empty
      } else {
        CalendarAgendaList(
          events: events, agenda: agenda, onJoin: onJoin, onOpen: onOpen, onAction: onAction
        )
        .id(month?.selection)
      }
      if presentation.hasRefreshFailure && month == nil {
        Text("刷新失败，显示上次读取的日程")
          .font(.caption2).foregroundStyle(.orange).lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      month.map { $0.selection.formatted(date: .complete, time: .omitted) + "，\(events.count) 项" }
        ?? presentation.accessibilitySummary
    )
    .accessibilityIdentifier("calendar.expanded")
  }

  private var toolbar: some View {
    HStack(spacing: 5) {
      Button {
        onAction(month == nil ? .select(.now) : .upcoming)
      } label: {
        Image(systemName: month == nil ? "calendar" : "list.bullet")
          .frame(width: 24, height: 24)
          .background(.white.opacity(0.09), in: .rect(cornerRadius: 7))
      }
      .help(month == nil ? "查看月历" : "查看接下来 24 小时的日程")
      .accessibilityLabel(month == nil ? "查看月历" : "接下来的日程")
      .accessibilityIdentifier("calendar.toggleMonth")
      if let month {
        Text(month.selection, format: .dateTime.year().month())
          .lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 0)
        moveMonth(-1, month)
        Button("今天") { onAction(.select(.now)) }
          .font(.system(size: 11, weight: .medium)).frame(height: 24)
          .accessibilityIdentifier("calendar.today")
        moveMonth(1, month)
      } else {
        Text("接下来")
        if !events.isEmpty {
          Text("\(events.count) 项").font(.caption2).foregroundStyle(.white.opacity(0.58))
        }
        Spacer(minLength: 0)
      }
      if loading { ProgressView().controlSize(.mini).tint(.white) }
      if agenda.canUndoHide {
        Button {
          onAction(.undoHide)
        } label: {
          Image(systemName: "arrow.uturn.backward").frame(width: 20, height: 24)
        }
        .help("恢复刚隐藏的日程")
        .accessibilityLabel("恢复刚隐藏的日程")
        .accessibilityIdentifier("calendar.undoHide")
      }
      Button {
        onOpen(month == nil ? events.first : nil)
      } label: {
        Image(systemName: "arrow.up.forward.app").frame(width: 20, height: 24)
      }
      .help("在日历中打开").accessibilityLabel("在日历中打开")
      .accessibilityIdentifier("calendar.open")
    }
    .font(.system(size: 12, weight: .semibold))
    .foregroundStyle(.white.opacity(0.87))
    .buttonStyle(.plain)
    .frame(height: 24)
  }

  private func moveMonth(_ offset: Int, _ month: CalendarMonth) -> some View {
    Button {
      onAction(.select(month.dateInMonth(offset: offset)))
    } label: {
      Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
        .font(.system(size: 10, weight: .bold))
        .frame(width: 22, height: 24).contentShape(Rectangle())
    }
    .accessibilityLabel(offset < 0 ? "上个月" : "下个月")
    .accessibilityIdentifier(offset < 0 ? "calendar.previousMonth" : "calendar.nextMonth")
  }

  private var empty: some View {
    VStack(spacing: 5) {
      if month?.failed == true || payload.state == .failed(.queryFailed) {
        Button("重试读取日程", systemImage: "arrow.clockwise") { onAction(.retry) }
          .buttonStyle(.plain)
          .accessibilityIdentifier("calendar.retry")
      } else if loading {
        Text("正在读取日程")
      } else if let month {
        Text(month.selection, format: .dateTime.month().day().weekday())
          .font(.caption2).foregroundStyle(.white.opacity(0.62))
        Text("这一天没有安排")
      } else {
        Image(systemName: "calendar.badge.clock").font(.body)
        Text(render.weather ?? presentation.statusMessage ?? "未来 24 小时没有安排")
      }
    }
    .font(.callout.weight(.medium))
    .foregroundStyle(.white.opacity(0.76))
    .lineLimit(1)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.white.opacity(0.045), in: .rect(cornerRadius: 12))
    .accessibilityIdentifier("calendar.empty")
  }
}

private struct CalendarMonthGrid: View {
  let month: CalendarMonth
  let options: IslandOptions
  let onAction: (CalendarAgendaAction) -> Void

  @Environment(\.locale) private var locale

  private var symbols: [String] {
    var calendar = month.calendar
    calendar.locale = locale
    return calendar.veryShortStandaloneWeekdaySymbols
  }

  var body: some View {
    let calendar = month.calendar
    let symbols = self.symbols
    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
      GridRow {
        ForEach(0..<7, id: \.self) { day in
          Text(symbols[(calendar.firstWeekday - 1 + day) % 7])
            .font(.system(size: 10, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 16)
            .foregroundStyle(.white.opacity(0.48))
        }
      }
      ForEach(0..<month.weekCount, id: \.self) { week in
        GridRow {
          ForEach(0..<7, id: \.self) { column in
            let index = 7 * week + column - month.leadingCells
            if month.days.indices.contains(index) {
              cell(month.days[index])
            } else {
              Color.clear.frame(height: 25).accessibilityHidden(true)
            }
          }
        }
      }
    }
    .buttonStyle(.plain)
    .fixedSize(horizontal: false, vertical: true)
    .frame(height: CGFloat(month.weekCount * 25 + 16))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("calendar.month")
  }

  private func cell(_ day: Date) -> some View {
    let selected = day == month.selection
    let today = month.calendar.isDateInToday(day)
    let number = month.calendar.component(.day, from: day)
    let marker = options.calendarIndicators ? month.markers[day] : nil
    return Button {
      onAction(.select(day))
    } label: {
      ZStack {
        if selected {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.white.opacity(0.96)).frame(width: 27, height: 24)
        } else if today {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(.orange.opacity(0.8), lineWidth: 1).frame(width: 26, height: 23)
        }
        Text(String(number))
          .font(.system(size: 11.5, weight: selected || today ? .bold : .medium).monospacedDigit())
          .foregroundStyle(selected ? Color.black : today ? .orange : .white.opacity(0.88))
          .offset(y: -1.5)
        if let marker {
          dots(marker, selected: selected).offset(y: 7.5)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 25, maxHeight: 25)
      .contentShape(Rectangle())
    }
    .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
    .accessibilityValue(marker.map { "\($0.count) 项日程" } ?? "")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("calendar.day.\(number)")
  }

  private func dots(_ marker: CalendarDayMarker, selected: Bool) -> some View {
    let colors = marker.colors
    return HStack(spacing: 1.5) {
      ForEach(0..<min(marker.count, 3), id: \.self) { index in
        let color =
          options.useCalendarColor && !colors.isEmpty
          ? Color.calendarRGB(colors[index % colors.count]) : .mistBlue
        Circle().fill(selected ? .black.opacity(0.72) : color)
          .frame(width: 3, height: 3)
      }
    }
  }
}

private struct CalendarAgendaList: View {
  let events: [CalendarEvent]
  let agenda: CalendarAgendaSnapshot
  let onJoin: (CalendarEvent) -> Void
  let onOpen: (CalendarEvent?) -> Void
  let onAction: (CalendarAgendaAction) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var toggledDays: Set<Date> = []
  private var details: CalendarEvent.Occurrence? { agenda.details }
  @State private var choosing: CalendarEvent.Occurrence?

  var body: some View {
    let now = Date.now
    let calendar = agenda.month?.calendar ?? Calendar.current
    let sections = CalendarAgendaSection.make(
      events: events, selection: agenda.month?.selection, now: now, calendar: calendar)
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(sections) { section in
            heading(section, now: now, calendar: calendar)
            if !section.allDay.isEmpty {
              allDayHeader(section)
              if !isFolded(section) {
                rows(section.allDay)
              }
            }
            rows(section.timed)
          }
        }
        .padding(.bottom, 3)
      }
      .scrollBounceBehavior(.basedOnSize)
      .onChange(of: details) { _, next in
        if let next { reveal(next, proxy: proxy) }
      }
      .onChange(of: choosing) { _, next in
        if let next { reveal(next, proxy: proxy) }
      }
    }
    .accessibilityIdentifier("calendar.events")
  }

  private func reveal(_ occurrence: CalendarEvent.Occurrence, proxy: ScrollViewProxy) {
    Task { @MainActor in
      await Task.yield()
      guard details == occurrence else { return }
      withAnimation(reduced ? nil : .easeOut(duration: 0.15)) {
        proxy.scrollTo(occurrence, anchor: .bottom)
      }
    }
  }

  private func heading(_ section: CalendarAgendaSection, now: Date, calendar: Calendar) -> some View
  {
    HStack(spacing: 5) {
      if calendar.isDate(section.id, inSameDayAs: now) {
        Text("今天")
      } else if calendar.isDateInTomorrow(section.id) {
        Text("明天")
      }
      Text(section.id, format: .dateTime.month().day().weekday(.abbreviated))
      Spacer()
      Text("\(section.timed.count + section.allDay.count) 项")
    }
    .font(.system(size: 10, weight: .semibold))
    .foregroundStyle(.white.opacity(0.58))
    .frame(height: 17)
    .padding(.horizontal, 4)
    .accessibilityAddTraits(.isHeader)
  }

  private func isFolded(_ section: CalendarAgendaSection) -> Bool {
    (section.allDay.count > 1) != toggledDays.contains(section.id)
  }

  private func allDayHeader(_ section: CalendarAgendaSection) -> some View {
    let folded = isFolded(section)
    return Button {
      toggledDays.formSymmetricDifference([section.id])
      if section.allDay.contains(where: { $0.occurrence == details }) {
        onAction(.details(nil))
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: folded ? "chevron.right" : "chevron.down")
          .font(.system(size: 9, weight: .bold)).frame(width: 12)
        Text("全天 · \(section.allDay.count) 项")
        Spacer()
      }
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(.white.opacity(0.78))
      .frame(height: 21)
      .padding(.horizontal, 4)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel((folded ? "展开" : "收起") + "\(section.allDay.count) 项全天日程")
    .accessibilityIdentifier("calendar.allDay")
  }

  private func rows(_ values: [CalendarEvent]) -> some View {
    ForEach(values, id: \.occurrence) { event in
      CalendarAgendaRow(
        event: event, agenda: agenda, choosing: $choosing,
        onJoin: onJoin, onOpen: onOpen, onAction: onAction
      )
      .id(event.occurrence)
    }
  }
}

private struct CalendarAgendaRow: View {
  let event: CalendarEvent
  let agenda: CalendarAgendaSnapshot
  private var details: CalendarEvent.Occurrence? { agenda.details }
  @Binding var choosing: CalendarEvent.Occurrence?
  let onJoin: (CalendarEvent) -> Void
  let onOpen: (CalendarEvent?) -> Void
  let onAction: (CalendarAgendaAction) -> Void
  @Environment(\.islandOptions) private var render

  private var accent: Color { render.preferences.useCalendarColor ? event.color : .mistBlue }
  private var linked: UUID? { agenda.linked[event.occurrence] }
  private var muted: Bool { agenda.muted.contains(event.occurrence) }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Button {
          onOpen(event)
        } label: {
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              Circle().fill(accent).frame(width: 6, height: 6)
              Text(event.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
              if muted { Image(systemName: "bell.slash.fill").font(.caption2) }
            }
            if !event.isAllDay { CalendarEventClock(event: event, accent: accent) }
            if let priority = agenda.priorities.first(where: { $0.id == linked }) {
              Label(priority.title, systemImage: "link")
                .font(.system(size: 10, weight: .medium)).lineLimit(1)
                .foregroundStyle(Color.mistBlue)
                .accessibilityLabel("关联重点，\(priority.title)")
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .help("在日历中打开“\(event.title)”")
        .accessibilityIdentifier("calendar.openEvent")
        if let meeting = event.meeting, event.endDate > .now {
          Button {
            onJoin(event)
          } label: {
            Image(systemName: "video.fill")
              .font(.system(size: 11, weight: .medium))
              .frame(width: 30, height: 25)
              .background(Color.mistBlue.opacity(0.2), in: Capsule())
          }
          .help("加入 \(meeting.provider) 会议")
          .accessibilityLabel("加入会议，\(event.title)")
          .accessibilityIdentifier("calendar.join")
        }
        Button {
          choosing = nil
          onAction(.details(details == event.occurrence ? nil : event.occurrence))
        } label: {
          Image(systemName: details == event.occurrence ? "chevron.up" : "ellipsis")
            .font(.system(size: 12, weight: .bold))
            .frame(width: 24, height: 26).contentShape(Rectangle())
        }
        .help("关联重点或管理这次日程")
        .accessibilityLabel("更多操作，\(event.title)")
        .accessibilityIdentifier("calendar.more")
      }
      if details == event.occurrence { actions }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.white.opacity(0.075), in: .rect(cornerRadius: 10))
  }

  @ViewBuilder private var actions: some View {
    Divider().overlay(.white.opacity(0.13))
    HStack(spacing: 5) {
      if !event.isAllDay, event.endDate > .now {
        Button(linked == nil ? "关联重点" : "更换重点") {
          choosing = choosing == event.occurrence ? nil : event.occurrence
        }
        .accessibilityIdentifier("calendar.link")
        if event.startDate > .now {
          Button(muted ? "恢复提醒" : "静音") {
            onAction(.toggleMute(event))
          }
          .help(muted ? "恢复这一次日程的提醒" : "关闭这一次日程与出发提醒")
          .accessibilityIdentifier("calendar.mute")
        }
      }
      Spacer(minLength: 0)
      Button("隐藏本次") { onAction(.hide(event)) }
        .help("仅在 Keep3 中隐藏本次日程，保留原日历中的事件")
        .accessibilityIdentifier("calendar.hide")
    }
    .font(.system(size: 11, weight: .medium))
    .foregroundStyle(.white.opacity(0.83))
    .lineLimit(1)
    .frame(height: 25)
    if choosing == event.occurrence { priorityPicker }
  }

  private var priorityPicker: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(agenda.priorities.isEmpty ? "先在 Keep3 中添加一件重点" : "本次结束后回到所选重点")
        .font(.caption2).foregroundStyle(.white.opacity(0.64))
      ForEach(agenda.priorities) { priority in
        Button {
          choose(priority.id)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: linked == priority.id ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(Color.mistBlue)
            Text(priority.title).lineLimit(1)
            Spacer(minLength: 0)
          }
          .frame(height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel("关联到“\(priority.title)”")
        .accessibilityIdentifier("calendar.priority")
      }
      if linked != nil {
        Button("解除关联") { choose(nil) }.frame(height: 24)
          .accessibilityIdentifier("calendar.unlink")
      }
    }
    .font(.system(size: 11.5, weight: .medium))
  }

  private func choose(_ id: UUID?) {
    onAction(.link(event, id))
    choosing = nil
  }
}

struct CalendarEventClock: View {
  let event: CalendarEvent
  let accent: Color

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { tick in
      let progress = CalendarEventProgress(event, now: tick.date)
      VStack(spacing: 3) {
        HStack(spacing: 4) {
          Text(event.startDate, style: .time)
          Text("–")
          Text(event.endDate, style: .time)
          Spacer(minLength: 0)
          Text(progress.text)
            .foregroundStyle(progress.fraction == nil ? .white.opacity(0.68) : accent)
        }
        .font(.system(size: 10, weight: .medium))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
        .foregroundStyle(.white.opacity(0.7))
        if let fraction = progress.fraction {
          GeometryReader { proxy in
            ZStack(alignment: .leading) {
              Capsule().fill(.white.opacity(0.16))
              Capsule().fill(accent).frame(width: proxy.size.width * fraction)
            }
          }
          .frame(height: 2.5)
          .accessibilityLabel("日程进度")
          .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
        }
      }
    }
  }
}
