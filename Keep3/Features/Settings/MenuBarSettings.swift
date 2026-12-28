import SwiftUI

struct MenuBarSettings: View {
  @ObservedObject var preferences: IslandPreferences
  @ObservedObject var store: MenuBarStore

  var body: some View {
    MenuBarOptionsView(
      enabled: $preferences.options.collectMenuBar,
      automatic: Binding(get: { store.rules.automatic }, set: { store.setAutomatic($0) }),
      choices: store.choices,
      mode: store.mode,
      accessibility: store.accessibility,
      screenCapture: store.screenCapture,
      unidentifiedControls: store.unidentifiedControls,
      shortcut: store.shortcut, rules: store.rules, pendingKey: store.pendingKey,
      failedIDs: store.failedIDs,
      problem: store.problem, onReorganize: store.reorganize,
      onChange: { choice, enabled in store.setCollected(enabled, for: choice) },
      onAccessibility: {
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
          SystemSettingsPane.accessibility.open()
        }
      },
      onCapture: {
        if !CGRequestScreenCaptureAccess() { SystemSettingsPane.screenCapture.open() }
        store.refreshSettings()
      }
    )
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      if preferences.options.collectMenuBar { store.refreshSettings() }
    }
    .task(id: preferences.options.collectMenuBar) {
      if preferences.options.collectMenuBar { store.refreshSettings() }
    }
  }

}

struct MenuBarOptionsView: View {
  @Binding var enabled: Bool
  @Binding var automatic: Bool
  let choices: [MenuBarChoice]
  let mode: MenuBarStore.Mode
  let accessibility: Bool
  let screenCapture: Bool
  let unidentifiedControls: Bool
  var shortcut: ApplicationShortcutController? = nil
  let rules: MenuBarRules
  let pendingKey: String?
  let failedIDs: Set<CGWindowID>
  var problem: MenuBarMonitor.Problem? = nil
  var onReorganize: (() -> Void)? = nil
  let onChange: (MenuBarChoice, Bool) -> Void
  let onAccessibility: () -> Void
  let onCapture: () -> Void
  @State private var system = false

  private var selection: [MenuBarChoice] { choices.filter { $0.isSystem == system } }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      GroupBox {
        VStack(spacing: 12) {
          HStack(spacing: 12) {
            MenuBarBadge()
            VStack(alignment: .leading, spacing: 3) {
              Text("将图标收进灵动岛").font(.headline)
              if mode != .unavailable {
                Text(enabled ? "⌥ 点按灵动岛直达「应用」。展开后可下滑或按中键轮换。" : "关闭后图标回到菜单栏，已选项目会保留。").islandHint
              }
            }
            Spacer(minLength: 4)
            Toggle("将菜单栏图标收进灵动岛", isOn: $enabled)
              .labelsHidden().toggleStyle(.switch)
              .accessibilityIdentifier("settings.menuBar.enable")
          }
          if enabled && mode != .unavailable {
            if let shortcut, mode == .hidden {
              Divider()
              ApplicationShortcutSetting(controller: shortcut)
            }
            Divider()
            HStack(spacing: 12) {
              Image(systemName: "plus.app")
                .font(.system(size: 19, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 40)
              Text("自动收纳新应用")
              Spacer()
              Toggle("自动收纳新应用", isOn: $automatic)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier("settings.menuBar.automatic")
            }
            .help("只影响之后首次出现的应用，不会改变已有选择。")
          }
        }.padding(8)
      }
      if enabled {
        if let onReorganize, mode == .unavailable || mode == .hidden {
          HStack {
            if mode == .unavailable {
              Label(
                (problem?.message ?? "暂时无法收纳") + "，图标已保留在菜单栏。将自动重试。",
                systemImage: "info.circle")
            } else {
              Label("收纳正常", systemImage: "checkmark.circle")
            }
            Spacer()
            Button("重新整理菜单栏", action: onReorganize)
              .accessibilityIdentifier("settings.menuBar.reorganize")
          }
          .font(.callout).foregroundStyle(.secondary)
        }
        if mode == .checking {
          ProgressView("正在识别菜单栏图标").controlSize(.small)
        } else if mode == .inactive || mode == .waiting {
          Label("灵动岛暂未显示。显示重点或播放音乐后，即可调整图标。", systemImage: "info.circle")
            .font(.callout).foregroundStyle(.secondary)
        } else if mode == .hidden {
          if !accessibility {
            permission(
              symbol: "accessibility", title: "移动图标需要辅助功能权限",
              detail: "可以先调整开关。允许 Keep3 使用辅助功能后，选择会自动生效。",
              action: onAccessibility)
          }
          VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
              Picker("图标类型", selection: $system) {
                Text("应用图标").tag(false)
                Text("系统图标").tag(true)
              }
              .labelsHidden().pickerStyle(.segmented).frame(width: 191)
              .accessibilityIdentifier("settings.menuBar.group")
              Spacer()
              Text("已收纳 \(selection.filter(\.collected).count) / \(selection.count)")
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Text("开启后，图标会移入「应用」。点按图标即可打开对应应用。").islandHint
            GroupBox {
              if selection.isEmpty {
                Text(system ? "暂未发现可调整的系统图标" : "暂未发现应用图标")
                  .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(16)
              } else {
                VStack(spacing: 0) {
                  ForEach(selection) { item in
                    if item.id != selection.first?.id { Divider().padding(.leading, 37) }
                    let desired = rules.desired(item)
                    MenuBarChoiceRow(
                      choice: item, desired: desired,
                      status: .resolve(
                        item, desired: desired, trusted: accessibility, pending: pendingKey,
                        failed: failedIDs),
                      onAccessibility: onAccessibility,
                      onChange: { onChange(item, $0) })
                  }
                }
                .padding(.horizontal, 8)
              }
            }
            if system {
              Text("仅列出可识别的系统图标。时钟和控制中心仍在菜单栏。").islandHint
            }
          }
          if !screenCapture && unidentifiedControls && system {
            permission(
              symbol: "rectangle.dashed", title: "识别更多系统图标",
              detail: "可选。屏幕录制权限可帮助读取 Wi-Fi、电池等系统项目的名称。",
              action: onCapture)
          }
        }
      }
    }
  }

  private func permission(
    symbol: String, title: String, detail: String, action: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).frame(width: 26)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.body.weight(.medium))
        Text(detail).islandHint
      }
      Spacer(minLength: 0)
      Button("前往授权", action: action).accessibilityLabel("授权，" + title)
    }.padding(.horizontal, 4)
  }
}

