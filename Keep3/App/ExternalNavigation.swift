import AppKit

/// Use the destination, never an SF Symbol or a translated display name, as the routing key.
enum SystemSettingsPane: String, CaseIterable {
  case wifi = "com.apple.wifi-settings-extension"
  case keyboard = "com.apple.Keyboard-Settings.extension"
  case spotlight = "com.apple.Spotlight-Settings.extension"
  case battery = "com.apple.Battery-Settings.extension"
  case bluetooth = "com.apple.BluetoothSettings"
  case sound = "com.apple.Sound-Settings.extension"
  case focus = "com.apple.Focus-Settings.extension"
  case displays = "com.apple.Displays-Settings.extension"
  case network = "com.apple.Network-Settings.extension"
  case timeMachine = "com.apple.Time-Machine-Settings.extension"
  case airDrop = "com.apple.AirDrop-Handoff-Settings.extension"
  case desktop = "com.apple.Desktop-Settings.extension"
  case users = "com.apple.Users-Groups-Settings.extension"
  case vpn = "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension"
  case calendars = "Privacy_Calendars"
  case bluetoothPrivacy = "Privacy_Bluetooth"
  case location = "Privacy_LocationServices"
  case accessibility = "Privacy_Accessibility"
  case screenCapture = "Privacy_ScreenCapture"
  case automation = "Privacy_Automation"

  static let bundleID = "com.apple.systempreferences"
  private static let privacy = "com.apple.settings.PrivacySecurity.extension"

  // Launch Services accepts even nonexistent pane IDs. Use the installed extensions
  // as an additional hint, without requiring a particular on-disk layout.
  private static let installed: Set<String>? = {
    let fm = FileManager.default
    guard let library = fm.urls(for: .libraryDirectory, in: .systemDomainMask).first,
      let files = try? fm.contentsOfDirectory(
        at: library.appendingPathComponent("ExtensionKit/Extensions"),
        includingPropertiesForKeys: nil)
    else { return nil }
    let ids = Set(
      files.filter { $0.pathExtension == "appex" }.compactMap { Bundle(url: $0)?.bundleIdentifier })
    return ids.contains(Self.privacy) && ids.contains(Self.keyboard.rawValue) ? ids : nil
  }()

  func links(available: Set<String>?) -> [URL] {
    let identifiers: [String]
    if rawValue.hasPrefix("Privacy_") {
      identifiers = [
        Self.privacy + "?" + rawValue, "com.apple.preference.security?" + rawValue, Self.privacy,
      ]
    } else {
      identifiers = ([self] + (self == .vpn ? [.network] : []))
        .filter { available?.contains($0.rawValue) != false }.map(\.rawValue)
    }
    return identifiers.compactMap { URL(string: "x-apple.systempreferences:" + $0) }
  }

  func installedLinks() async -> [URL] {
    links(available: Self.installed)
  }

  @MainActor func open() {
    Task {
      guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID)
      else {
        NSSound.beep()
        return
      }
      let panes = await installedLinks()
      if await WorkspaceNavigation.open(app, links: panes) == nil { NSSound.beep() }
    }
  }
}

@MainActor
enum WorkspaceNavigation {
  nonisolated static func configuration() -> sending NSWorkspace.OpenConfiguration {
    let options = NSWorkspace.OpenConfiguration()
    options.activates = true
    options.createsNewApplicationInstance = false
    options.promptsUserIfNeeded = false
    options.addsToRecentItems = false
    return options
  }

  /// Only send private event identifiers to Calendar, even if another app
  /// claims the same scheme. A rejected URL falls back to the application.
  static func dispatch<Result>(
    _ links: [URL], accepts: (URL) -> Bool, send: @MainActor (URL?) async throws -> Result
  ) async -> Result? {
    for link in links where accepts(link) {
      guard !Task.isCancelled else { return nil }
      if let result = try? await send(link) { return result }
    }
    guard !Task.isCancelled else { return nil }
    return try? await send(nil)
  }

  static func open(
    _ app: URL, links: [URL] = [],
    onLaunch: (NSRunningApplication) async -> Void = { _ in }
  ) async -> NSRunningApplication? {
    let workspace = NSWorkspace.shared
    return await dispatch(
      links,
      accepts: {
        workspace.urlsForApplications(toOpen: $0).contains(app)
      },
      send: { link in
        if let link {
          return try await workspace.open(
            [link], withApplicationAt: app, configuration: configuration())
        }
        let running = try await workspace.openApplication(at: app, configuration: configuration())
        await onLaunch(running)
        return running
      })
  }

  static func join(
    _ meeting: MeetingLink,
    handler: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
    launch: @MainActor (URL) async throws -> Void = {
      _ = try await NSWorkspace.shared.open($0, configuration: configuration())
    }
  ) async -> Bool {
    guard handler(meeting.url) != nil, !Task.isCancelled else { return false }
    do {
      try await launch(meeting.url)
      return true
    } catch {
      return false
    }
  }

  static func offerMeetingLink(_ meeting: MeetingLink) {
    let alert = NSAlert()
    alert.messageText = "无法打开 " + meeting.provider + " 会议"
    alert.addButton(withTitle: "复制会议链接")
    alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    NSApp.activate()
    if alert.runModal() == .alertFirstButtonReturn {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(meeting.url.absoluteString, forType: .string)
    }
  }
}
