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

  static func decode(_ windows: [[String: Any]]) -> [Self] {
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

  func isHiddenCopy(of known: Self) -> Bool {
    !visible && !known.visible && id != known.id && pid == known.pid && frame == known.frame
      && title == known.title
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
  var onAvailabilityChange: (() -> Void)?
  @Published private(set) var problem: MenuBarMonitor.Problem?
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
  private var observation: NSKeyValueObservation?
  private let reader: MenuBarWindowReader
  private let divider: any MenuBarDivider
  private let timer: any AppTimerScheduling
  private let now: () -> ContinuousClock.Instant
  private var monitor = MenuBarMonitor()
  private var enabled = false
  private var scheduled: (any AppTimerCancellation)?
  private var refresh: Task<Void, Never>?
  private var lastCovered: [StatusWindow] = []
  private var inventory: [StatusWindow] = []
  private var revision: UInt64 = 0
  private var attemptedAlignment = false
  private var applicationRefreshPending = false
  private let observeWorkspace: Bool
  private var canScan: Bool { enabled && surfaceAvailable }

  private let log = Logger(subsystem: "dev.keep3.Keep3", category: "MenuBar")
  private var lastAccess: Bool?
  private var controlNames: [CGWindowID: String] = [:]
  private var lookup: Task<Void, Never>?
  private var lookedUp: Set<CGWindowID> = []

  init(
    defaults: UserDefaults = .standard, preservingExisting: Bool = false,
    reader: MenuBarWindowReader = MenuBarWindowReader(), divider: (any MenuBarDivider)? = nil,
    timer: any AppTimerScheduling = TaskAppTimerScheduler(),
    now: @escaping () -> ContinuousClock.Instant = { .now },
    observeWorkspace: Bool = true
  ) {
    self.reader = reader
    self.divider = divider ?? SystemMenuBarDivider(defaults: defaults)
    self.timer = timer
    self.now = now
    self.observeWorkspace = observeWorkspace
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

  func setActive(_ active: Bool) {
    guard active != enabled else { return }
    guard active else {
      stop()
      return
    }
    enabled = true
    mode = surfaceAvailable ? .checking : .waiting
    if surfaceAvailable { resume() }
  }

  func setSurfaceAvailable(_ available: Bool) {
    guard surfaceAvailable != available else { return }
    surfaceAvailable = available
    guard enabled else { return }
    if available {
      resume()
    } else {
      suspend()
      if mode == .checking { mode = .waiting }
    }
  }

  private func resume() {
    if mode == .waiting { mode = .checking }
    if observeWorkspace {
      // NSWorkspace launch notifications omit LSUIElement and background apps.
      observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
        Task { @MainActor in self?.applicationsChanged() }
      }
    }
    schedule(after: 0.45)
  }

  private func cancelScan() {
    revision &+= 1
    applicationRefreshPending = false
    scheduled?.cancel()
    scheduled = nil
    refresh?.cancel()
    refresh = nil
  }

  private func cancelMove() {
    movement?.cancel()
    movement = nil
    pendingKey = nil
  }

  private func suspend() {
    shortcut.setEnabled(false)
    observation = nil
    cancelScan()
    cancelMove()
    lookup?.cancel()
    lookup = nil
    lookedUp = []
    controlNames = [:]
    monitor.invalidate()
    inventory = []
  }

  func stop() {
    enabled = false
    suspend()
    divider.remove()
    attemptedAlignment = false
    monitor = MenuBarMonitor()
    problem = nil
    clearInventory()
    mode = .inactive
  }

  private func clearInventory() {
    inventory = []
    lastCovered = []
    if !failedIDs.isEmpty { failedIDs = [] }
    if !choices.isEmpty { choices = [] }
    if !icons.isEmpty { icons = [] }
    if unidentifiedControls { unidentifiedControls = false }
    if applicationPage != 0 { applicationPage = 0 }
  }

  func layoutChanged() {
    guard canScan else { return }
    cancelMove()
    monitor.invalidate()
    schedule(after: 0.45)
  }

  func applicationsChanged() {
    // Coalesce from the first event so continuous helper churn cannot
    // indefinitely postpone verification or cancel an in-flight repair.
    guard canScan, pendingKey == nil, !applicationRefreshPending else { return }
    schedule(after: 0.65)
    applicationRefreshPending = true
  }

  func reorganize() {
    guard canScan else { return }
    attemptedAlignment = false
    failedIDs = []
    lookedUp = []
    layoutChanged()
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
    guard mode == .hidden, canScan, monitor.canProbe(at: now()), pendingKey == nil,
      accessibility,
      NSEvent.pressedMouseButtons == 0,
      NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
      let choice = rules.nextChange(in: choices, excluding: failedIDs)
    else { return }
    let item = choice.icon.window
    let collect = rules.desired(choice)
    let plan = currentRow(inventory)?.move(of: item, collect: collect)
    let ids = inventory.map(\.id)
    cancelScan()
    pendingKey = choice.key
    movement = Task { [weak self] in
      // Coalesce fast edits and wait for the settings mouse-up.
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      guard let self, self.mode == .hidden, !Task.isCancelled else { return }
      var dispatched = false
      if self.rules.desired(choice) == collect, let plan {
        dispatched = await plan.perform(using: self.reader)
      }
      if dispatched {
        // Confirm only against known IDs during a drag. The final commit
        // still requires a fresh complete inventory.
        var matched = false
        for _ in 0..<12 {
          do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
          let windows = await self.reader.windows(ids: ids)
          guard !Task.isCancelled else { return }
          let match = self.currentRow(windows)?.side(of: item) == collect
          if matched && match { break }
          matched = match
        }
      }
      guard !Task.isCancelled else { return }
      await self.scan(probe: false)
      guard !Task.isCancelled else { return }
      if self.rules.desired(choice) == collect, self.monitor.canProbe(at: self.now()),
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
    guard canScan, pendingKey == nil else { return }
    schedule(after: 0.1)
  }

  private func currentRow(_ windows: [StatusWindow]) -> MenuBarRow? {
    guard let id = divider.id else { return nil }
    return MenuBarRow.locate(
      in: windows, id: id, pid: getpid(), title: SystemMenuBarDivider.name, previous: lastCovered)
  }

  // One cancellable deadline for UI, workspace changes, recovery and maintenance.
  private func schedule(after delay: TimeInterval, probe: Bool = false) {
    guard canScan else { return }
    cancelScan()
    let scheduledRevision = revision
    scheduled = timer.schedule(after: delay) { [weak self] in
      guard let self, self.canScan, self.revision == scheduledRevision else { return }
      self.scheduled = nil
      self.refresh = Task { [weak self] in
        guard let self, !Task.isCancelled else { return }
        await self.scan(probe: probe)
      }
    }
  }

  private func invalidScan(_ reason: MenuBarMonitor.Problem, unresolved item: StatusWindow? = nil) {
    guard case .reveal(_, let delay) = monitor.invalid(reason, at: now()) else {
      schedule(after: 0.4)
      return
    }
    if problem != reason, let item {
      let bundle = NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier
      let cause: String
      if bundle?.isEmpty != false {
        cause = "missing owner"
      } else if bundle?.hasPrefix("com.apple.") == true {
        cause = "system item"
      } else {
        cause = "app target"
      }
      log.notice(
        "Unresolved menu bar item: \(cause, privacy: .public), window: \(item.id, privacy: .public)"
      )
    }
    reveal(reason, after: delay)
  }

  private func reveal(_ reason: MenuBarMonitor.Problem, after delay: TimeInterval) {
    let previous = problem
    if reason == .missingDivider || reason == .collapsedDivider {
      divider.remove()
    } else {
      divider.setWide(false)
    }
    shortcut.setEnabled(false)
    clearInventory()
    let changed = mode != .unavailable
    if previous != reason {
      problem = reason
      log.notice("Menu bar temporarily visible: \(reason.rawValue, privacy: .public)")
    }
    if changed {
      mode = .unavailable
      onAvailabilityChange?()
    }
    schedule(after: delay)
  }

  private func scan(probe: Bool) async {
    guard canScan, !Task.isCancelled else { return }
    if !divider.installed {
      let windows = await reader.windows()
      guard canScan, !Task.isCancelled else { return }
      guard !windows.isEmpty else {
        invalidScan(.incompleteRow)
        return
      }
      divider.install(using: windows)
      schedule(after: 0.25)
      return
    }
    let cached = probe && monitor.canProbe(at: now()) ? inventory : []
    let id = divider.id
    let sample = await reader.inventory(marker: id, cached: cached, previous: lastCovered)
    guard canScan, !Task.isCancelled else { return }
    guard id == divider.id else {
      invalidScan(.missingDivider)
      return
    }
    guard let sample else {
      schedule(after: MenuBarMonitor.heartbeat, probe: true)
      applyNextChange()
      return
    }
    guard let row = sample.row else {
      invalidScan(.missingDivider)
      return
    }
    if monitor.wide && row.marker.frame.width < MenuBarMove.minimumDividerWidth {
      invalidScan(.collapsedDivider)
      return
    }
    checkPermissions()
    let snapshot = sample.windows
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
    // Realign at most once per installation/recovery. Removing and adding
    // our own narrow item does not require dragging another app's icon.
    let unknown = row.left.first { !openable.contains($0.id) }
    if !monitor.wide, !attemptedAlignment, rules.initialized, !accessibility || unknown != nil,
      let distance = preferredPosition(for: row, choices: next)
    {
      attemptedAlignment = true
      monitor.invalidate()
      divider.reposition(to: distance)
      schedule(after: 0.25)
      return
    }
    if let unknown {
      invalidScan(.unknownOwner, unresolved: unknown)
      return
    }
    guard
      row.canCover(
        windows: snapshot, display: CGDisplayBounds(CGMainDisplayID()),
        previous: lastCovered, canOpen: { openable.contains($0.id) })
    else {
      invalidScan(.incompleteRow)
      return
    }
    switch monitor.valid(row, at: now()) {
    case .sample:
      schedule(after: 0.25)
      return
    case .widen:
      lastCovered = row.left
      updateIcons(row.left)
      divider.setWide(true)
      schedule(after: 0.25)
      return
    case .reveal(let reason, let delay):
      reveal(reason, after: delay)
      return
    case .accept:
      break
    }
    attemptedAlignment = false
    lastCovered = row.left
    inventory = snapshot
    let recovered = mode == .unavailable
    if mode != .hidden {
      mode = .hidden
      log.notice("Menu bar collection verified, hidden items: \(row.left.count, privacy: .public)")
    }
    if problem != nil { problem = nil }
    shortcut.setEnabled(true)
    if next.map(\.icon.window) != choices.map(\.icon.window)
      || next.map(\.key) != choices.map(\.key)
      || next.map(\.collected) != choices.map(\.collected)
    {
      choices = next
    }
    updateIcons(row.left)
    if recovered {
      log.notice("Menu bar collection restored")
      onAvailabilityChange?()
    }
    schedule(after: MenuBarMonitor.heartbeat, probe: true)
    guard !next.isEmpty, pendingKey == nil else { return }
    var updated = rules
    updated.learn(next, preservingExisting: preservingExisting)
    persist(updated)
    if !failedIDs.isEmpty {
      let remaining = failedIDs.intersection(
        next.filter { rules.desired($0) != $0.collected }.map(\.id))
      if remaining != failedIDs { failedIDs = remaining }
    }
    applyNextChange()
  }

  private func preferredPosition(for row: MenuBarRow, choices: [MenuBarChoice]) -> CGFloat? {
    var display = CGDirectDisplayID()
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(row.marker.center, 1, &display, &count) == .success,
      count == 1
    else { return nil }
    let desired = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, rules.desired($0)) })
    return row.preferredDividerPosition(in: CGDisplayBounds(display), collecting: desired)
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
      if !names.isEmpty { self.refreshSettings() }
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
      let application = (app?.executableURL ?? app?.bundleURL)
        .flatMap(ApplicationDestination.applicationURL(for:))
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
    guard !owner.isTerminated, let bundleID = owner.bundleIdentifier else { return nil }
    return ApplicationDestination.launchableURL(
      bundleID: bundleID, bundle: owner.bundleURL, executable: owner.executableURL)
  }

  func destination(for icon: MenuBarIcon) async -> ApplicationDestination? {
    guard canScan, mode == .hidden else { return nil }
    let marker = divider.id
    let sample = await reader.inventory(marker: marker, previous: lastCovered)
    guard !Task.isCancelled, marker == divider.id, canScan, mode == .hidden,
      let current = icons.first(where: { $0.window.matches(icon.window) }),
      sample?.row?.side(of: icon.window) == true,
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

  /// An updater can move the whole app, or replace its executable in place.
  /// Bundle(url:) caches the old executable name for the life of this process.
  /// Use the running path when available and read the current package metadata.
  static func launchableURL(bundleID: String, bundle: URL?, executable: URL?) -> URL? {
    guard !bundleID.isEmpty,
      let app = executable.flatMap(applicationURL(for:)) ?? bundle.flatMap(applicationURL(for:)),
      let info = CFBundleCopyInfoDictionaryForURL(app as CFURL) as? [String: Any],
      let appID = info["CFBundleIdentifier"] as? String, !appID.isEmpty,
      let name = info["CFBundleExecutable"] as? String, !name.isEmpty,
      name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
    else { return nil }
    if appID != bundleID {
      // A login item can own a status icon on behalf of its containing app.
      // Verify the helper too, never pick a similarly named installed copy.
      guard let bundle, bundle.standardizedFileURL.path != app.path,
        applicationURL(for: bundle)?.path == app.path,
        let nested = CFBundleCopyInfoDictionaryForURL(bundle as CFURL) as? [String: Any],
        nested["CFBundleIdentifier"] as? String == bundleID
      else { return nil }
    }
    let entry = app.appendingPathComponent("Contents/MacOS").appendingPathComponent(name)
    guard FileManager.default.isExecutableFile(atPath: entry.path),
      (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    else { return nil }
    return app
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
