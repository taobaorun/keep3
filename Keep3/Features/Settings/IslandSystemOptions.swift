import SwiftUI

struct IslandGaugeSettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var isVolume = true

  private var selection: Binding<IslandGauge> {
    if isVolume || model.options.linkAdjustments { return $model.options.volumeGauge }
    return $model.options.brightnessGauge
  }

  var body: some View {
    Toggle("音量与亮度使用相同设置", isOn: $model.options.linkAdjustments)
      .accessibilityIdentifier("island.linkAdjustments")
    if !model.options.linkAdjustments {
      Picker("正在调整", selection: $isVolume) {
        Text("音量").tag(true)
        Text("亮度").tag(false)
      }.pickerStyle(.segmented)
        .accessibilityIdentifier("island.gaugeSelection")
    }
    Picker("进度条", selection: selection.style) {
      Text("白色").tag(IslandHUDStyle.white)
      Text("强调色").tag(IslandHUDStyle.accent)
      Text("渐变").tag(IslandHUDStyle.gradient)
      Text("微光").tag(IslandHUDStyle.glow)
    }.pickerStyle(.segmented).accessibilityIdentifier("island.gaugeStyle")
    Picker("响应", selection: selection.response) {
      Text("平滑").tag(IslandHUDResponse.smooth)
      Text("快速").tag(IslandHUDResponse.fast)
      Text("即时").tag(IslandHUDResponse.instant)
    }.pickerStyle(.segmented)
    Toggle("显示数值", isOn: selection.percentage)
    if model.options.linkAdjustments || isVolume {
      Picker("音量标记", selection: $model.options.volumeIcon) {
        Text("当前设备").tag(IslandVolumeIcon.output)
        Text("扬声器").tag(IslandVolumeIcon.speaker)
        Text("分贝").tag(IslandVolumeIcon.decibels)
      }.pickerStyle(.segmented)
      if model.options.volumeIcon == .decibels {
        Text("仅显示设备报告的增益。无分贝读数时显示百分比。").islandHint
      }
    }
    IslandScale(label: "停留时间", value: selection.duration, range: 0.5...5, step: 0.5)
  }
}

struct IslandDeviceSettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var choice = IslandDeviceKind.seal
  @Environment(\.accessibilityReduceMotion) private var reduced

  var body: some View {
    IslandGroup("连接预览", "headphones") {
      HStack(spacing: 18) {
        ZStack {
          RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black)
          if model.options.deviceStyle == .turntable {
            IslandDeviceView(kind: choice, finish: model.options.headphoneFinish, animate: !reduced)
              .frame(width: 100, height: 100).id(choice)
          } else {
            Image(systemName: choice.systemSymbol).font(.system(size: 39)).foregroundStyle(.white)
          }
        }.frame(width: 124, height: 124)
        VStack(alignment: .leading, spacing: 10) {
          Picker("示例", selection: $choice) {
            ForEach(IslandDeviceKind.allCases) { kind in Text(kind.example).tag(kind) }
          }.accessibilityIdentifier("devices.example")
          Picker("外观", selection: $model.options.deviceStyle) {
            Text("立体旋转").tag(IslandDeviceStyle.turntable)
            Text("简洁图标").tag(IslandDeviceStyle.symbol)
          }.pickerStyle(.segmented)
          Button("在顶部试看") { model.onPreviewDevice?(choice, model.options.headphoneFinish) }
            .accessibilityIdentifier("devices.preview")
        }
      }
      if model.options.deviceStyle == .turntable {
        Picker("AirPods Max 配色", selection: $model.options.headphoneFinish) {
          ForEach(IslandHeadphoneFinish.allCases) { finish in
            Text(finish.title).tag(finish)
          }
        }.onChange(of: model.options.headphoneFinish) { _, _ in choice = .band }
        Text("选择「跟随设备」时根据名称匹配配色，无法识别时采用银白色。减少动态效果时使用静态模型。").islandHint
      }
      Text("上方切换的是示例设备。真实连接时只展示系统能够提供的电量。").islandHint
    }
    IslandGroup("音频设备", "airpodspro") {
      Toggle("切换音频输出设备时提示", isOn: $model.options.notifyRoutes)
        .accessibilityIdentifier("devices.routes")
      if let name = model.currentOutput { LabeledContent("当前输出", value: name).lineLimit(1) }
      Toggle("耳机连接和低电量提醒", isOn: $model.options.notifyDevices)
        .accessibilityIdentifier("devices.alerts")
      if model.options.notifyDevices {
        Toggle("分别显示左右耳和充电盒电量", isOn: $model.options.showDeviceCharge)
        IslandScale(
          label: "耳机低电量", value: $model.options.lowDeviceBattery, range: 5...50, step: 5, unit: "%")
        if model.connectedDevices.isEmpty {
          Text("暂未读取到已连接的蓝牙音频设备。").islandHint
        }
        ForEach(Array(model.connectedDevices.enumerated()), id: \.offset) { _, device in
          HStack {
            Label(device.displayName, systemImage: device.kind.systemSymbol).lineLimit(1)
              .truncationMode(.middle)
            Spacer()
            if device.displayLevels.isEmpty {
              Text("未报告电量").foregroundStyle(.secondary)
            } else {
              ForEach(device.displayLevels, id: \.0) { part, level in
                Text("\(part) \(level)%").monospacedDigit()
              }
            }
            Button("在顶部显示") { model.onPreview?(.connected(device.name)) }
              .help("显示这台设备当前上报的电量")
              .accessibilityLabel("在顶部显示" + device.displayName)
              .accessibilityIdentifier("devices.showConnected")
          }.font(.callout)
        }
      }
      Text("耳机提醒仅在你启用后查询已连接设备，不扫描或配对。未报告的电量会留空。").islandHint
      IslandScale(label: "设备提示停留", value: $model.options.alertDuration, range: 1...12, step: 1)
    }
    IslandGroup("Mac 电池", "battery.75percent") {
      if let battery = model.power, let level = battery.level {
        LabeledContent("当前电量", value: "\(level)%")
        if let time = battery.remainingLabel {
          LabeledContent("预计剩余续航", value: time)
        }
      }
      Toggle("接入电源和低电量提醒", isOn: $model.options.notifyBattery)
      if model.options.notifyBattery {
        IslandScale(
          label: "低电量", value: $model.options.lowBattery, range: 5...50, step: 5, unit: "%")
        Toggle("显示电量百分比", isOn: $model.options.showBatteryPercent)
        Toggle("显示系统估算的剩余续航", isOn: $model.options.showBatteryTime)
      }
      Toggle("低电量模式变化", isOn: $model.options.notifyLowPower)
      IslandScale(
        label: "电源提示停留",
        value: Binding(
          get: { model.options.batteryAlertDuration ?? model.options.alertDuration },
          set: { model.options.batteryAlertDuration = $0 }), range: 1...12, step: 1)
    }
  }
}

