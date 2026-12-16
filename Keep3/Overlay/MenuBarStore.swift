import AppKit
import ApplicationServices
import OSLog

/// IDs only live for the current WindowServer session. Never save them, app
/// names or icon images to preferences.
struct StatusWindow: Identifiable, Equatable {
  let id: CGWindowID
  let pid: pid_t
  let frame: CGRect
  let visible: Bool
  let name: String
  let title: String

  var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

  static func current() -> [Self] {
    let windows =
      CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0)
      as? [[String: Any]] ?? []
    let layer = Int(CGWindowLevelForKey(.statusWindow))
    return windows.compactMap { row in
      guard row[kCGWindowLayer as String] as? Int == layer,
        let pid = row[kCGWindowOwnerPID as String] as? pid_t,
        let id = row[kCGWindowNumber as String] as? CGWindowID,
        let rect = row[kCGWindowBounds as String] as? [String: CGFloat],
        let x = rect["X"], let y = rect["Y"], let w = rect["Width"], let h = rect["Height"],
        w > 0, (14...80).contains(h)
      else { return nil }
      return Self(
        id: id, pid: pid, frame: CGRect(x: x, y: y, width: w, height: h),
        visible: row[kCGWindowIsOnscreen as String] as? Bool == true,
        name: row[kCGWindowOwnerName as String] as? String ?? "菜单栏项目",
        title: row[kCGWindowName as String] as? String ?? "")
    }
  }

  // Follow one continuous row, even when the window server places it at
  // negative coordinates. The other displays have their own mirror windows.
  static func left(of marker: Self, in windows: [Self]) -> [Self] {
    Array(adjacent(to: marker, in: windows, left: true).reversed())
  }

  static func adjacent(to marker: Self, in windows: [Self], left: Bool) -> [Self] {
    var edge = left ? marker.frame.minX : marker.frame.maxX
    var candidates = windows.filter {
      $0.pid != marker.pid && $0.frame.width > 1 && $0.frame.width < 700
        && abs($0.frame.height - marker.frame.height) < 1
        && abs($0.frame.minY - marker.frame.minY) < 1
    }
    func gap(_ item: Self) -> CGFloat {
      abs((left ? item.frame.maxX : item.frame.minX) - edge)
    }
    var result: [Self] = []
    // WindowServer may keep an invisible copy one point behind the real item.
    // Resolve exact edges first, then tolerate a single point of rounding.
    while let index = candidates.indices.min(by: {
      let a = candidates[$0]
      let b = candidates[$1]
      if gap(a) != gap(b) { return gap(a) < gap(b) }
      return a.visible && !b.visible
    }), gap(candidates[index]) <= 1 {
      let item = candidates.remove(at: index)
      result.append(item)
      edge = left ? item.frame.minX : item.frame.maxX
    }
    return result
  }

  // The first launch leaves the right-hand system cluster where it is.
  static func initialPosition(in windows: [Self], display: CGRect, system: (pid_t) -> Bool)
    -> CGFloat?
  {
    let row = windows.filter {
      $0.visible && abs($0.frame.minY - display.minY) < 1 && display.contains($0.center)
        && $0.frame.midX > display.midX && $0.frame.width < 700
    }.sorted { $0.frame.minX > $1.frame.minX }
    guard let lastApp = row.first(where: { !system($0.pid) }) else { return nil }
    return max(0, display.maxX - lastApp.frame.maxX)
  }

  func matches(_ other: Self) -> Bool {
    id == other.id && pid == other.pid
      && (title.isEmpty || other.title.isEmpty || title == other.title)
  }
}

struct MenuBarIcon: Identifiable {
  let window: StatusWindow
  var id: CGWindowID { window.id }
  let label: String
  let fallback: NSImage?
  var systemSymbol: String?
  var pane: SystemSettingsPane?
}

@MainActor
final class MenuBarStore: NSObject, ObservableObject {
  enum Mode { case inactive, waiting, checking, hidden, unavailable }
  var onUnavailable: (() -> Void)?
  @Published private(set) var mode: Mode = .inactive
  @Published private(set) var icons: [MenuBarIcon] = []
  @Published private(set) var applicationPage = 0
  @Published private(set) var accessibility = false
  @Published private(set) var screenCapture = false

