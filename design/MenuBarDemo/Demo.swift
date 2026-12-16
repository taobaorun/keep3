import SwiftUI

@main
struct DemoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

  var body: some Scene {
    Window("Keep3 设置 · 菜单栏收纳预览", id: "preview") {
      SettingsPreview()
        .frame(
          minWidth: 1160, idealWidth: 1260, maxWidth: .infinity, minHeight: 480, idealHeight: 555
        )
        .onAppear {
          NSApp.applicationIconImage = NSImage(named: "Keep3")
          NSApp.activate(ignoringOtherApps: true)
        }
    }
    .defaultSize(width: 1260, height: 555)
    .windowResizability(.contentMinSize)
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SettingsPreview: View {
  @State var state = TrayState()

  var body: some View {
    VStack(spacing: 0) {
      MenuPreview(state: $state)
        .frame(maxHeight: .infinity)
      Divider()
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          Text("预览状态").font(.headline)
          Spacer()
          Picker(
            "预览状态",
            selection: Binding(
              get: { state.session.activity }, set: { state.select($0) })
          ) {
            ForEach(Activity.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
          }
          .pickerStyle(.segmented).labelsHidden().frame(width: 330)
        }
        Text(
          state.panel == .details
            ? "详情展开时，悬停不会触发收纳。点岛中央、空白处或按 Esc 收起。"
            : state.session.activity.tip
        ).foregroundStyle(.secondary).font(.callout)
        Divider()
        HStack(spacing: 12) {
          Image(systemName: "menubar.rectangle")
            .font(.system(size: 22, weight: .medium)).foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 10))
          VStack(alignment: .leading, spacing: 4) {
            Text("菜单栏收纳").font(.title3.bold())
            Text(
              state.enabled
                ? "将指针停在预览岛内的右上沿 0.25 秒，移出后自动收起。"
                : "开启后，图标会收进岛内，当前状态仍留在上方。"
            )
            .foregroundStyle(.secondary)
          }
          Spacer()
          Toggle("菜单栏收纳", isOn: Binding(get: { state.enabled }, set: { state.enable($0) }))
            .labelsHidden().toggleStyle(.switch).controlSize(.large)
            .accessibilityIdentifier("tray.enable")
        }
        Divider()
        HStack(spacing: 12) {
          Text(state.enabled ? "已收纳 \(state.collected.count) 个图标" : "收纳范围")
            .font(.body.weight(.medium))
          Spacer()
          Menu("选择图标") {
            Button("收纳全部 13 个图标") { state.keepVisible([]) }
            Button("只收纳 9 个应用图标") {
              state.keepVisible(Set(StatusIcon.system.map(\.id)))
            }
            Divider()
            ForEach(StatusIcon.selectable) { item in
              Toggle(
                item.id,
                isOn: Binding(
                  get: { !state.retained.contains(item.id) },
                  set: { _ in state.move(item) }
                ))
            }
          }
          .fixedSize().accessibilityIdentifier("tray.choose")
          Button(state.expanded ? "收起图标" : "展开图标") { state.showDrawer(!state.expanded) }
            .disabled(state.collected.isEmpty || state.panel == .details)
            .accessibilityIdentifier("tray.expand")
        }
        .disabled(!state.enabled)
        HStack(spacing: 5) {
          Image(systemName: "info.circle")
          Text(
            state.enabled
              ? "在图标上左右轻扫查看更多，点按可移回菜单栏。仅影响此窗口。"
              : "默认关闭。打开开关可在上方试用，Mac 的实际菜单栏保持原样。")
        }.font(.callout).foregroundStyle(.secondary)
      }
      .frame(maxWidth: 695)
      .padding(.horizontal, 32).padding(.vertical, 20)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .onExitCommand { state.panel = .compact }
  }
}