private struct MenuBarChoiceRow: View {
  let choice: MenuBarChoice
  let desired: Bool
  let status: MenuBarChoiceStatus
  let onAccessibility: () -> Void
  let onChange: (Bool) -> Void
  @State private var hovered = false

  private var displayedValue: Bool { status == .failed ? choice.collected : desired }

  var body: some View {
    HStack(spacing: 11) {
      if let symbol = choice.symbol {
        Image(systemName: symbol)
          .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 24, height: 24)
          .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .frame(width: 26)
      } else if let image = choice.icon.fallback {
        Image(nsImage: image).resizable().scaledToFit().frame(width: 26, height: 26)
      } else {
        Image(systemName: "app.dashed").font(.title2).frame(width: 26)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(choice.icon.label).lineLimit(1).truncationMode(.middle)
        if status == .failed {
          Text(choice.collected ? "未能移出，仍在灵动岛" : "未能收纳，仍在菜单栏")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 6)
      switch status {
      case .moving:
        ProgressView().controlSize(.small).accessibilityLabel("正在调整图标位置")
      case .queued:
        Text("等待调整").font(.caption).foregroundStyle(.secondary)
      case .permission:
        Button("待授权", action: onAccessibility)
          .buttonStyle(.link)
          .accessibilityLabel("打开辅助功能设置，授权后自动调整" + choice.icon.label)
          .help("选择已保存。点按前往辅助功能设置，授权后自动生效。")
      case .failed:
        EmptyView()
      case .applied:
        if hovered {
          Text(choice.collected ? "灵动岛" : "菜单栏").font(.caption).foregroundStyle(.secondary)
        }
      }
      Toggle(
        "收纳" + choice.icon.label, isOn: Binding(get: { displayedValue }, set: { onChange($0) })
      )
      .toggleStyle(.switch).labelsHidden().controlSize(.small)
      .accessibilityValue(displayedValue ? "收进灵动岛" : "留在菜单栏")
      .accessibilityIdentifier("settings.menuBar.item." + choice.key)
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
  }

  private var tint: Color {
    switch choice.symbol {
    case "wifi", "wave.3.right": .blue
    case "battery.75percent": .green
    case "play.circle.fill": .pink
    case "moon.fill": .indigo
    case "keyboard": .orange
    default: .gray
    }
  }
}

private struct MenuBarBadge: View {
  var body: some View {
    ZStack(alignment: .top) {
      LinearGradient(
        colors: [
          Color(red: 0.23, green: 0.42, blue: 0.94), Color(red: 0.28, green: 0.78, blue: 0.89),
        ],
        startPoint: .bottomLeading, endPoint: .topTrailing)
      UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
        .fill(Color(white: 0.06)).frame(width: 32, height: 24)
        .overlay {
          HStack(spacing: 3) {
            ForEach(0..<3) { number in
              Circle().fill(number == 0 ? Color.mint : .white).frame(width: 4, height: 4)
            }
          }.offset(y: 4)
        }
    }
    .frame(width: 40, height: 40)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .accessibilityHidden(true)
  }
}