  @Published private(set) var choices: [MenuBarChoice] = []
  @Published private(set) var pendingKey: String?
  @Published private(set) var failedIDs: Set<CGWindowID> = []
  @Published private(set) var unidentifiedControls = false
  @Published private(set) var rules: MenuBarRules
  private static let rulesKey = "island.menuBar.rules.v1"
  let shortcut: ApplicationShortcutController
  private let defaults: UserDefaults
  private let preservingExisting: Bool
  private var movement: Task<Void, Never>?
  private var surfaceAvailable = false
  private var observation: Task<Void, Never>?
  private let log = Logger(subsystem: "dev.keep3.Keep3", category: "MenuBar")
  private var lastAccess: Bool?
  private var controlNames: [CGWindowID: String] = [:]
  private var lookup: Task<Void, Never>?
  private var lookedUp: Set<CGWindowID> = []

  init(defaults: UserDefaults = .standard, preservingExisting: Bool = false) {
    shortcut = ApplicationShortcutController(defaults: defaults)
    self.defaults = defaults
    self.preservingExisting =
      preservingExisting
      || defaults.object(forKey: "NSStatusItem Preferred Position Keep3MenuBarDivider") != nil
    rules =
      defaults.data(forKey: Self.rulesKey)
      .flatMap { try? JSONDecoder().decode(MenuBarRules.self, from: $0) } ?? MenuBarRules()
    super.init()
  }

  private func persist(_ value: MenuBarRules) {
    guard value != rules, let data = try? JSONEncoder().encode(value) else { return }
    rules = value
    defaults.set(data, forKey: Self.rulesKey)
  }

  func setAutomatic(_ enabled: Bool) {
    var updated = rules
    updated.automatic = enabled
    persist(updated)
  }

  private let autosave = "Keep3MenuBarDivider"
  private var divider: NSStatusItem?
  private var refresh: Task<Void, Never>?
  private var lastCovered: [StatusWindow] = []
  private var firstInvalidScan: ContinuousClock.Instant?
  private var markerID: CGWindowID? {
    guard let number = divider?.button?.window?.windowNumber, number > 0 else { return nil }
    return CGWindowID(number)
  }
  private var positionKey: String { "NSStatusItem Preferred Position " + autosave }

