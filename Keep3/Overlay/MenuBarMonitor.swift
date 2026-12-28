import AppKit

/// Only complete inventories can authorize covering the menu bar. A read of known
/// IDs can prove an unchanged sample, but cannot discover a new neighbour.
actor MenuBarWindowReader {
  typealias Read = @Sendable ([CGWindowID]?) -> [StatusWindow]
  private let read: Read

  init(read: @escaping Read = { MenuBarWindowReader.systemWindows($0) }) {
    self.read = read
  }

  private static func systemWindows(_ ids: [CGWindowID]?) -> [StatusWindow] {
    autoreleasepool {
      let rows: CFArray?
      if let ids {
        guard !ids.isEmpty, let list = CFArrayCreateMutable(nil, ids.count, nil) else { return [] }
        // Quartz expects raw CGWindowID values, not CFNumber objects.
        for id in ids where id != 0 {
          CFArrayAppendValue(list, UnsafeRawPointer(bitPattern: Int(id)))
        }
        rows = CGWindowListCreateDescriptionFromArray(list)
      } else {
        rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0)
      }
      return StatusWindow.decode(rows as? [[String: Any]] ?? [])
    }
  }

  func windows(ids: [CGWindowID]? = nil) -> [StatusWindow] {
    guard !Task.isCancelled else { return [] }
    return read(ids)
  }

  struct Inventory: Sendable {
    let windows: [StatusWindow]
    let row: MenuBarRow?
  }

  func inventory(marker: CGWindowID?, cached: [StatusWindow] = [], previous: [StatusWindow])
    -> Inventory?
  {
    if let marker, cached.contains(where: { $0.id == marker && $0.pid == getpid() }),
      windows(ids: cached.map(\.id)) == cached
    {
      return nil
    }
    let all = windows()
    let row = marker.flatMap {
      MenuBarRow.locate(
        in: all, id: $0, pid: getpid(), title: SystemMenuBarDivider.name, previous: previous)
    }
    return Inventory(windows: all, row: row)
  }
}

@MainActor
protocol MenuBarDivider: AnyObject {
  var installed: Bool { get }
  var id: CGWindowID? { get }
  func install(using windows: [StatusWindow])
  func reposition(to distance: CGFloat)
  func setWide(_ wide: Bool)
  func remove()
}

@MainActor
final class SystemMenuBarDivider: MenuBarDivider {
  nonisolated static let name = "Keep3MenuBarDivider"
  private let defaults: UserDefaults
  private let positionKey = "NSStatusItem Preferred Position " + name
  private var item: NSStatusItem?
  var installed: Bool { item != nil }
  var id: CGWindowID? {
    guard let number = item?.button?.window?.windowNumber, number > 0 else { return nil }
    return CGWindowID(number)
  }

  init(defaults: UserDefaults) { self.defaults = defaults }

  func install(using windows: [StatusWindow]) {
    guard item == nil else { return }
    if defaults.object(forKey: positionKey) == nil,
      let distance = StatusWindow.initialPosition(
        in: windows, display: CGDisplayBounds(CGMainDisplayID()),
        system: { pid in
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.apple.")
            == true
        })
    {
      defaults.set(Double(distance), forKey: positionKey)
    }
    let marker = NSStatusBar.system.statusItem(withLength: 1)
    item = marker
    marker.autosaveName = Self.name
  }

  func reposition(to distance: CGFloat) {
    remove()
    defaults.set(Double(distance), forKey: positionKey)
    install(using: [])
  }

  func setWide(_ wide: Bool) {
    let length: CGFloat = wide ? MenuBarMove.dividerLength : 1
    if item?.length != length { item?.length = length }
  }

  func remove() {
    guard let item else { return }
    let position = defaults.object(forKey: positionKey)
    NSStatusBar.system.removeStatusItem(item)
    if let position { defaults.set(position, forKey: positionKey) }
    self.item = nil
  }
}

/// The user's opt-in outlives any one WindowServer inventory or divider.
/// Never widen before two matching, safe samples, or declare success until
/// the wide layout itself has passed the same ownership checks.
struct MenuBarMonitor {
  enum Problem: String {
    case missingDivider, collapsedDivider, unknownOwner, incompleteRow, unstableLayout

    var message: String {
      switch self {
      case .missingDivider, .collapsedDivider: "菜单栏分隔项失效"
      case .unknownOwner: "部分图标暂时无法识别"
      case .incompleteRow: "菜单栏图标位置不完整"
      case .unstableLayout: "菜单栏布局仍在变化"
      }
    }
  }

  enum Action: Equatable {
    case sample, widen, accept
    case reveal(Problem, TimeInterval)
  }

  static let heartbeat: TimeInterval = 30
  static let discoveryInterval: Duration = .seconds(150)
  private var unsafeSince: ContinuousClock.Instant?
  private var candidate: [StatusWindow]?
  private var attempts = 0
  private(set) var wide = false
  private(set) var lastDiscovery: ContinuousClock.Instant?

  mutating func invalidate() {
    unsafeSince = nil
    candidate = nil
    lastDiscovery = nil
  }

  func canProbe(at now: ContinuousClock.Instant) -> Bool {
    guard wide, let lastDiscovery, unsafeSince == nil else { return false }
    return lastDiscovery.duration(to: now) < Self.discoveryInterval
  }

  mutating func valid(_ row: MenuBarRow, at now: ContinuousClock.Instant) -> Action {
    if !wide {
      let layout = row.left + [row.marker] + row.right
      if candidate != layout {
        candidate = layout
        if let unsafeSince, unsafeSince.duration(to: now) >= .seconds(2) {
          return invalid(.unstableLayout, at: now)
        }
        if unsafeSince == nil { unsafeSince = now }
        return .sample
      }
      invalidate()
      wide = true
      return .widen
    }
    invalidate()
    attempts = 0
    lastDiscovery = now
    return .accept
  }

  mutating func invalid(_ reason: Problem, at now: ContinuousClock.Instant) -> Action {
    candidate = nil
    lastDiscovery = nil
    let start = unsafeSince ?? now
    unsafeSince = start
    // Only a previously working layout needs a burst of confirmation reads.
    // A long-lived unresolved item must not cause a permanent fast loop.
    if attempts == 0 && start.duration(to: now) < .seconds(2) { return .sample }
    invalidate()
    wide = false
    let delays: [TimeInterval] = [3, 10, 30, 120]
    let delay = delays[min(attempts, delays.count - 1)]
    attempts = min(attempts + 1, delays.count)
    return .reveal(reason, delay)
  }
}
