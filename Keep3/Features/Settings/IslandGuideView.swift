import AppKit
import ApplicationServices
import CoreBluetooth
import CoreLocation
import EventKit
import SwiftUI

struct IslandPractice: Equatable {
  enum Step: Int, CaseIterable {
    case open, skip, collapse, cycle
    var title: String {
      switch self {
      case .open: "点按中央，展开播放器"
      case .skip: "左右轻扫，切换歌曲"
      case .collapse: "向上轻扫，收起面板"
      case .cycle: "先展开，再向下轻扫切换内容"
      }
    }
    var icon: String {
      switch self {
      case .open: "hand.tap"
      case .skip: "arrow.left.and.right"
      case .collapse: "arrow.up"
      case .cycle: "arrow.down"
      }
    }
  }
  var step = Step.open
  var expanded = false
  var calendar = false
  var track = 0
  var completed = false
  var song: String { ["沿海公路", "鸢尾花", "晚风"][track] }

  mutating func action(_ direction: Step, reverse: Bool = false) {
    switch direction {
    case .open:
      expanded.toggle()
      if expanded && step == .open { step = .skip }
    case .skip:
      calendar = false
      track = (track + (reverse ? 2 : 1)) % 3
      if step == .skip { step = expanded ? .collapse : .cycle }
    case .collapse:
      expanded = false
      if step == .collapse { step = .cycle }
    case .cycle:
      if expanded {
        calendar.toggle()
        if step == .cycle { completed = true }
      } else {
        expanded = true
      }
    }
  }
}

private struct IslandPracticeInput: NSViewRepresentable {
  let perform: (IslandPractice.Step, Bool) -> Void
  func makeNSView(context: Context) -> Input {
    let view = Input()
    view.perform = perform
    return view
  }
  func updateNSView(_ view: Input, context: Context) { view.perform = perform }

  final class Input: NSView {
    var perform: ((IslandPractice.Step, Bool) -> Void)?
    private var origin = NSPoint.zero
    private var delta = NSPoint.zero
    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) { origin = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
      let here = event.locationInWindow
      evaluate(here.x - origin.x, here.y - origin.y, click: true)
    }
    override func otherMouseDown(with event: NSEvent) {
      if event.buttonNumber == 2 { perform?(.cycle, false) }
    }
    override func scrollWheel(with event: NSEvent) {
      guard event.hasPreciseScrollingDeltas else {
        super.scrollWheel(with: event)
        return
      }
      guard event.momentumPhase.isEmpty else { return }
      if event.phase.contains(.began) { delta = .zero }
      if event.phase.contains(.cancelled) {
        delta = .zero
        return
      }
      delta.x += event.scrollingDeltaX
      delta.y -= event.scrollingDeltaY
      if event.phase.contains(.ended) {
        evaluate(delta.x, delta.y, click: false)
        delta = .zero
      }
    }
    private func evaluate(_ x: CGFloat, _ y: CGFloat, click: Bool) {
      if max(abs(x), abs(y)) < 12 {
        if click { perform?(.open, false) }
      } else if abs(x) > abs(y) {
        perform?(.skip, x > 0)
      } else {
        perform?(y > 0 ? .collapse : .cycle, false)
      }
    }
  }
}

struct IslandGuideView: View {
  @ObservedObject var model: IslandPreferences
  var firstRun = false
  let navigate: (SettingsCategory) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var demo = IslandPractice()

