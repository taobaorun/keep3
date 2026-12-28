import AppKit
import CryptoKit

struct MenuBarChoice: Identifiable {
  let icon: MenuBarIcon
  let key: String
  let symbol: String?
  let collected: Bool
  var isSystem: Bool { symbol != nil }
  var id: CGWindowID { icon.id }

  static func identity(bundle: String, suffix: String) -> String {
    SHA256.hash(data: Data((bundle + "\u{0}" + suffix).utf8)).map { String(format: "%02x", $0) }
      .joined()
  }

  // Control Center owns several different status items. Never infer which
  // one is Wi-Fi or the battery from the position, icon width or PID.
  static func systemItem(bundle: String, title: String)
    -> (name: String, symbol: String, pane: SystemSettingsPane)?
  {
    switch bundle {
    case "com.apple.TextInputMenuAgent": return ("输入法", "keyboard", .keyboard)
    case "com.apple.Spotlight": return ("聚焦搜索", "magnifyingglass", .spotlight)
    case "com.apple.controlcenter", "com.apple.systemuiserver":
      let identifier = title.split(separator: ".").last.map(String.init) ?? ""
      let key = identifier.folding(
        options: [.caseInsensitive, .widthInsensitive],
        locale: Locale(identifier: "en_US_POSIX")
      )
      .filter { !$0.isWhitespace && !"-‑‐".contains($0) }
      switch key {
      case "wifi": return ("Wi-Fi", "wifi", .wifi)
      case "battery", "电池", "電池", "batterie", "バッテリー", "batería", "bateria", "배터리", "akku":
        return ("电池", "battery.75percent", .battery)
      case "bluetooth", "蓝牙", "藍牙": return ("蓝牙", "wave.3.right", .bluetooth)
      case "sound", "volume", "声音", "聲音", "サウンド", "son", "ton", "sonido":
        return ("声音", "speaker.wave.2.fill", .sound)
      case "airdrop", "隔空投送": return ("隔空投送", "airplayaudio", .airDrop)
      case "display", "显示器", "顯示器": return ("显示器", "display", .displays)
      case "focusmodes", "donotdisturb", "focus", "专注模式", "專注模式":
        return ("专注模式", "moon.fill", .focus)
      case "screenmirroring", "屏幕镜像": return ("屏幕镜像", "rectangle.on.rectangle", .displays)
      case "timemachine", "时间机器": return ("时间机器", "clock.arrow.circlepath", .timeMachine)
      case "user", "useraccount", "快速用户切换": return ("快速用户切换", "person.crop.circle", .users)
      case "vpn": return ("VPN", "network", .vpn)
      case "stagemanager", "台前调度": return ("台前调度", "rectangle.stack", .desktop)
      // Now Playing has no single application or settings pane. Leave it native.
      default: return nil
      }
    default: return nil
    }
  }
}

struct MenuBarRules: Codable, Equatable {
  var automatic = true
  var choices: [String: Bool] = [:]
  var initialized = false

  // Treat the existing layout as authoritative when upgrading from the
  // manual divider. Later discoveries follow the new-app preference.
  mutating func learn(_ items: [MenuBarChoice], preservingExisting: Bool) {
    for item in items where choices[item.key] == nil {
      choices[item.key] =
        !initialized && preservingExisting ? item.collected : (!item.isSystem && automatic)
    }
    if !items.isEmpty { initialized = true }
  }

  func desired(_ item: MenuBarChoice) -> Bool {
    choices[item.key] ?? item.collected
  }

  mutating func request(_ item: MenuBarChoice, collect: Bool) {
    choices[item.key] = collect
  }

  // A late result must not undo a newer switch setting.
  func confirmed(_ item: MenuBarChoice, collect: Bool, after: [MenuBarChoice]) -> Bool {
    desired(item) == collect
      && after.contains {
        $0.key == item.key && item.icon.window.matches($0.icon.window) && $0.collected == collect
      }
  }

  func nextChange(in items: [MenuBarChoice], excluding failed: Set<CGWindowID>) -> MenuBarChoice? {
    items.first { !failed.contains($0.id) && desired($0) != $0.collected }
  }
}

