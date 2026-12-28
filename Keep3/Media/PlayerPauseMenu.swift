import AppKit
import ApplicationServices

extension MediaPlayerCommand.Action {
  init?(action: MediaSurfaceAction, state: MediaPlaybackState) {
    switch (action, state) {
    case (.togglePlayPause, .paused): self = .play
    case (.togglePlayPause, .playing): self = .pause
    case (.previous, .playing), (.previous, .paused): self = .previous
    case (.next, .playing), (.next, .paused): self = .next
    default: return nil
    }
  }

  init?(_ title: String) {
    switch title {
    case "播放", "繼續播放", "继续播放", "Play", "Resume", "Resume Playback": self = .play
    case "暂停", "暫停", "暂停播放", "暫停播放", "Pause", "Pause Playback": self = .pause
    case "上一首", "上一曲", "上一个", "Previous", "Previous Track", "Previous Song": self = .previous
    case "下一首", "下一曲", "下一个", "Next", "Next Track", "Next Song": self = .next
    default: return nil
    }
  }
}

/// A process-specific fallback for systems without temporary routing and
/// for an automatic pause after a call takes over the system transport.
enum PlayerPlaybackMenu {
  typealias Command = MediaPlayerCommand.Action
  typealias Perform = @Sendable (Command, MediaSessionSnapshot) async -> Bool

  private static let playbackMenus: Set<String> = [
    "控制", "控制项", "控制項目", "播放", "播放控制", "Controls", "Playback",
  ]

  static func items<Item>(
    in menuBar: Item, children: (Item) -> [Item], title: (Item) -> String?,
    quickTime: Bool = false
  ) -> [Command: Item] {
    let menus = children(menuBar).filter {
      guard let name = title($0) else { return false }
      return playbackMenus.contains(name) || (quickTime && ["显示", "顯示", "View"].contains(name))
    }
    var matches = [Command: [Item]]()
    for item in menus.flatMap(children).flatMap(children) {
      guard let label = title(item), let command = Command(label) else { continue }
      matches[command, default: []].append(item)
    }
    return matches.compactMapValues { $0.count == 1 ? $0.first : nil }
  }

  static func pause(_ player: MediaInterruptionCoordinator.Player) async -> Bool {
    press(.pause, pid: player.pid, bundleID: player.bundleID)
  }

  static func perform(_ command: Command, on snapshot: MediaSessionSnapshot) async -> Bool {
    guard !snapshot.isSystemPlayer,
      let pid = snapshot.session.processIdentifier,
      let id = snapshot.session.sourceBundleIdentifier
    else { return false }
    return press(command, pid: pid, bundleID: id)
  }

  /// Re-read the menu at dispatch and reject ambiguous Play/Pause toggles.
  private static func press(_ command: Command, pid: pid_t, bundleID: String) -> Bool {
    guard !Task.isCancelled, AXIsProcessTrusted(), pid != getpid(),
      MediaApplicationRole(bundleID) == .player,
      let application = NSRunningApplication(processIdentifier: pid),
      !application.isTerminated, application.bundleIdentifier == bundleID
    else { return false }

    let deadline = ContinuousClock.now + .seconds(1)
    let app = AXUIElementCreateApplication(pid)
    func attribute(_ item: AXUIElement, _ attribute: String) -> CFTypeRef? {
      guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
      AXUIElementSetMessagingTimeout(item, 0.15)
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(item, attribute as CFString, &value) == .success
      else { return nil }
      return value
    }
    func children(_ item: AXUIElement) -> [AXUIElement] {
      guard let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement],
        children.count <= 128
      else { return [] }
      return children
    }
    func title(_ item: AXUIElement) -> String? {
      attribute(item, kAXTitleAttribute) as? String
    }
    // NetEase's Chromium UI may defer the menu until it has an AX client.
    var changed = [String]()
    if bundleID == "com.netease.163music" {
      for key in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
        if !Task.isCancelled, attribute(app, key) as? Bool != true,
          AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) == .success
        {
          changed.append(key)
        }
      }
    }
    defer {
      for key in changed { AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse) }
    }
    guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return false }
    let available = items(
      in: bar as! AXUIElement, children: children, title: title,
      quickTime: bundleID == "com.apple.QuickTimePlayerX"
    ).filter {
      attribute($0.value, kAXRoleAttribute) as? String == kAXMenuItemRole
        && attribute($0.value, kAXEnabledAttribute) as? Bool == true
    }
    guard let item = available[command], let label = title(item), Command(label) == command,
      !application.isTerminated, !Task.isCancelled, ContinuousClock.now < deadline
    else { return false }
    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
  }
}