  private func act(_ step: IslandPractice.Step, reverse: Bool = false) {
    withAnimation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.86)) {
      demo.action(step, reverse: reverse)
    }
  }

  private var practice: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        if demo.calendar {
          Image(systemName: "calendar").font(.system(size: 22)).foregroundStyle(.orange)
        } else {
          Image(["CardCoast", "CardSummit", "CardForest"][demo.track])
            .resizable().scaledToFill()
            .frame(width: demo.expanded ? 44 : 23, height: demo.expanded ? 44 : 23)
            .clipShape(RoundedRectangle(cornerRadius: demo.expanded ? 10 : 5, style: .continuous))
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(demo.calendar ? "项目讨论" : demo.song).font(
            .system(size: demo.expanded ? 16 : 12, weight: .semibold))
          if demo.expanded {
            Text(demo.calendar ? "10:30 – 11:00  ·  线上" : "七月乐队").font(.callout).foregroundStyle(
              .secondary)
          }
        }.lineLimit(1)
        Spacer()
        if demo.calendar {
          Text("5 分钟").font(.caption).foregroundStyle(.orange)
        } else {
          MediaWaveformView(
            seed: "demo", isPlaying: !reduced, accent: .init(red: 0.44, green: 0.9, blue: 0.81))
        }
      }
      if demo.expanded {
        if demo.calendar {
          HStack {
            Label("加入会议", systemImage: "video.fill")
            Spacer()
            Text("查看日程")
          }.font(.callout).foregroundStyle(.secondary).padding(.top, 18)
        } else {
          ProgressView(value: 0.36).tint(.white).padding(.vertical, 10)
          HStack(spacing: 46) {
            Image(systemName: "backward.fill")
            Image(systemName: "pause.fill")
            Image(systemName: "forward.fill")
          }.font(.system(size: 17, weight: .medium))
        }
      }
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 18).padding(.vertical, demo.expanded ? 17 : 9)
    .frame(width: demo.expanded ? 306 : 238)
    .background(
      .black, in: RoundedRectangle(cornerRadius: demo.expanded ? 27 : 21, style: .continuous)
    )
    .contentShape(Rectangle())
    .overlay { IslandPracticeInput { step, reverse in act(step, reverse: reverse) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(demo.completed ? "已完成手势练习" : demo.step.title)
    .accessibilityIdentifier("guide.demo")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { act(.open) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      ZStack {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(
            LinearGradient(
              colors: [
                Color(red: 0.17, green: 0.28, blue: 0.34),
                Color(red: 0.26, green: 0.37, blue: 0.42),
                Color(red: 0.68, green: 0.49, blue: 0.38),
              ], startPoint: .topLeading, endPoint: .bottomTrailing))
        VStack(spacing: 10) {
          Text("手势练习  ·  示例内容").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.85))
          practice.frame(height: 144)
          Label(
            demo.completed ? "练习完成" : demo.step.title,
            systemImage: demo.completed ? "checkmark.circle.fill" : demo.step.icon
          )
          .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
          .accessibilityIdentifier("guide.instruction")
        }
      }.frame(height: 222)
      HStack(spacing: 9) {
        ForEach(IslandPractice.Step.allCases, id: \.rawValue) { step in
          Button {
            act(step)
          } label: {
            Label(["点按", "横扫", "上扫", "下扫"][step.rawValue], systemImage: step.icon)
          }.accessibilityIdentifier("guide.step.\(step.rawValue)")
        }
        Spacer()
        Button("重试", systemImage: "arrow.counterclockwise") { demo = .init() }.labelStyle(.iconOnly)
      }
      Text("在黑色区域点按、拖动或双指轻扫。展开时下扫轮换音乐和日程，也可以按鼠标中键。上方练习不会控制正在播放的内容。").islandHint
      if firstRun {
        Text("先写下今天的三件重点。需要音乐、日历或锁屏组件时，在设置中按需开启。")
          .font(.callout)
      } else {
        IslandGroup("试一试", "sparkles") {
          guideLink("权限中心", "按需查看日历、蓝牙、音频和定位状态。", .permissions)
          guideLink("交互", "设置悬停等待、隐藏恢复、双栏和自然滚动。", .interaction)
          guideLink("正在播放", "点左侧封面回到来源，点右侧波形暂停或继续。", .media)
          guideLink("日历", "选中日期查看全天安排，关联一件重点。", .calendar)
          guideLink("设备与电量", "预览耳机动画，设置低电量提醒。", .devices)
          guideLink("声音", "试听锁定、解锁和其他提示音。", .sound)
          guideLink("锁屏与天气", "桌面试看组件，选择要公开的信息。", .lockScreen)
        }
      }
    }
  }

  private func guideLink(_ title: String, _ detail: String, _ category: SettingsCategory)
    -> some View
  {
    Button {
      navigate(category)
    } label: {
      HStack(spacing: 11) {
        Image(systemName: category.symbol).frame(width: 24).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.body.weight(.medium))
          Text(detail).islandHint
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("guide." + category.rawValue)
  }
}

struct IslandWelcome: View {
  @ObservedObject var preferences: AppPreferences
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("欢迎使用 Keep3").font(.title.bold())
      IslandGuideView(model: preferences.island, firstRun: true) { _ in }
      HStack {
        Button("稍后练习") { preferences.showsGestureTour = false }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("开始写重点") { preferences.showsGestureTour = false }.keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 520).accessibilityElement(children: .contain)
      .accessibilityIdentifier("guide.welcome")
  }
}