enum MenuBarChoiceStatus: Equatable {
  case applied, permission, queued, moving, failed

  static func resolve(
    _ item: MenuBarChoice, desired: Bool, trusted: Bool,
    pending: String?, failed: Set<CGWindowID>
  ) -> Self {
    if pending == item.key { return .moving }
    if desired == item.collected { return .applied }
    guard trusted else { return .permission }
    return failed.contains(item.id) ? .failed : .queued
  }
}

struct MenuBarRow {
  let marker: StatusWindow
  let left: [StatusWindow]
  let right: [StatusWindow]

  init(marker: StatusWindow, windows: [StatusWindow], previous: [StatusWindow] = []) {
    self.marker = marker
    // When the divider widens, a parked mirror can land at exactly the
    // same coordinates as the original window. WindowServer order is not
    // identity. Keep the verified ID only if it is still in this snapshot.
    let known = windows.filter { window in
      !window.visible && previous.contains(where: window.matches)
    }
    let candidates =
      known.isEmpty
      ? windows
      : windows.filter { window in
        !known.contains { window.isHiddenCopy(of: $0) }
          || known.contains(where: window.matches)
      }
    left = StatusWindow.left(of: marker, in: candidates)
    right = StatusWindow.adjacent(to: marker, in: candidates, left: false)
  }

  // A status item ID alone is insufficient on systems where Control Center
  // owns every item. Never infer an application's identity from geometry.
  static func locate(
    in windows: [StatusWindow], id: CGWindowID, pid: pid_t, title: String,
    previous: [StatusWindow] = []
  )
    -> Self?
  {
    let own = windows.filter { $0.pid == pid }
    guard
      let marker = own.first(where: { $0.id == id })
        ?? own.first(where: { $0.title == title && !$0.title.isEmpty })
    else { return nil }
    return Self(marker: marker, windows: windows, previous: previous)
  }

  // A spacer hides the entire left side. Reject partial inventories, including
  // a gap in the middle of the row or a previously matched window that was lost.
  func canCover(
    windows: [StatusWindow], display: CGRect, previous: [StatusWindow],
    canOpen: (StatusWindow) -> Bool
  ) -> Bool {
    let matched = Set(left.map(\.id))
    guard left.allSatisfy(canOpen) else { return false }
    let narrow = marker.frame.width < MenuBarMove.minimumDividerWidth
    for window in windows where window.id != marker.id && !matched.contains(window.id) {
      if previous.contains(where: window.matches) && side(of: window) == nil { return false }
      guard window.frame.maxX <= marker.frame.minX + 1,
        abs(window.frame.minY - marker.frame.minY) < 1,
        abs(window.frame.height - marker.frame.height) < 1,
        window.frame.width < 700
      else { continue }
      if narrow && window.visible && display.contains(window.center) { return false }
      if !narrow && !window.visible && marker.frame.minX - window.frame.maxX <= 32 {
        guard
          left.contains(where: { item in
            window.isHiddenCopy(of: item) && previous.contains(where: item.matches)
          })
        else { return false }
      }
    }
    return true
  }

  func side(of source: StatusWindow) -> Bool? {
    if left.contains(where: source.matches) { return true }
    if right.contains(where: source.matches) { return false }
    return nil
  }

  /// A saved distance can land on the wrong side of an icon when the system
  /// cluster changes width. Only move our narrow divider when one cut suffices.
  func preferredDividerPosition(
    in display: CGRect, collecting decisions: [CGWindowID: Bool]
  ) -> CGFloat? {
    guard marker.visible, marker.frame.width < MenuBarMove.minimumDividerWidth,
      display.contains(marker.center), !decisions.isEmpty
    else { return nil }
    let row = left + right
    let prefix = row.prefix { decisions[$0.id] == true }
    guard !prefix.isEmpty, prefix.count != left.count,
      !row.dropFirst(prefix.count).contains(where: { decisions[$0.id] == true })
    else { return nil }
    let current = display.maxX - marker.frame.maxX
    if prefix.count < left.count {
      // Expose the suffix without moving any of its windows. Unknown
      // neighbours must stay on the visible side of the divider.
      return current + left.dropFirst(prefix.count).reduce(0) { $0 + $1.frame.width }
    }
    let distance =
      current
      - right.prefix(prefix.count - left.count).reduce(0) {
        $0 + $1.frame.width
      }
    return distance >= 0 ? distance : nil
  }

