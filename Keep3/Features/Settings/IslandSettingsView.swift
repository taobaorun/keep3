import AppKit
import SwiftUI

struct IslandGroup<Content: View>: View {
  let title: String
  let symbol: String
  @ViewBuilder var content: () -> Content
  init(_ title: String, _ symbol: String, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.symbol = symbol
    self.content = content
  }

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 12) { content() }
        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
    } label: {
      Label(title, systemImage: symbol).font(.headline)
    }
  }
}

struct IslandScale: View {
  let label: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  let step: Double
  var unit = "秒"
  var body: some View {
    HStack(spacing: 14) {
      Text(label)
      Slider(value: $value, in: range, step: step)
        .accessibilityLabel(label)
        .accessibilityValue(formatted)
      Text(formatted).monospacedDigit().foregroundStyle(.secondary)
        .frame(minWidth: 62, alignment: .trailing)
    }
  }
  private var formatted: String {
    value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit
  }
}

extension Text {
  var islandHint: some View {
    self.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }
}

struct IslandInteractionSettings: View {
  @ObservedObject var model: IslandPreferences

  var body: some View {
    IslandGroup("停留与点按", "cursorarrow.motionlines") {
      Toggle("悬停后自动展开", isOn: $model.options.expandOnHover)
        .accessibilityIdentifier("island.hover")
      if model.options.expandOnHover {
        IslandScale(label: "等待", value: $model.options.hoverDelay, range: 0...2, step: 0.05)
        Text("移开指针会取消展开。自动展开时，左右两侧不再单独响应悬停。").islandHint
      } else {
        Text("靠近时轻轻抬起，点中央展开。停在左侧查看详情，点右侧控制播放或加入会议。").islandHint
      }
      Toggle("触控板反馈", isOn: $model.options.haptics)
    }
    IslandGroup("双指轻扫", "hand.draw") {
      Toggle("上下轻扫展开或收起", isOn: $model.options.swipeToToggle)
      Toggle("收起时，上扫隐藏活动，下扫找回", isOn: $model.options.swipeToDismiss)
      Toggle("展开后下扫或按鼠标中键切换内容", isOn: $model.options.swipeToCycle)
        .accessibilityIdentifier("island.cycle")
      Toggle("左右轻扫切歌或翻阅重点", isOn: $model.options.swipeToSkip)
      Toggle("横扫方向跟随系统滚动方向", isOn: $model.options.followsNaturalScrolling)
        .disabled(!model.options.swipeToSkip)
      Text("越线时会给出反馈。松手前往回滑可以取消，松手后只执行一次。键盘方向键不受这些开关影响。").islandHint
    }
    IslandGroup("展开内容", "rectangle.split.2x1") {
      Picker("音乐与日程双栏", selection: $model.options.pairing) {
        Text("自动").tag(IslandPairing.automatic)
        Text("可用时始终显示").tag(IslandPairing.always)
        Text("关闭").tag(IslandPairing.off)
      }.accessibilityIdentifier("island.pairing")
      Text("自动模式在播放音乐且有即将开始或进行中的日程时生效。点双栏标题可单独查看。").islandHint
      Picker("空闲时优先显示", selection: $model.options.restingChoice) {
        Text("重点").tag(IslandRestingChoice.priorities)
        Text("上次选择").tag(IslandRestingChoice.recent)
        Text("播放器").tag(IslandRestingChoice.player)
        Text("日历").tag(IslandRestingChoice.calendar)
        if model.options.pairing != .off { Text("播放与日程").tag(IslandRestingChoice.pair) }
      }
      Toggle("有新活动时也保持此选择", isOn: $model.options.pinRestingChoice)
      Text("只在内容可用时生效。你主动选择的内容优先。").islandHint
    }
  }
}