struct IslandPermissionCenter: View {
  @ObservedObject var model: IslandPreferences
  @ObservedObject var media: MediaPreferences
  let navigate: (SettingsCategory) -> Void
  @State private var statuses: [String: String] = [:]
  @State private var refreshID: UInt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("只为要用的功能开启权限。查看此页不会弹出授权请求。").islandHint
      IslandGroup("系统访问", "checkmark.shield") {
        row("日历", "读取你选中的日程。会议关联和日程内容只在本机处理。", statuses["calendar"], .calendar, "Privacy_Calendars")
        Divider()
        row("蓝牙", "用于显示已连接耳机和可用电量。", statuses["bluetooth"], .devices, "Privacy_Bluetooth")
        Divider()
        row(
          "定位", "用于天气和日程出发估算。手动输入城市无需定位。", statuses["location"], .lockScreen,
          "Privacy_LocationServices")
        Divider()
        row(
          "辅助功能", "仅接管音量和亮度调节键时需要。", statuses["accessibility"], .systemAlerts,
          "Privacy_Accessibility")
        Divider()
        row(
          "系统音频", "实时波形只分析当前播放器，不保存音频。",
          model.options.useLiveAudio ? model.audioStatus ?? "等待媒体播放" : "未启用", .media,
          "Privacy_ScreenCapture")
      }
      IslandGroup("专注过滤条件", "moon.fill") {
        row(
          "专注模式", "在系统专注模式中关联 Keep3 并选择类型。", model.activeProfile?.title ?? "当前未生效", .systemAlerts,
          "Focus")
      }
      IslandGroup("自动化", "app.connected.to.app.below.fill") {
        row("播放器与浏览器", "授权取决于目标应用。仅在使用对应操作时请求。", nil, .media, "Privacy_Automation")
        automationStatus
      }
      Button("刷新状态", systemImage: "arrow.clockwise") { refresh() }.accessibilityIdentifier(
        "permissions.refresh")
    }
    .onAppear(perform: refresh)
    .task(id: refreshID) { await checkBrowsers() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in refresh() }
  }

  @ViewBuilder private var automationStatus: some View {
    ForEach(statuses.keys.filter { $0.hasPrefix("app.") }.sorted(), id: \.self) { key in
      LabeledContent(String(key.dropFirst(4)), value: statuses[key] ?? "").font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func row(
    _ name: String, _ detail: String, _ status: String?, _ category: SettingsCategory,
    _ privacy: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(name).font(.body.weight(.semibold))
        Spacer()
        if let status {
          Text(status).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
      }
      Text(detail).islandHint
      HStack {
        Button("配置功能") { navigate(category) }
        Button("系统设置", systemImage: "arrow.up.right") {
          let path =
            privacy == "Focus"
            ? "com.apple.Focus-Settings.extension" : "com.apple.preference.security?" + privacy
          if let url = URL(string: "x-apple.systempreferences:" + path) {
            NSWorkspace.shared.open(url)
          }
        }
      }.controlSize(.small)
    }.accessibilityElement(children: .contain)
  }

  private func checkBrowsers() async {
    let environment = ProcessInfo.processInfo.environment
    guard environment["KEEP3_UI_TEST_STATE_PATH"] == nil,
      environment["XCTestConfigurationFilePath"] == nil
    else { return }
    for target in BrowserPlaybackFocus.supportedBrowsers {
      let key = "app." + target.name
      guard
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleIdentifier) != nil
      else {
        statuses[key] = nil
        continue
      }
      let status = await BrowserPlaybackFocus.permissionStatus(for: target)
      guard !Task.isCancelled else { return }
      statuses[key] = status.notice
    }
    if media.focusesBrowserPlaybackTab {
      statuses["app.Chrome"] =
        PlayingTabRegistration.local?.registered == true ? "已准备本机连接，须启用扩展" : "未配置扩展"
    } else {
      statuses["app.Chrome"] = nil
    }
  }

  private func refresh() {
    refreshID &+= 1
    switch EKEventStore.authorizationStatus(for: .event) {
    case .fullAccess, .authorized: statuses["calendar"] = "允许读取"
    case .notDetermined: statuses["calendar"] = "尚未请求"
    case .writeOnly: statuses["calendar"] = "仅可写入"
    case .denied, .restricted: statuses["calendar"] = "不可读取"
    @unknown default: statuses["calendar"] = "状态未知"
    }
    switch CBManager.authorization {
    case .allowedAlways: statuses["bluetooth"] = "已允许"
    case .notDetermined: statuses["bluetooth"] = "尚未请求"
    case .restricted, .denied: statuses["bluetooth"] = "未允许"
    @unknown default: statuses["bluetooth"] = "状态未知"
    }
    switch CLLocationManager().authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: statuses["location"] = "已允许"
    case .notDetermined: statuses["location"] = "尚未请求"
    case .denied, .restricted: statuses["location"] = "未允许"
    @unknown default: statuses["location"] = "状态未知"
    }
    statuses["accessibility"] = AXIsProcessTrusted() ? "已允许" : "未允许"
  }
}

extension AutomationPermissionOutcome {
  var notice: String {
    switch self {
    case .granted: "已允许"
    case .denied, .revoked: "未允许"
    case .timedOut: "检查超时"
    case .providerNotRunning: "应用未运行，无法检查"
    case .missingScriptingSupport: "不支持或不可用"
    case .notRequested: "尚未请求"
    }
  }
}