struct IslandSoundSettings: View {
  @ObservedObject var model: IslandPreferences
  var body: some View {
    IslandGroup("三叩 · 锁屏", "lock.fill") {
      ForEach(IslandLockCue.allCases, id: \.self) { cue in
        HStack {
          Toggle(
            cue.title, isOn: cue == .lock ? $model.options.lockSound : $model.options.unlockSound
          )
          .disabled(!model.options.lockWidgets)
          Spacer()
          Button("试听", systemImage: "play.fill") { model.onPreviewLockSound?(cue) }
            .accessibilityLabel("试听" + cue.title)
        }
      }
      Text("锁定与解锁声音随「锁屏与天气」中的锁屏组件生效。").islandHint
    }
    IslandGroup("日常提示", "waveform") {
      Toggle("提示时播放声音", isOn: $model.options.sound)
        .accessibilityIdentifier("sound.enabled")
      Text("在对应提示出现时播放。每段声音都由 Keep3 在本机合成。试听不会更改音量或打开提醒。").islandHint
      Divider()
      ForEach(IslandChime.allCases) { cue in
        HStack {
          Toggle(cue.title, isOn: toggle(cue)).disabled(!model.options.sound && cue != .hour)
            .accessibilityIdentifier("sound." + cue.id)
          Spacer()
          Button("试听", systemImage: "play.fill") { model.onPreviewChime?(cue) }
            .accessibilityLabel("试听" + cue.title)
            .accessibilityIdentifier("sound.preview." + cue.id)
        }
      }
      Text("整点报时独立开启。已关联的专注模式和锁屏期间不报时。").islandHint
    }
  }
  private func toggle(_ cue: IslandChime) -> Binding<Bool> {
    if cue == .hour { return $model.options.hourlyChime }
    return Binding(
      get: { !model.options.mutedChimes.contains(cue) },
      set: { enable in
        if enable {
          model.options.mutedChimes.remove(cue)
        } else {
          model.options.mutedChimes.insert(cue)
        }
      })
  }
}

struct IslandFocusSettings: View {
  @ObservedObject var model: IslandPreferences
  @State private var selected = IslandFocusProfile.work

  private var rule: Binding<IslandFocusRule> {
    Binding(
      get: { model.options.rule(for: selected) },
      set: { model.options.focusRules[selected.rawValue] = $0 })
  }

  var body: some View {
    IslandGroup("专注模式", "moon.fill") {
      Toggle("显示专注模式变化", isOn: $model.options.notifyFocus)
        .accessibilityIdentifier("focus.notify")
      Toggle("专注时默认用对应图标替代波形", isOn: $model.options.focusInsteadOfWaveform)
      if let profile = model.activeProfile {
        Label("当前 · " + profile.title, systemImage: profile.symbol)
          .foregroundStyle(profile.color)
      }
      Text("在系统设置的「专注模式」中选择一个模式，添加 Keep3 过滤条件，打开「启用专注过滤」并选择专注类型。这里只设置相应规则，不会替你切换系统专注。").islandHint
      HStack {
        Picker("设置规则", selection: $selected) {
          ForEach(IslandFocusProfile.allCases) { p in Label(p.title, systemImage: p.symbol).tag(p) }
        }.accessibilityIdentifier("focus.profile")
        Button("恢复默认") { model.options.focusRules.removeValue(forKey: selected.rawValue) }
          .disabled(model.options.focusRules[selected.rawValue] == nil)
      }
      Toggle("在播放区显示\(selected.title)图标", isOn: rule.showsSymbol)
      Toggle("优先显示当前重点，暂停自动轮播", isOn: rule.prioritizeFocus)
        .accessibilityIdentifier("focus.prioritize")
      Text("手动查看音乐和日程仍然可用。退出该专注后恢复原来的轮播偏好。").islandHint
      Divider()
      Text("在「\(selected.title)」中允许").font(.caption.weight(.semibold))
      Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
        GridRow {
          Toggle("电源提醒", isOn: rule.battery)
          Toggle("设备连接", isOn: rule.devices)
        }
        GridRow {
          Toggle("音量变化", isOn: rule.volume)
          Toggle("亮度变化", isOn: rule.brightness)
        }
        GridRow { Toggle("日程和出发提醒", isOn: rule.calendar).gridCellColumns(2) }
      }
      IslandScale(
        label: "专注提示停留",
        value: Binding(
          get: { model.options.focusAlertDuration ?? model.options.alertDuration },
          set: { model.options.focusAlertDuration = $0 }), range: 1...12, step: 1)
    }
  }
}