struct IslandDisplaySettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var displays = IslandDisplay.current()
  var body: some View {
    IslandGroup("放置位置", "display.2") {
      Picker("显示器", selection: $model.options.displayMode) {
        Text("主显示器").tag(IslandDisplayMode.primary)
        Text("内建显示器").tag(IslandDisplayMode.builtIn)
        Text("所有显示器").tag(IslandDisplayMode.all)
        Text("指定显示器").tag(IslandDisplayMode.selected)
      }.accessibilityIdentifier("island.display")
      if model.options.displayMode == .selected {
        Picker("指定显示器", selection: $model.options.displayUUID) {
          if !displays.contains(where: { $0.id == model.options.displayUUID }) {
            Text("选择显示器").tag(model.options.displayUUID)
          }
          ForEach(displays, id: \.id) { display in Text(display.name).tag(display.id) }
        }
        Text("断开时暂用主显示器，重新连接后自动恢复。").islandHint
      }
      Toggle("在无刘海屏幕模拟刘海", isOn: $model.options.simulatedNotch)
      DisclosureGroup("微调刘海边缘") {
        VStack(spacing: 10) {
          IslandScale(
            label: "加宽", value: $model.options.extraWidth, range: 0...48, step: 1, unit: "pt")
          IslandScale(
            label: "加高", value: $model.options.extraHeight, range: 0...10, step: 0.5, unit: "pt")
        }.padding(.top, 7)
      }
      Toggle("增强轮廓对比度", isOn: $model.options.contrastOutline)
      Toggle("展开时柔化周围背景", isOn: $model.options.progressiveBlur)
    }
    .onReceive(
      NotificationCenter.default.publisher(
        for: NSApplication.didChangeScreenParametersNotification)
    ) { _ in displays = IslandDisplay.current() }
    IslandGroup("自动隐藏", "eye.slash") {
      Toggle("全屏应用", isOn: $model.options.hideInFullscreen)
      Toggle("调度中心", isOn: $model.options.hideInMissionControl)
      Toggle("游戏在前台时", isOn: $model.options.hideInGames)
      Toggle("请求从屏幕捕获中隐藏", isOn: $model.options.hideInCapture)
      Text("游戏和全屏识别取决于应用与系统提供的信息。部分录屏工具可能忽略隐藏请求，分享前请先确认画面。").islandHint
    }
  }
}

struct IslandSystemSettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var preview: IslandNotice = .volume(level: 62, muted: false)

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(spacing: 13) {
        SurfacePreviewFrame(
          display: nil,
          metrics: SurfaceMetrics(
            compactSize: CGSize(width: 292, height: preview.deviceName == nil ? 36 : 52),
            expandedSize: CGSize(width: 350, height: 171), floatingTopSpacing: 7)
        ) { style, size in
          IslandNoticeView(notice: preview, style: style, size: size, onOpen: {})
            .environment(\.islandOptions, .init(preferences: model.options))
        }
        .accessibilityLabel("提示预览，\(preview.label) \(preview.detail)")
        HStack {
          demo("音量", .volume(level: 62, muted: false))
          demo("亮度", .brightness(78))
          demo("充电", .charging(43))
          demo("耳机", .connected("无线耳机"))
          demo("专注", .focus(true))
        }
        Text("点按可在屏幕顶部试看，不改变系统设置。").islandHint
      }
      IslandGroup("音量与亮度", "slider.horizontal.3") {
        Toggle("显示系统音量变化", isOn: $model.options.notifyVolume)
          .accessibilityIdentifier("island.volume")
        Toggle("显示内建屏幕亮度变化", isOn: $model.options.notifyBrightness)
          .accessibilityIdentifier("island.brightness")
        if model.options.notifyBrightness && !model.brightnessAvailable {
          Text("当前屏幕未报告亮度。Keep3 将保留系统的调节方式。").islandHint
        }
        if model.options.notifyBrightness || model.options.notifyVolume {
          Toggle("由 Keep3 处理对应的调节键", isOn: $model.options.replaceSystemHUD)
          if model.options.replaceSystemHUD && !model.handlesKeys {
            Text("需要在系统设置中允许辅助功能。当前仍由 macOS 处理按键。").islandHint
            Button("打开辅助功能隐私设置") {
              if let url = URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
              {
                NSWorkspace.shared.open(url)
              }
            }
          }
          Text("关闭接管时，macOS 仍会显示自己的提示。接管仅在设备支持且顶部可用时生效。").islandHint
        }
        IslandGaugeSettings(model: model)
      }
      IslandFocusSettings(model: model)
    }
  }

  private func demo(_ title: String, _ notice: IslandNotice) -> some View {
    Button(title) {
      preview = notice
      model.onPreview?(notice)
    }
    .help("试看\(title)提示")
    .accessibilityIdentifier("island.preview." + notice.symbol)
  }
}

