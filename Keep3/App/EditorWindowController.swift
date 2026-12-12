import AppKit
import SwiftUI

@MainActor
final class EditorWindowController: NSWindowController {
  private let model: AppModel
  private let preferences: AppPreferences
  private let settingsView: SettingsView

  private(set) lazy var settingsWindow = auxiliaryWindow(
    title: "Keep3 设置", content: settingsView
  )
  private(set) lazy var historyWindow = auxiliaryWindow(
    title: "Keep3 历史记录", content: HistoryView(model: model) { [weak self] in self?.showEditor() }
  )

  init(
    model: AppModel,
    preferences: AppPreferences,
    mediaPreferences: MediaPreferences = MediaPreferences.live(),
    calendarPreferences: CalendarPreferences = CalendarPreferences.live(),
    calendarCoordinator: CalendarSessionCoordinator = CalendarSessionCoordinator(
      provider: EventKitCalendarAdapter()
    ),
    launchAtLoginController: LaunchAtLoginController =
      LaunchAtLoginController.live(),
    updateController: SparkleUpdateController = .inactive()
  ) {
    self.model = model
    self.preferences = preferences
    settingsView = SettingsView(
      preferences: preferences,
      mediaPreferences: mediaPreferences,
      calendarPreferences: calendarPreferences,
      calendarCoordinator: calendarCoordinator,
      launchAtLoginController: launchAtLoginController,
      updateController: updateController
    )

    let editor = Self.makeWindow(title: "Keep3")
    editor.styleMask.insert(.fullSizeContentView)
    editor.titleVisibility = .hidden
    editor.titlebarAppearsTransparent = true
    super.init(window: editor)
    shouldCascadeWindows = false
    editor.contentView = CardEditorHost(
      rootView: RootView(
        model: model,
        preferences: preferences,
        onHistory: { [weak self] in self?.showHistory() },
        onSettings: { [weak self] in self?.showSettings() }
      )
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private static func makeWindow(title: String) -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = title
    window.center()
    window.isReleasedWhenClosed = false
    window.contentMinSize = CGSize(width: 720, height: 520)
    return window
  }

  private func auxiliaryWindow(title: String, content: some View) -> NSWindow {
    let auxiliary = Self.makeWindow(title: title)
    auxiliary.contentView = NSHostingView(rootView: content.tint(Color("AccentColor")))
    return auxiliary
  }

  func showEditor(activate: Bool = true) {
    guard let window else { return }
    preferences.markEditorOpened()
    present(window, activate: activate)
  }

  func showSettings(activate: Bool = true) {
    showAuxiliary(settingsWindow, activate: activate)
  }

  func showHistory(activate: Bool = true) {
    showAuxiliary(historyWindow, activate: activate)
  }

  private func showAuxiliary(_ auxiliary: NSWindow, activate: Bool) {
    if !auxiliary.isVisible, let window, window.isVisible {
      auxiliary.cascadeTopLeft(
        from: CGPoint(x: window.frame.minX + 22, y: window.frame.maxY - 22)
      )
    }
    present(auxiliary, activate: activate)
  }

  private func present(_ target: NSWindow, activate: Bool) {
    if activate { NSApp.activate() }
    if ProcessInfo.processInfo.environment["KEEP3_UI_TEST_STATE_PATH"] != nil,
      let screen = NSScreen.screens.first
    {
      target.setFrameOrigin(
        CGPoint(
          x: screen.visibleFrame.midX - target.frame.width / 2,
          y: screen.visibleFrame.midY - target.frame.height / 2
        ))
    }
    target.makeKeyAndOrderFront(nil)
  }
}

// Keep shortcuts local to the card window. Text selection, Delete and
// input-method composition continue to go through the native field editor.
private final class CardEditorHost: NSHostingView<RootView> {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, window?.isKeyWindow == true, window?.attachedSheet == nil,
      NSEvent.pressedMouseButtons & 1 == 0,
      let id = rootView.model.selectedItemID,
      (window?.firstResponder as? NSTextView)?.hasMarkedText() != true,
      event.modifierFlags.intersection([.command, .shift, .control, .option]) == [
        .command, .shift,
      ],
      event.charactersIgnoringModifiers?.lowercased() == "a"
    else {
      return super.performKeyEquivalent(with: event)
    }
    if !event.isARepeat { rootView.model.archiveItem(id: id) }
    return true
  }
}
