import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ApplicationShortcut: Codable, Equatable {
  let key: UInt16
  let modifiers: UInt
  let label: String

  init?(key: UInt16, characters: String, flags: NSEvent.ModifierFlags) {
    let flags = flags.intersection([.command, .control, .option, .shift])
    guard !flags.intersection([.command, .control, .option]).isEmpty,
      characters.count == 1, let char = characters.first,
      char.isASCII && (char.isLetter || char.isNumber || char == " ")
    else { return nil }
    self.key = key
    modifiers = flags.rawValue
    label =
      (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
      + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
      + (char == " " ? "空格" : characters.uppercased())
  }

  var carbonFlags: UInt32 {
    let flags = NSEvent.ModifierFlags(rawValue: modifiers)
    var mask: UInt32 = 0
    if flags.contains(.control) { mask |= UInt32(controlKey) }
    if flags.contains(.option) { mask |= UInt32(optionKey) }
    if flags.contains(.shift) { mask |= UInt32(shiftKey) }
    if flags.contains(.command) { mask |= UInt32(cmdKey) }
    return mask
  }
}

/// An unmodified Space belongs to the player only while the pointer is
/// inside it. No keyboard monitor or application activation is needed.
@MainActor
final class MediaSpaceShortcut {
  private static let signature: OSType = 0x4b33_5350
  private static var handler: EventHandlerRef?
  private static var reference: EventHotKeyRef?
  private static var generation: UInt32 = 0
  private static weak var current: MediaSpaceShortcut?
  private var held = false
  private let press: () -> Void

  init(press: @escaping () -> Void) { self.press = press }

  var active: Bool { Self.current === self && Self.reference != nil }

  func setActive(_ active: Bool) {
    guard active != self.active else { return }
    Self.unregister()
    guard active, Self.installHandler() else { return }
    Self.generation &+= 1
    var key: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        UInt32(kVK_Space), 0, EventHotKeyID(signature: Self.signature, id: Self.generation),
        GetApplicationEventTarget(), 0, &key
      ) == noErr, let key
    else { return }
    Self.reference = key
    Self.current = self
  }

  private static func unregister() {
    if let reference { UnregisterEventHotKey(reference) }
    reference = nil
    current?.held = false
    current = nil
  }

  private static func installHandler() -> Bool {
    if handler != nil { return true }
    var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    return InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
          ) == noErr
        else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        return MainActor.assumeIsolated {
          guard identifier.signature == MediaSpaceShortcut.signature,
            identifier.id == MediaSpaceShortcut.generation
          else { return OSStatus(eventNotHandledErr) }
          guard let current = MediaSpaceShortcut.current else {
            MediaSpaceShortcut.unregister()
            return OSStatus(eventNotHandledErr)
          }
          current.receive(down: down)
          return noErr
        }
      }, events.count, &events, nil, &handler) == noErr
  }

  func receive(down: Bool) {
    guard active, down != held else { return }
    held = down
    if down { press() }
  }
}

/// Register one explicit key combination rather than monitor global keystrokes.
@MainActor
final class ApplicationShortcutController: ObservableObject {
  private static let key = "island.applications.shortcut"
  private static let conflictMessage = "该快捷键已被占用，请重新设置。"
  private static weak var active: ApplicationShortcutController?
  private var reference: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private let defaults: UserDefaults
  private var monitor: Any?
  private var enabled = false
  @Published private(set) var value: ApplicationShortcut?
  @Published private(set) var recording = false
  @Published private(set) var warning: String?
  var onPress: (() -> Void)?

  init(defaults: UserDefaults) {
    self.defaults = defaults
    value = defaults.data(forKey: Self.key).flatMap {
      try? JSONDecoder().decode(ApplicationShortcut.self, from: $0)
    }
  }

  func setEnabled(_ flag: Bool) {
    guard enabled != flag else { return }
    enabled = flag
    if !flag {
      endRecording()
      unregister()
    } else if let value, !register(value) {
      warning = Self.conflictMessage
    }
  }

  private func register(_ shortcut: ApplicationShortcut) -> Bool {
    guard enabled, shortcut.carbonFlags != 0 else { return false }
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
          identifier.signature == 0x4b33_4150 && identifier.id == 1
        else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated { ApplicationShortcutController.active?.onPress?() }
        return noErr
      }, 1, &spec, nil, &handler)
    guard status == noErr else { return false }
    guard
      RegisterEventHotKey(
        UInt32(shortcut.key), shortcut.carbonFlags,
        EventHotKeyID(signature: 0x4b33_4150, id: 1), GetApplicationEventTarget(), 0, &reference)
        == noErr
    else {
      unregister()
      return false
    }
    Self.active = self
    return true
  }

  private func unregister() {
    if let reference {
      UnregisterEventHotKey(reference)
      self.reference = nil
    }
    if let handler {
      RemoveEventHandler(handler)
      self.handler = nil
    }
    if Self.active === self { Self.active = nil }
  }

  func startRecording() {
    guard enabled, !recording else { return }
    unregister()
    warning = nil
    recording = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.recording else { return event }
      if event.keyCode == 53 {
        self.cancelRecording()
        return nil
      }
      guard
        let next = ApplicationShortcut(
          key: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
          flags: event.modifierFlags)
      else {
        self.warning = "用 ⌘、⌥ 或 ⌃ 搭配字母、数字或空格。"
        return nil
      }
      guard self.register(next) else {
        self.warning = Self.conflictMessage
        return nil
      }
      self.value = next
      self.defaults.set(try? JSONEncoder().encode(next), forKey: Self.key)
      self.endRecording()
      return nil
    }
  }

  private func endRecording() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    recording = false
    warning = nil
  }

  func cancelRecording() {
    guard recording else { return }
    endRecording()
    if enabled, let value, !register(value) { warning = Self.conflictMessage }
  }

  func clear() {
    endRecording()
    unregister()
    value = nil
    defaults.removeObject(forKey: Self.key)
  }
}

struct ApplicationShortcutSetting: View {
  @ObservedObject var controller: ApplicationShortcutController
  var body: some View {
    HStack {
      Text("打开「应用」组件")
      Spacer()
      if let warning = controller.warning {
        Text(warning).foregroundStyle(.secondary)
      } else if controller.recording {
        Text("请按下组合键").foregroundStyle(.secondary)
      }
      if controller.recording {
        Button("取消") { controller.cancelRecording() }
      } else {
        Button(controller.value?.label ?? "设置快捷键") { controller.startRecording() }
          .accessibilityIdentifier("settings.menuBar.shortcut")
        if controller.value != nil {
          Button("清除快捷键", systemImage: "xmark.circle.fill") { controller.clear() }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
        }
      }
    }
    .onDisappear { controller.cancelRecording() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))
    { _ in controller.cancelRecording() }
  }
}