struct IslandPlaybackSettings: View {
  @ObservedObject var model: IslandPreferences
  @ObservedObject var media: MediaPreferences
  var body: some View {
    IslandGroup("实时反馈", "waveform.path") {
      Toggle("跟随当前播放器的真实声音", isOn: $model.options.useLiveAudio)
        .disabled(!media.showsWaveform || !media.isMediaFirstEnabled)
        .accessibilityIdentifier("island.audio")
      Text("需要 macOS 14.2 及系统音频权限。只在播放器可见且播放时分析其输出，不读取麦克风、不录音、不上传。不支持的来源沿用模拟波形。").islandHint
      if model.options.useLiveAudio, let status = model.audioStatus {
        Text(status).islandHint
      }
      Divider()
      Toggle("展开时显示系统音量滑块", isOn: $model.options.showOutputSlider)
      Text("仅在音频输出设备支持调节时显示。").islandHint
    }
  }
}

struct IslandCalendarSettings: View {
  @ObservedObject var model: IslandPreferences
  @ObservedObject var coordinator: CalendarSessionCoordinator

  var body: some View {
    IslandGroup("日程速览", "calendar.badge.clock") {
      Toggle("展开灵动岛时优先显示月历", isOn: $model.options.showMonth)
        .accessibilityIdentifier("island.showMonth")
      Toggle("在月历日期下标记日程", isOn: $model.options.calendarIndicators)
        .accessibilityIdentifier("island.calendarIndicators")
      Toggle("使用日历颜色", isOn: $model.options.useCalendarColor)
      Toggle("速览显示正在进行的日程", isOn: $model.options.showOngoing)
      Toggle("日程开始前提醒", isOn: $model.options.calendarPeek)
        .accessibilityIdentifier("island.calendarPeek")
      Toggle("日程开始时提醒", isOn: $model.options.calendarAtStart)
        .accessibilityIdentifier("island.calendarAtStart")
      IslandScale(
        label: "提前显示", value: $model.options.calendarLeadMinutes, range: 0...60,
        step: 5, unit: "分钟")
      if model.options.calendarPeek && model.options.calendarLeadMinutes == 0 {
        Text("提前时间为 0 时，仅“日程开始时提醒”生效。").islandHint
      }
      if model.options.calendarPeek || model.options.calendarAtStart {
        IslandScale(
          label: "预览停留", value: $model.options.calendarPeekDuration, range: 1...10, step: 0.5)
      }
      if !coordinator.sources.isEmpty {
        Divider()
        Text("日历来源").font(.caption).foregroundStyle(.secondary)
        ForEach(coordinator.sources) { source in
          Picker(
            source.name,
            selection: Binding(
              get: { model.options.calendarVisibility[source.id] ?? .both },
              set: { model.options.calendarVisibility[source.id] = $0 })
          ) {
            ForEach(CalendarVisibility.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
          }
        }
      }
    }
    IslandGroup("出发提醒", "figure.walk") {
      Toggle("为有地点的线下日程提示出发", isOn: $model.options.departureReminder)
      if model.options.departureReminder {
        Toggle("根据路线估算路程", isOn: $model.options.estimateTravel)
        if model.options.estimateTravel {
          Picker("出行方式", selection: $model.options.transport) {
            Text("驾车").tag(IslandTransport.drive)
            Text("步行").tag(IslandTransport.walk)
            Text("公共交通").tag(IslandTransport.transit)
          }
          .pickerStyle(.segmented)
          Text("仅当日程含地图坐标时，使用定位服务和 Apple 地图计算路程。定位或路线不可用时采用下方预留时间。").islandHint
          if let route = model.routeStatus { Text(route).islandHint }
        }
        IslandScale(
          label: "预留路程", value: $model.options.travelMinutes, range: 0...180, step: 5,
          unit: "分钟")
        IslandScale(
          label: "额外准备", value: $model.options.departureBufferMinutes, range: 0...60,
          step: 5, unit: "分钟")
        IslandScale(label: "停留时长", value: $model.options.departureDuration, range: 2...15, step: 1)
      }
    }
  }
}

struct IslandLockSettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var city = ""
  @State private var bright = false
  @State private var simulation: IslandLockTrackFeed?
  @State private var consent: Consent?