  func setActive(_ active: Bool) {
    guard active != (mode != .inactive) else { return }
    if !active {
      stop()
      return
    }
    checkPermissions()
    if defaults.object(forKey: positionKey) == nil,
      let distance = StatusWindow.initialPosition(
        in: StatusWindow.current(), display: CGDisplayBounds(CGMainDisplayID()),
        system: { pid in
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.apple.")
            == true
        })
    {
      defaults.set(Double(distance), forKey: positionKey)
    }
    let marker = NSStatusBar.system.statusItem(withLength: 1)
    divider = marker
    marker.autosaveName = autosave
    mode = surfaceAvailable ? .checking : .waiting
    if surfaceAvailable { scheduleScan() }
    // Pick up new menu extras even when the settings window is closed.
    observation = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        if self?.surfaceAvailable == true { self?.refreshSettings() }
      }
    }
  }

  // The island may temporarily disappear during media changes, full screen,
  // display reconfiguration, lock, or sleep. Keep the divider in place.
  func setSurfaceAvailable(_ available: Bool) {
    guard surfaceAvailable != available else { return }
    surfaceAvailable = available
    shortcut.setEnabled(available && mode == .hidden)
    if mode == .waiting && available { mode = .checking }
    if mode == .checking && !available { mode = .waiting }
    if available && divider != nil { scheduleScan() }
    firstInvalidScan = nil
    if !available {
      movement?.cancel()
      movement = nil
      pendingKey = nil
    }
  }

  func stop() {
    shortcut.setEnabled(false)
    lookup?.cancel()
    lookup = nil
    lookedUp = []
    controlNames = [:]
    movement?.cancel()
    movement = nil
    observation?.cancel()
    observation = nil
    failedIDs = []
    pendingKey = nil
    choices = []
    unidentifiedControls = false
    refresh?.cancel()
    refresh = nil
    lastCovered = []
    firstInvalidScan = nil
    if let divider {
      // AppKit may clear the autosaved position on removal. Preserve only
      // our own divider position, never change another app's preferences.
      let position = defaults.object(forKey: positionKey)
      NSStatusBar.system.removeStatusItem(divider)
      if let position { defaults.set(position, forKey: positionKey) }
    }
    divider = nil
    icons = []
    applicationPage = 0
    mode = .inactive
  }

  func checkPermissions() {
    let trusted = AXIsProcessTrusted()
    let permitted = CGPreflightScreenCaptureAccess()
    if lastAccess != trusted {
      lastAccess = trusted
      log.notice("Menu bar accessibility granted: \(trusted,privacy:.public)")
    }
    if accessibility != trusted {
      accessibility = trusted
      failedIDs = []
      lookup?.cancel()
      lookup = nil
      lookedUp = []
      controlNames = [:]
    }
    if screenCapture != permitted { screenCapture = permitted }
  }

  func beginApplications() {
    applicationPage = 0
    refreshSettings()
  }

  func pageApplications(_ direction: TopSurfaceBrowseDirection, width: CGFloat) {
    let grid = ApplicationGridLayout(width: width, count: icons.count)
    applicationPage = grid.clamped(applicationPage + (direction == .next ? 1 : -1))
  }

  func clampApplicationPage(width: CGFloat) {
    applicationPage = ApplicationGridLayout(width: width, count: icons.count).clamped(
      applicationPage)
  }

  func setCollected(_ value: Bool, for choice: MenuBarChoice) {
    guard mode != .inactive, choices.contains(where: { $0.key == choice.key }) else { return }
    // Accept edits even during authorization or another move.
    // The Applications page reflects only the positions confirmed by WindowServer.
    var updated = rules
    updated.request(choice, collect: value)
    persist(updated)
    failedIDs.remove(choice.id)
    refreshSettings()
  }

  private func applyNextChange() {
    guard mode == .hidden, surfaceAvailable, firstInvalidScan == nil, pendingKey == nil,
      accessibility,
      NSEvent.pressedMouseButtons == 0,
      NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
      let choice = rules.nextChange(in: choices, excluding: failedIDs)
    else { return }
    let item = choice.icon.window
    let collect = rules.desired(choice)
    pendingKey = choice.key
    movement = Task { [weak self] in
      // Coalesce fast edits and wait for the settings mouse-up.
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      guard let self, self.mode == .hidden, !Task.isCancelled else { return }
      var dispatched = false
      if self.firstInvalidScan == nil, self.rules.desired(choice) == collect,
        let plan = self.currentRow()?.move(of: item, collect: collect)
      {
        dispatched = await plan.perform()
      }
      guard !Task.isCancelled, self.mode == .hidden else { return }
      if dispatched {
        // A menu can update asynchronously on each monitor. Require two
        // consistent samples before considering the change complete.
        var matched = false
        for _ in 0..<12 {
          do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
          let current = self.currentRow()?.side(of: item) == collect
          if current && matched { break }
          matched = current
        }
      }
      self.scan(completingMove: true)
      if self.rules.desired(choice) == collect,
        !self.rules.confirmed(choice, collect: collect, after: self.choices)
      {
        self.failedIDs.insert(item.id)
        self.log.notice(
          "Menu bar move not confirmed. Drop dispatched: \(dispatched, privacy:.public)")
      }
      self.pendingKey = nil
      self.movement = nil
      self.applyNextChange()
    }
  }

  func refreshSettings() {
    checkPermissions()
    if divider != nil { scan() }
  }

  private func currentRow(_ windows: [StatusWindow] = StatusWindow.current()) -> MenuBarRow? {
    guard let markerID else { return nil }
    return MenuBarRow.locate(in: windows, id: markerID, pid: getpid(), title: autosave)
  }

  private func scheduleScan() {
    refresh?.cancel()
    refresh = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      self?.scan()
    }
  }

  private func invalidScan() {
    // WindowServer can deliver partial snapshots during a drag or screen change.
    // Never toggle the divider on a single sample or repeatedly try to hide it.
    let start = firstInvalidScan ?? .now
    firstInvalidScan = start
    if start.duration(to: .now) < .seconds(2) {
      scheduleScan()
    } else {
      stop()
      mode = .unavailable
      onUnavailable?()
      log.notice("Menu bar ownership could not be verified. Keeping native icons visible.")
    }
  }

  private func scan(completingMove: Bool = false) {
    guard surfaceAvailable, divider != nil, pendingKey == nil || completingMove else { return }
    let snapshot = StatusWindow.current()
    guard let row = currentRow(snapshot),
      mode == .checking || row.marker.frame.width >= MenuBarMove.minimumDividerWidth
    else {
      invalidScan()
      return
    }
    let windows = row.left + row.right
    let leftIDs = Set(row.left.map(\.id))
    let owners = Dictionary(grouping: windows, by: \.pid)
    var unnamed: [StatusWindow] = []
    var seen = Set<String>()
    var next: [MenuBarChoice] = []
    var openable = Set<CGWindowID>()
    let hasSettings =
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: SystemSettingsPane.bundleID) != nil
    for window in windows {
      guard let owner = NSRunningApplication(processIdentifier: window.pid),
        let bundle = owner.bundleIdentifier, !bundle.isEmpty
      else { continue }
      let system = MenuBarChoice.systemItem(
        bundle: bundle, title: controlNames[window.id] ?? window.title)
      if bundle.hasPrefix("com.apple.") && system == nil {
        if bundle == "com.apple.controlcenter"
          && !["Clock", "BentoBox", "AudioVideoModule", "NowPlaying"].contains(window.title)
        {
          unnamed.append(window)
        }
        continue
      }
      guard system != nil ? hasSettings : Self.launchableApplication(owner) != nil
      else { continue }
      openable.insert(window.id)
      let multiple = (owners[window.pid]?.count ?? 0) > 1
      let suffix = system?.name ?? (multiple ? window.title : "")
      let key = MenuBarChoice.identity(bundle: bundle, suffix: suffix)
      guard seen.insert(key).inserted else { continue }
      let existing = choices.first { $0.key == key }
      let image = existing?.icon.fallback ?? (owner.icon?.copy() as? NSImage)
      let label = system?.name ?? owner.localizedName ?? window.name
      let icon = MenuBarIcon(window: window, label: label, fallback: image)
      next.append(
        MenuBarChoice(
          icon: icon, key: key, symbol: system?.symbol, collected: leftIDs.contains(window.id)))
    }
    next.sort { $0.icon.label.localizedStandardCompare($1.icon.label) == .orderedAscending }
    let unidentified = !unnamed.isEmpty
    if unidentifiedControls != unidentified { unidentifiedControls = unidentified }
    if accessibility && unidentified { resolveSystemNames(unnamed) }
    guard
      row.canCover(
        windows: snapshot, display: CGDisplayBounds(CGMainDisplayID()),
        previous: lastCovered, canOpen: { openable.contains($0.id) })
    else {
      invalidScan()
      return
    }
    lastCovered = row.left
    firstInvalidScan = nil
    if mode == .checking {
      // No application is hidden until its destination has been resolved.
      updateIcons(row.left)
      divider?.length = MenuBarMove.dividerLength
      mode = .hidden
      shortcut.setEnabled(surfaceAvailable)
      scheduleScan()
      return
    }
    if next.map(\.icon.window) != choices.map(\.icon.window)
      || next.map(\.key) != choices.map(\.key)
      || next.map(\.collected) != choices.map(\.collected)
    {
      choices = next
    }
    updateIcons(row.left)
    guard !next.isEmpty, pendingKey == nil else { return }
    var updated = rules
    updated.learn(next, preservingExisting: preservingExisting)
    persist(updated)
    if !failedIDs.isEmpty {
      failedIDs.formIntersection(next.filter { rules.desired($0) != $0.collected }.map(\.id))
    }
    applyNextChange()
  }

  // Window titles are sometimes unavailable without Screen Recording.
  // Only fetch identifiers for Control Center's own status controls.
  private func resolveSystemNames(_ windows: [StatusWindow]) {
    guard lookup == nil, let pid = windows.first?.pid else { return }
    let requests = windows.filter { $0.pid == pid && !lookedUp.contains($0.id) }
    guard !requests.isEmpty else { return }
    lookedUp.formUnion(requests.map(\.id))
    lookup = Task { [weak self] in
      let names = await Self.controlIdentifiers(pid: pid, windows: requests)
      guard !Task.isCancelled, let self else { return }
      self.lookup = nil
      self.controlNames.merge(names) { _, new in new }
      if !names.isEmpty { self.scan() }
    }
  }

  private nonisolated static func controlIdentifiers(pid: pid_t, windows: [StatusWindow]) async
    -> [CGWindowID: String]
  {
    var result: [CGWindowID: String] = [:]
    for element in extras(pid: pid) {
      guard !Task.isCancelled, let rect = bounds(of: element),
        let item = windows.first(where: { rect.contains($0.center) })
      else { continue }
      for key in [kAXIdentifierAttribute, kAXDescriptionAttribute] {
        if let identifier = attribute(element, key) as? String,
          MenuBarChoice.systemItem(bundle: "com.apple.controlcenter", title: identifier) != nil
        {
          result[item.id] = identifier
          break
        }
      }
    }
    return result
  }

  func updateIcons(_ row: [StatusWindow]) {
    var seen = Set<String>()
    let next = row.compactMap { window -> MenuBarIcon? in
      let title = controlNames[window.id] ?? window.title
      let app = NSRunningApplication(processIdentifier: window.pid)
      let bundle = app?.bundleIdentifier ?? ""
      if bundle.isEmpty || bundle.hasPrefix("com.apple."),
        ["Clock", "BentoBox", "AudioVideoModule"].contains(title)
      {
        return nil
      }
      let system = MenuBarChoice.systemItem(bundle: bundle, title: title)
      if bundle.hasPrefix("com.apple.") && system == nil && app?.activationPolicy != .regular {
        return nil
      }
      let key = system?.name ?? (bundle.isEmpty ? String(window.pid) : bundle)
      guard seen.insert(key).inserted else { return nil }
      let previous = icons.first { $0.window.matches(window) }
      let application = app?.bundleURL.flatMap(ApplicationDestination.applicationURL(for:))
      let artwork =
        previous?.fallback ?? application.map { NSWorkspace.shared.icon(forFile: $0.path) }
        ?? app?.icon
      return MenuBarIcon(
        window: window, label: system?.name ?? app?.localizedName ?? window.name,
        fallback: artwork, systemSymbol: system?.symbol, pane: system?.pane)
    }
    if next.map(\.window) != icons.map(\.window) || next.map(\.label) != icons.map(\.label) {
      icons = next
    }
  }

  private static func launchableApplication(_ owner: NSRunningApplication) -> URL? {
    guard !owner.isTerminated, let bundle = owner.bundleURL,
      let app = ApplicationDestination.applicationURL(for: bundle),
      let executable = Bundle(url: app)?.executableURL,
      FileManager.default.isExecutableFile(atPath: executable.path)
    else { return nil }
    return app
  }

  func destination(for icon: MenuBarIcon) -> ApplicationDestination? {
    guard mode == .hidden, let current = icons.first(where: { $0.window.matches(icon.window) }),
      currentRow()?.side(of: icon.window) == true,
      let owner = NSRunningApplication(processIdentifier: icon.window.pid), !owner.isTerminated
    else { return nil }
    if let pane = current.pane { return .settings(pane) }
    return Self.launchableApplication(owner).map(ApplicationDestination.application)
  }

  private nonisolated static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else {
      return nil
    }
    return result
  }

  private nonisolated static func extras(pid: pid_t) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.35)
    guard let bar = attribute(app, kAXExtrasMenuBarAttribute),
      CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let items = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    else { return [] }
    return Array(items.prefix(64))
  }

  private nonisolated static func bounds(of element: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let position = attribute(element, kAXPositionAttribute),
      let dimensions = attribute(element, kAXSizeAttribute),
      CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
      AXValueGetValue(position as! AXValue, .cgPoint, &origin),
      AXValueGetValue(dimensions as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
  }
}

enum ApplicationDestination: Equatable {
  case application(URL)
  case settings(SystemSettingsPane)

  // Status items often belong to an embedded login item or helper.
  static func applicationURL(for url: URL) -> URL? {
    guard url.isFileURL else { return nil }
    var current = url.standardizedFileURL
    var application: URL?
    while current.path != "/" && !current.path.isEmpty {
      if current.pathExtension.lowercased() == "app" { application = current }
      current.deleteLastPathComponent()
    }
    return application
  }

  @MainActor
  func open() {
    switch self {
    case .application(let url):
      Task {
        if let app = await WorkspaceNavigation.open(url) {
          app.activate(options: [.activateAllWindows])
        } else {
          NSSound.beep()
        }
      }
    case .settings(let pane):
      pane.open()
    }
  }
}