  // The wide spacer must stay in place throughout a move. Its two edges
  // are the drop destinations. A collected item normally has a negative x.
  func move(of source: StatusWindow, collect: Bool) -> MenuBarMove? {
    guard marker.frame.width >= MenuBarMove.minimumDividerWidth,
      let item = (collect ? right : left).first(where: source.matches),
      item.id != marker.id, item.pid != marker.pid, item.frame.width > 1,
      item.frame.width < 700, item.pid > 0, item.id != 0,
      !["Clock", "BentoBox", "AudioVideoModule"].contains(item.title)
    else { return nil }
    return MenuBarMove(source: item, divider: marker, collect: collect)
  }
}

struct MenuBarMove: Equatable {
  static let minimumDividerWidth: CGFloat = 1000
  static let dividerLength: CGFloat = 5000
  let source: StatusWindow
  let divider: StatusWindow
  let collect: Bool

  var target: CGPoint {
    CGPoint(x: collect ? divider.frame.minX : divider.frame.maxX, y: divider.frame.midY)
  }

  // Re-read the same status windows immediately before beginning the gesture.
  // Do not fall back to a different process or to another display's mirror.
  func isCurrent(in windows: [StatusWindow]) -> Bool {
    guard let anchor = windows.first(where: divider.matches),
      anchor.frame == divider.frame
    else { return false }
    return MenuBarRow(marker: anchor, windows: windows, previous: [source]).move(
      of: source, collect: collect) == self
  }

  @MainActor
  func event(_ type: NSEvent.EventType, at point: CGPoint, cancel: Bool = false) -> CGEvent? {
    guard type == .leftMouseDown || type == .leftMouseUp else { return nil }
    let down = type == .leftMouseDown
    // The release belongs to the drag owner, but references the destination
    // status window. Using the source for both ends drops the item back.
    let window = down || cancel ? source : divider
    guard window.id != 0, source.pid > 0,
      let event = NSEvent.mouseEvent(
        with: type, location: .zero,
        modifierFlags: down ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: Int(window.id), context: nil, eventNumber: 1, clickCount: 0,
        pressure: down ? 1 : 0)?.cgEvent
    else { return nil }
    event.location = point
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(source.pid))
    event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
    event.setIntegerValueField(
      .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
    return event
  }

  @MainActor
  func perform(using reader: MenuBarWindowReader) async -> Bool {
    let snapshot = await reader.windows()
    guard AXIsProcessTrusted(), !Task.isCancelled, NSEvent.pressedMouseButtons == 0,
      NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
      isCurrent(in: snapshot)
    else { return false }
    // Keep the initial hit outside every display. Window identity determines
    // which status item receives it, including when the source is offscreen.
    let outside = CGPoint(x: 20_000, y: 20_000)
    guard !NSScreen.screens.contains(where: { $0.frame.contains(outside) }),
      let down = event(.leftMouseDown, at: outside),
      let up = event(.leftMouseUp, at: target),
      let cancel = event(.leftMouseUp, at: source.center, cancel: true)
    else { return false }
    let transaction = StatusItemEventDelivery(pid: source.pid)
    let originalCursor = CGEvent(source: nil)?.location
    let startTime = ProcessInfo.processInfo.systemUptime
    var dropped = false
    defer {
      if transaction.started && !dropped {
        // Release both recipients even when the task was cancelled mid-drag.
        cancel.timestamp = DispatchTime.now().uptimeNanoseconds
        cancel.post(tap: .cgSessionEventTap)
        cancel.postToPid(source.pid)
      }
      // Never move the pointer back over deliberate mouse input.
      if transaction.started, let originalCursor,
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)
          > ProcessInfo.processInfo.systemUptime - startTime,
        CGEvent(source: nil)?.location != originalCursor
      {
        CGWarpMouseCursorPosition(originalCursor)
      }
    }
    guard await transaction.deliver(down) else { return false }
    // Wait for AppKit to actually pick up the status item. A timeout is
    // never a reason to expose the whole bar or send another mouse-down.
    for _ in 0..<12 {
      do { try await Task.sleep(for: .milliseconds(12)) } catch { return false }
      let windows = await reader.windows(ids: [source.id, divider.id])
      guard !Task.isCancelled, let anchor = windows.first(where: divider.matches),
        anchor.frame.width >= Self.minimumDividerWidth,
        anchor.frame.minY == divider.frame.minY,
        anchor.frame.height == divider.frame.height
      else { return false }
      guard let current = windows.first(where: source.matches) else { continue }
      if current.frame != source.frame {
        up.location = CGPoint(
          x: collect ? anchor.frame.minX : anchor.frame.maxX, y: anchor.frame.midY)
        dropped = await transaction.deliver(up)
        return dropped
      }
    }
    return false
  }
}

