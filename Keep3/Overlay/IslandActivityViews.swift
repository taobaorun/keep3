import AppKit
import SwiftUI

struct IslandNoticeView: View {
  let notice: IslandNotice
  let style: TopSurfacePresentationStyle
  let size: CGSize
  let onOpen: () -> Void
  var onDismissReminder: (CalendarEvent) -> Void = { _ in }
  @Environment(\.islandOptions) private var render
  @Environment(\.accessibilityReduceMotion) private var reduced

  private var tint: Color {
    switch notice {
    case .charging: .mint
    case .batteryLow, .accessoryLow: .red
    case .focus: render.focusProfile.color
    case .departure, .lowPower: .orange
    case .calendar(let event): render.preferences.useCalendarColor ? event.color : .orange
    default: .white
    }
  }

  private var secondaryLine: Bool {
    switch notice {
    case .connected, .accessoryLow, .calendar, .departure: true
    default: false
    }
  }

  var body: some View {
    if notice == .unlocked {
      IslandLockCap(style: style, size: size, motion: .open)
    } else if notice.deviceName != nil {
      Button(action: onOpen) {
        IslandDeviceNotice(notice: notice, style: style, size: size)
          .standaloneIsland(
            TopSurfaceShape(presentationStyle: style, isExpanded: false, isQuickPeek: true)
          )
          .contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityIdentifier("island.notice")
    } else {
      noticeButton
        .overlay(alignment: style.isAttached ? .bottomTrailing : .trailing) {
          if let event = notice.calendarEvent {
            Button {
              onDismissReminder(event)
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: 26, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, style.isAttached ? 17 : 9)
            .help("关闭本次日程与出发提醒")
            .accessibilityLabel("关闭本次提醒")
            .accessibilityIdentifier("calendar.dismissReminder")
          }
        }
    }
  }

  private var noticeButton: some View {
    Button(action: onOpen) {
      Group {
        if case .notchAttached(let camera) = style {
          let wing = max(0, (size.width - camera.width) / 2)
          VStack(spacing: 0) {
            HStack(spacing: 0) {
              HStack(spacing: 4) {
                icon
                if notice.isAdjustment && gauge.percentage {
                  Text(detail).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                }
              }
              .frame(width: wing, height: camera.height)
              Color.clear.frame(width: camera.width)
              Group {
                if notice.isAdjustment {
                  level
                } else {
                  Text(rightText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.78)
                }
              }
              .padding(.horizontal, 10)
              .frame(width: wing, height: camera.height)
            }
            .frame(height: camera.height)
            if secondaryLine {
              Text(detail).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .padding(.horizontal, notice.isCalendar ? 44 : 17).frame(height: 30)
            }
          }
        } else {
          HStack(spacing: 10) {
            icon
            Text(label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if notice.isAdjustment { level }
            if !notice.isAdjustment || gauge.percentage {
              Text(detail)
                .foregroundStyle(.white.opacity(0.8)).lineLimit(1).font(.system(size: 12))
            }
          }
          .padding(.horizontal, 17)
          .padding(.trailing, notice.isCalendar ? 23 : 0)
        }
      }
      .foregroundStyle(.white)
      .frame(width: size.width, height: size.height)
      .standaloneIsland(
        TopSurfaceShape(
          presentationStyle: style, isExpanded: false, isQuickPeek: secondaryLine)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(label) \(detail)")
    .accessibilityIdentifier("island.notice")
  }

  private var gauge: IslandGauge { render.preferences.gauge(for: notice) }

  private var deviceSymbol: String {
    switch notice {
    case .volume(_, let muted):
      if !muted, render.preferences.volumeIcon == .output, let kind = render.outputKind {
        return kind.systemSymbol
      }
      return notice.symbol
    case .focus(let active): return active ? render.focusProfile.symbol : notice.symbol
    default: return notice.symbol
    }
  }

  private var label: String {
    if case .focus = notice { return render.focusProfile.title }
    return notice.label
  }

  private var detail: String {
    if case .volume(_, let muted) = notice, render.preferences.volumeIcon == .decibels,
      !muted, let value = render.decibels, value.isFinite
    {
      return "\(Int(value.rounded())) dB"
    }
    if case .batteryLow = notice, render.preferences.showBatteryTime,
      let time = render.remainingMinutes, time > 0
    {
      return time > 59 ? "\(time/60)h \(time%60)m" : "剩 \(time) 分"
    }
    switch notice {
    case .charging, .batteryLow: return render.preferences.showBatteryPercent ? notice.detail : ""
    case .focus(let on): return on ? "已开启" : "已关闭"
    default: return notice.detail
    }
  }

  private var icon: some View {
    Image(systemName: deviceSymbol)
      .font(.system(size: 14, weight: .medium))
      .foregroundStyle(tint)
      .contentTransition(reduced ? .identity : .symbolEffect(.replace))
      .phaseAnimator(reduced ? [false] : [false, true, false], trigger: deviceSymbol) {
        icon, lift in
        icon.scaleEffect(lift ? 1.12 : 1)
          .rotation3DEffect(.degrees(lift ? 18 : 0), axis: (x: 0, y: 1, z: 0))
      } animation: { _ in
        .spring(duration: 0.32, bounce: 0.15)
      }
      .frame(width: 24)
  }

  private var rightText: String {
    switch notice {
    case .charging, .batteryLow: detail.isEmpty ? notice.label : detail
    case .focus(let on): on ? label : "已关闭"
    case .lowPower(let on): on ? "已开启" : "已关闭"
    case .accessoryLow: "低电量"
    default: notice.label
    }
  }

  private var level: some View {
    IslandGaugeView(percent: notice.percentage ?? 0, gauge: gauge, pulse: render.adjustmentEvent)
  }
}

extension CalendarEvent {
  var color: Color {
    guard let rgb = source?.rgb else { return .orange }
    return .calendarRGB(rgb)
  }
}

extension Color {
  static func calendarRGB(_ rgb: UInt32) -> Color {
    Color(
      red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
}

struct IslandPairView: View {
  let media: MediaSurfacePayload
  let calendar: CalendarSurfacePayload
  let style: TopSurfacePresentationStyle
  let size: CGSize
  let actions: TopSurfaceActions
  @Environment(\.islandOptions) private var render
  @Environment(\.displayScale) private var scale

  private var player: MediaSurfacePresentation { .init(payload: media) }
  private var top: CGFloat {
    if case .notchAttached(let camera) = style { return camera.height + 7 }
    return 17
  }

  var body: some View {
    let width = (((size.width - 1) / 2) * scale).rounded(.down) / scale
    HStack(spacing: 0) {
      music.frame(width: width)
      Rectangle().fill(.white.opacity(0.17)).frame(width: 1).padding(.vertical, 7)
      schedule.frame(width: width)
    }
    .padding(.top, top)
    .padding(.bottom, 15)
    .frame(width: size.width, height: size.height)
    .foregroundStyle(.white)
    .standaloneIsland(TopSurfaceShape(presentationStyle: style, isExpanded: true))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("播放与日程")
    .accessibilityIdentifier("island.pair")
  }

  @ViewBuilder private var pairedArtwork: some View {
    if let art = MediaArtworkDecoder.resolve(player.artworkData).image,
      player.appearance.artworkTreatment != .gradient
    {
      Image(decorative: art, scale: scale).resizable().scaledToFill()
        .grayscale(player.appearance.artworkTreatment == .monochrome ? 1 : 0)
        .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 9))
    } else if player.artworkData == nil, player.appearance.artworkTreatment != .gradient,
      let id = player.sourceBundleIdentifier,
      let icon = MediaSourceIcon.image(for: id)
    {
      Image(nsImage: icon).resizable().scaledToFit().frame(width: 38, height: 38)
        .grayscale(player.appearance.artworkTreatment == .monochrome ? 1 : 0)
    } else if player.appearance.artworkTreatment == .gradient {
      RoundedRectangle(cornerRadius: 9).fill(
        LinearGradient(
          colors: [.indigo, .purple, .orange], startPoint: .topLeading,
          endPoint: .bottomTrailing)
      )
      .frame(width: 38, height: 38).overlay { Image(systemName: "music.note") }
    } else {
      Image(systemName: "music.note").font(.title3).frame(width: 38, height: 38)
        .background(.white.opacity(0.11), in: .rect(cornerRadius: 9))
    }
  }

  private var music: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 4) {
        paneButton(
          player.contentLabel ?? (player.isPlaying ? "正在播放" : "已暂停"),
          symbol: "waveform", choice: .player)
        if !player.playbackRates.isEmpty {
          MediaPlaybackRateMenu(player: player, onAction: actions.onMediaAction)
            .frame(width: 46)
        }
      }
      HStack(spacing: 9) {
        if let source = player.sourceBundleIdentifier {
          Button {
            actions.onMediaAction(.openPlayer(bundleIdentifier: source))
          } label: {
            pairedArtwork
          }
          .buttonStyle(SurfacePressButtonStyle())
          .disabled(!player.areControlsEnabled)
          .help(player.openPlayerLabel).accessibilityLabel(player.openPlayerLabel)
          .accessibilityIdentifier("media.pair.openPlayer")
        } else {
          pairedArtwork
        }
        VStack(alignment: .leading, spacing: 2) {
          MediaScrollingLabel(text: player.title, enabled: player.appearance.scrollsLongTitles)
            .font(.system(size: 13, weight: .semibold))
          MediaScrollingLabel(
            text: player.detailedSubtitle, enabled: player.appearance.scrollsLongTitles
          )
          .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
        }.lineLimit(1)
      }
      Spacer(minLength: 0)
      if player.progressFraction != nil {
        TimelineView(.animation(minimumInterval: 1, paused: !player.isPlaying)) { tick in
          let fraction = player.resolvedProgressFraction(at: tick.date) ?? 0
          GeometryReader { geometry in
            ZStack(alignment: .leading) {
              Capsule().fill(.white.opacity(0.22))
              Capsule().fill(.white.opacity(0.86))
                .frame(width: geometry.size.width * fraction)
            }
            .frame(height: 3.5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
              DragGesture(minimumDistance: 0)
                .onEnded { drag in
                  guard player.canSeek, media.areControlsEnabled,
                    let duration = player.duration, geometry.size.width > 0
                  else { return }
                  let ratio = min(1, max(0, drag.location.x / geometry.size.width))
                  actions.onMediaAction(.seek(to: duration * ratio))
                })
          }
          .frame(height: 12)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("播放进度")
          .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
        }
      }
      HStack(spacing: 2) {
        ForEach(Array(player.primaryActions.enumerated()), id: \.offset) { _, action in
          if action == .togglePlayPause && player.interval(forward: false) != nil {
            MediaJumpControl(
              player: player, forward: false, onAction: actions.onMediaAction, size: 15)
          }
          Button {
            actions.onMediaAction(action)
          } label: {
            Image(
              systemName: action == .previous
                ? "backward.fill"
                : action == .next ? "forward.fill" : player.isPlaying ? "pause.fill" : "play.fill"
            )
            .font(.system(size: action == .togglePlayPause ? 18 : 14, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
          }
          .accessibilityLabel(
            action == .previous
              ? (player.metadata.kind.usesTimeJumps ? "上一集" : "上一首")
              : action == .next
                ? (player.metadata.kind.usesTimeJumps ? "下一集" : "下一首")
                : player.isPlaying ? "暂停" : "播放"
          )
          .accessibilityIdentifier(
            action == .togglePlayPause
              ? "media.action.playPause"
              : action == .previous ? "media.action.previous" : "media.action.next")
          if action == .togglePlayPause && player.interval(forward: true) != nil {
            MediaJumpControl(
              player: player, forward: true, onAction: actions.onMediaAction, size: 15)
          }
        }
      }
      .buttonStyle(SurfacePressButtonStyle())
      .disabled(!media.areControlsEnabled)
    }
    .padding(.leading, style.isAttached ? 30 : 18)
    .padding(.trailing, 17)
  }

  private var schedule: some View {
    VStack(alignment: .leading, spacing: 7) {
      paneButton("日历", symbol: "calendar", choice: .calendar)
      if let event = calendar.state.events.first {
        let accent = render.preferences.useCalendarColor ? event.color : .orange
        Button {
          actions.onOpenCalendar(event)
        } label: {
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text(event.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("在日历中打开，\(event.title)")
        .accessibilityIdentifier("island.pair.event")
        if event.isAllDay {
          Text("全天").font(.caption).foregroundStyle(.white.opacity(0.7))
        } else {
          CalendarEventClock(event: event, accent: accent)
        }
        Spacer(minLength: 0)
        if let meeting = event.meeting {
          Button {
            actions.onJoinMeeting(event)
          } label: {
            Label("加入 \(meeting.provider)", systemImage: "video.fill")
              .font(.caption.bold()).lineLimit(1)
              .padding(.horizontal, 10).frame(height: 27)
              .background(accent.opacity(0.25), in: Capsule())
          }
          .buttonStyle(SurfacePressButtonStyle())
          .accessibilityIdentifier("island.pair.join")
        } else {
          Button("在日历中打开") { actions.onOpenCalendar(event) }
            .font(.caption).buttonStyle(.plain).frame(minHeight: 26)
        }
      } else {
        Spacer(minLength: 0)
        Text("今天").font(.caption).foregroundStyle(.secondary)
        Text(Date.now, format: .dateTime.month().day().weekday()).font(.headline)
        Text(render.weather ?? "接下来没有日程").font(.caption).foregroundStyle(.white.opacity(0.65))
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 17)
    .padding(.trailing, style.isAttached ? 30 : 18)
  }

  private func paneButton(_ title: String, symbol: String, choice: ExpandedSurfaceChoice)
    -> some View
  {
    Button {
      actions.onSelectExpanded(choice)
    } label: {
      HStack(spacing: 5) {
        Image(systemName: symbol)
        Text(title)
        Spacer()
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10))
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(.white.opacity(0.68))
      .frame(height: 23).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("单独查看\(title)")
  }
}