  private enum Consent: String, Identifiable {
    case media, volume
    var id: Self { self }
    var title: String { self == .media ? "允许在锁屏时控制播放？" : "允许在锁屏时调节系统音量？" }
    var message: String {
      switch self {
      case .media: "任何靠近 Mac 的人都能暂停、继续、切歌或拖动进度。只控制锁定前正在播放的来源。关闭播放器或锁屏组件会撤销授权。"
      case .volume: "任何靠近 Mac 的人都能调整当前输出设备的音量，也可能取消静音。此授权与桌面音量滑块相互独立。"
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      IslandGroup("锁屏组件", "lock") {
        HStack {
          Toggle("锁屏时显示组件", isOn: $model.options.lockWidgets)
            .accessibilityIdentifier("island.lock")
          Spacer()
          Button("试看锁屏效果") { model.onPreviewLock?() }
            .accessibilityIdentifier("island.previewLock")
        }
        Text("试看使用示例数据，4 秒后收起。试用播放控制会延长试看，不影响音乐和音量。真实锁屏不显示重点或日程标题。").islandHint
        Text("开启后会在本机估算可用桌面壁纸的亮度，自动调整文字对比度。不截取屏幕，也不保存壁纸或路径。").islandHint
        if model.options.lockWidgets, let status = model.lockStatus {
          Text(status).islandHint.accessibilityIdentifier("island.lockStatus")
        }
        Picker("音乐卡片材质", selection: $model.options.lockMaterial) {
          ForEach(IslandLockMaterial.allCases, id: \.self) { item in
            Text(item.title).tag(item)
          }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("island.lock.material")
        IslandLockExample(
          material: model.options.lockMaterial, bright: bright,
          feed: simulation,
          items: model.options.lockWidgets
            ? IslandLockSummary.demo(options: model.options).items : nil
        )
        .accessibilityLabel("锁屏样式示例，\(model.options.lockMaterial.title)")
        HStack {
          Button {
            bright.toggle()
          } label: {
            Label(bright ? "深色背景" : "浅色背景", systemImage: bright ? "moon" : "sun.max")
          }
          Spacer()
          Text("仅示例").islandHint
          Button(simulation == nil ? "试用播放控制" : "收起控制") {
            simulation =
              simulation == nil
              ? .demo(IslandLockSummary.demo(options: model.options).playback ?? .demo()) : nil
          }
          .accessibilityIdentifier("island.lock.sample")
        }
      }
      if model.options.lockWidgets {
        musicSettings
        statusSettings
        displaySettings
        noticeSettings
      }
      IslandGroup("锁屏音效", "speaker.wave.2") {
        soundRow(.lock, isOn: $model.options.lockSound)
        soundRow(.unlock, isOn: $model.options.unlockSound)
        Text("随锁屏组件生效。试听只播放一次，不会锁定屏幕或更改系统音量。").islandHint
      }
      IslandGroup("空闲日天气", "cloud.sun") {
        Toggle("没有日程时显示天气", isOn: $model.options.weatherEnabled)
          .accessibilityIdentifier("island.weather")
        if model.options.weatherEnabled {
          Picker("天气位置", selection: $model.options.automaticWeatherLocation) {
            Text("手动城市").tag(false)
            Text("自动定位").tag(true)
          }.pickerStyle(.segmented)
            .accessibilityIdentifier("weather.source")
          if model.options.automaticWeatherLocation {
            HStack {
              Text("使用附近天气，每 30 分钟刷新。").islandHint
              Spacer()
              Button("刷新") { model.onRetryWeather?() }
            }
          } else {
            HStack {
              TextField("输入城市名", text: $city).textFieldStyle(.roundedBorder)
                .onSubmit { saveCity() }
              Button("应用") { saveCity() }.disabled(city.isEmpty)
            }
          }
          Picker("显示", selection: $model.options.weatherStyle) {
            Text("当前天气").tag(IslandWeatherStyle.current)
            Text("日出日落").tag(IslandWeatherStyle.daylight)
            Text("降水概率").tag(IslandWeatherStyle.rain)
          }.pickerStyle(.segmented)
          if let status = model.weatherStatus { Text(status).islandHint }
        }
        Text("手动模式发送城市名和匹配的城市坐标。自动模式需定位授权，仅向 Open-Meteo 发送四舍五入到 0.1° 的经纬度，不保存位置或上传日程。").islandHint
        if let url = URL(string: "https://open-meteo.com/") {
          Link("天气数据来自 Open-Meteo", destination: url).font(.caption)
        }
      }
    }
    .onAppear { city = model.options.weatherCity }
    .alert(item: $consent) { item in
      Alert(
        title: Text(item.title), message: Text(item.message),
        primaryButton: .default(Text("允许")) {
          guard model.options.lockWidgets, model.options.lockPlayer,
            !IslandLockPlacement.currentSessionLocked
          else { return }
          if item == .media { model.options.lockControls = true }
          if item == .volume, model.options.lockControls { model.options.lockVolume = true }
        }, secondaryButton: .cancel(Text("取消")))
    }
  }

  private func permission(_ type: Consent) -> Binding<Bool> {
    Binding(
      get: { type == .media ? model.options.lockControls : model.options.lockVolume },
      set: { enabled in
        if enabled {
          consent = type
        } else if type == .media {
          model.options.lockControls = false
        } else {
          model.options.lockVolume = false
        }
      })
  }

  private var musicSettings: some View {
    IslandGroup("音乐卡片", "music.note") {
      Toggle("显示正在播放的曲名和进度", isOn: $model.options.lockPlayer)
        .accessibilityIdentifier("island.lock.player")
      Toggle("同时显示封面与歌手", isOn: $model.options.lockArtwork)
        .disabled(!model.options.lockPlayer)
        .accessibilityIdentifier("island.lock.artwork")
      Text("仅跟随锁定前正在播放的来源。旁人也能看到所选内容，默认只能查看。").islandHint
      if model.options.lockPlayer {
        Divider()
        Toggle("允许锁屏控制播放和进度", isOn: permission(.media))
          .accessibilityIdentifier("island.lock.controls")
        if model.options.lockControls {
          Toggle("允许调节系统音量", isOn: permission(.volume))
            .accessibilityIdentifier("island.lock.volume")
          Text("仅在播放器和输出设备支持时可用。若 macOS 限制点击，可使用键盘或耳机的媒体键。").islandHint
        }
        Picker("暂停或播完后隐藏卡片", selection: $model.options.lockPauseSeconds) {
          Text("不自动隐藏").tag(0)
          Text("15 秒").tag(15)
          ForEach([1, 5, 15], id: \.self) { Text("\($0) 分钟").tag($0 * 60) }
        }
        .accessibilityIdentifier("island.lock.timeout")
        DisclosureGroup("调整卡片位置") {
          HStack(spacing: 15) {
            IslandLockPositionPreview(options: model.options)
              .frame(width: 142, height: 100)
            VStack(alignment: .trailing, spacing: 9) {
              IslandScale(
                label: "水平", value: $model.options.lockPlayerX,
                range: -320...320, step: 4, unit: "pt")
              IslandScale(
                label: "垂直", value: $model.options.lockPlayerY,
                range: -240...240, step: 4, unit: "pt")
              Button("复位") {
                model.options.lockPlayerX = 0
                model.options.lockPlayerY = 0
              }
              .disabled(model.options.lockPlayerX == 0 && model.options.lockPlayerY == 0)
              .accessibilityIdentifier("island.lock.resetPosition")
            }
          }.padding(.top, 8)
          Text("预览所选的第一块屏幕。正值向右或向上移动，靠近时钟和登录区域时会自动限位。").islandHint
        }
      }
    }
  }

  private var statusSettings: some View {
    IslandGroup("顶部与状态栏", "rectangle.topthird.inset.filled") {
      Toggle("锁定和解锁时显示锁形动画", isOn: $model.options.lockGlyph)
        .accessibilityIdentifier("island.lock.glyph")
      Divider()
      Text("用箭头调整从左到右的顺序。没有数据的项目会自动隐藏。").islandHint
      let items = IslandLockSummary.demo(options: model.options).items.filter { $0.field != nil }
      if !items.isEmpty {
        IslandLockStatusRow(items: items)
          .frame(maxWidth: .infinity)
          .accessibilityHidden(true)
      }
      ForEach(model.options.lockFields, id: \.self) { field in
        HStack {
          Toggle(field.title, isOn: $model.options[dynamicMember: field.setting])
            .disabled(field == .weather && !model.options.weatherEnabled)
            .accessibilityIdentifier("island.lock.field.\(field.rawValue)")
          Spacer()
          moveButton(field, delta: -1)
          moveButton(field, delta: 1)
        }
      }
      if !model.options.weatherEnabled {
        Text("先在下方启用天气并设置城市，即可选择锁屏天气。").islandHint
      }
    }
  }

  private func moveButton(_ field: IslandLockField, delta: Int) -> some View {
    Button {
      model.options.moveLockField(field, by: delta)
    } label: {
      Image(systemName: delta < 0 ? "chevron.up" : "chevron.down")
        .frame(width: 18, height: 16)
    }
    .buttonStyle(.borderless)
    .accessibilityLabel((delta < 0 ? "前移" : "后移") + field.title)
    .disabled((delta < 0 ? model.options.lockFields.first : model.options.lockFields.last) == field)
  }

  private var displaySettings: some View {
    IslandGroup("显示与节能", "display") {
      Picker("锁定后保持屏幕常亮", selection: $model.options.lockAwakeMinutes) {
        Text("跟随系统").tag(0)
        ForEach([1, 5, 10, 15, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
      }.accessibilityIdentifier("island.lock.awake")
      Text("每次锁屏最多 30 分钟，解锁、休眠或进入屏保后结束。保持常亮会增加耗电，合盖与系统电源策略仍然生效。").islandHint
      Toggle("已锁定时在屏幕保护程序上显示", isOn: $model.options.lockScreenSaver)
        .accessibilityIdentifier("island.lock.saver")
      Text("屏保期间仅显示已选信息，暂停控制和提示。部分系统或屏保可能遮挡组件。").islandHint
    }
  }

  private var noticeSettings: some View {
    IslandGroup("锁屏时的提示", "bell") {
      HStack {
        Toggle("电源与低电量", isOn: $model.options.lockNoticePower)
        Toggle("耳机", isOn: $model.options.lockNoticeDevices)
        Toggle("专注模式", isOn: $model.options.lockNoticeFocus)
      }
      HStack {
        Toggle("音量", isOn: $model.options.lockNoticeVolume)
        Toggle("亮度", isOn: $model.options.lockNoticeBrightness)
      }
      Text("只显示所选变化，沿用专注过滤和提示时长。调节键仍由系统处理。").islandHint
      if model.options.lockNoticeDevices {
        Text("读取已连接音频设备的名称和电量。仅勾选状态栏的设备名称后才会显示名称。").islandHint
      }
    }
  }

  private func soundRow(_ cue: IslandLockCue, isOn: Binding<Bool>) -> some View {
    HStack {
      Toggle(cue.title, isOn: isOn)
        .disabled(!model.options.lockWidgets)
        .accessibilityIdentifier("island.lock.sound.\(cue.rawValue)")
      Spacer()
      Button {
        model.onPreviewLockSound?(cue)
      } label: {
        Label("试听", systemImage: "play.fill")
      }
      .accessibilityLabel("试听" + cue.title)
      .accessibilityIdentifier("island.lock.listen.\(cue.rawValue)")
    }
  }

  private func saveCity() {
    city = String(city.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    model.options.weatherCity = city
  }
}

private struct IslandLockPositionPreview: View {
  let options: IslandOptions
  @State private var displays = IslandDisplay.current()

  var body: some View {
    GeometryReader { proxy in
      if let display = IslandDisplay.selected(displays, options: options).first {
        let screen = display.descriptor.frame
        let layout = IslandLockLayout(
          display: display, summary: .demo(options: options), options: options, preview: false)
        let ratio = min(
          proxy.size.width / max(1, screen.width), proxy.size.height / max(1, screen.height))
        ZStack {
          RoundedRectangle(cornerRadius: 7)
            .fill(
              LinearGradient(
                colors: [.indigo, .purple.opacity(0.7)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
          Image(systemName: "clock").font(.caption2)
            .position(x: screen.width * ratio / 2, y: screen.height * ratio * 0.135)
          if let status = layout.status {
            Capsule().fill(.white.opacity(0.6))
              .frame(width: status.width * ratio / 2, height: 3)
              .position(x: screen.width * ratio / 2, y: (screen.maxY - status.midY) * ratio)
          }
          if let card = layout.player {
            RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.55))
              .frame(width: card.width * ratio, height: card.height * ratio)
              .overlay { Image(systemName: "music.note").font(.system(size: 8)) }
              .position(x: (card.midX - screen.minX) * ratio, y: (screen.maxY - card.midY) * ratio)
          }
        }
        .foregroundStyle(.white)
        .frame(width: screen.width * ratio, height: screen.height * ratio)
        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
      }
    }
    .accessibilityHidden(true)
    .onReceive(
      NotificationCenter.default.publisher(
        for: NSApplication.didChangeScreenParametersNotification)
    ) { _ in displays = IslandDisplay.current() }
  }
}