/// Offscreen menu-extra moves use a session/owner handoff, informed by
/// jordanbaird/Ice's MenuBarItemManager (GPL-3.0).
/// The session and application must see the same event in that order.
/// Only matching, uniquely tagged events are forwarded. Other input passes
/// through unchanged. No global input is recorded or suppressed.
@MainActor
private final class StatusItemEventDelivery {
  let pid: pid_t
  private var payload: CGEvent?
  private var tag: Int64 = 0
  private(set) var started = false
  private var sent = false
  private var acknowledged = false
  init(pid: pid_t) { self.pid = pid }

  private func receive(_ event: CGEvent) {
    guard let payload, event.getIntegerValueField(.eventSourceUserData) == tag else { return }
    if event.type == .null && !sent {
      sent = true
      started = true
      payload.timestamp = DispatchTime.now().uptimeNanoseconds
      payload.post(tap: .cgSessionEventTap)
    } else if sent && !acknowledged && event.type == payload.type {
      acknowledged = true
      payload.postToPid(pid)
    }
  }

  func deliver(_ event: CGEvent) async -> Bool {
    guard !Task.isCancelled, let ping = CGEvent(source: nil) else { return false }
    tag = Int64.random(in: 1...Int64.max)
    sent = false
    acknowledged = false
    payload = event
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    ping.setIntegerValueField(.eventSourceUserData, value: tag)
    let context = Unmanaged.passUnretained(self).toOpaque()
    let callback: CGEventTapCallBack = { _, type, event, ref in
      if let ref, type == .null || type == .leftMouseDown || type == .leftMouseUp {
        let delivery = Unmanaged<StatusItemEventDelivery>.fromOpaque(ref).takeUnretainedValue()
        MainActor.assumeIsolated { delivery.receive(event) }
      }
      return Unmanaged.passUnretained(event)
    }
    guard
      let owner = CGEvent.tapCreateForPid(
        pid: pid, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: 1 << CGEventType.null.rawValue, callback: callback, userInfo: context)
    else { return false }
    defer { CFMachPortInvalidate(owner) }
    guard
      let session = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap,
        options: .listenOnly, eventsOfInterest: 1 << event.type.rawValue, callback: callback,
        userInfo: context)
    else { return false }
    defer { CFMachPortInvalidate(session) }
    guard let ownerSource = CFMachPortCreateRunLoopSource(nil, owner, 0),
      let sessionSource = CFMachPortCreateRunLoopSource(nil, session, 0)
    else { return false }
    let loop = CFRunLoopGetMain()
    CFRunLoopAddSource(loop, ownerSource, .commonModes)
    CFRunLoopAddSource(loop, sessionSource, .commonModes)
    defer {
      CFRunLoopRemoveSource(loop, ownerSource, .commonModes)
      CFRunLoopRemoveSource(loop, sessionSource, .commonModes)
      payload = nil
    }
    ping.postToPid(pid)
    let deadline = ContinuousClock.now + .milliseconds(130)
    while !acknowledged && ContinuousClock.now < deadline {
      do { try await Task.sleep(for: .milliseconds(4)) } catch { return acknowledged }
    }
    return acknowledged
  }
}
