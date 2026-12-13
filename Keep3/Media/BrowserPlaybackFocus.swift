import AppKit
import ApplicationServices
import Foundation

enum BrowserPlaybackTarget: String, CaseIterable, Sendable {
  case safari = "com.apple.Safari"
  case safariPreview = "com.apple.SafariTechnologyPreview"
  case edge = "com.microsoft.edgemac"
  case brave = "com.brave.Browser"
  case vivaldi = "com.vivaldi.Vivaldi"

  var bundleIdentifier: String { rawValue }
  var name: String {
    switch self {
    case .safari: "Safari"
    case .safariPreview: "Safari Technology Preview"
    case .edge: "Microsoft Edge"
    case .brave: "Brave"
    case .vivaldi: "Vivaldi"
    }
  }

  var usesCurrentTab: Bool { self == .safari || self == .safariPreview }
}

struct BrowserPlaybackRequest: Equatable, Sendable {
  let browser: BrowserPlaybackTarget
  let processID: Int32
  let title: String

  init?(session: MediaSession, enabled: Bool) {
    guard enabled, let id = session.sourceBundleIdentifier,
      let browser = BrowserPlaybackTarget(rawValue: id),
      let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines),
      !title.isEmpty, title != session.applicationName, title != browser.name,
      session.sessionID.hasPrefix(id + ":"),
      let pid = Int32(session.sessionID.dropFirst(id.count + 1)), pid > 0
    else { return nil }
    self.browser = browser
    processID = pid
    self.title = title
  }

  func matches(_ candidate: String) -> Bool {
    candidate.utf8.count <= MediaSession.maximumMetadataBytes * 2
      && candidate.trimmingCharacters(in: .whitespacesAndNewlines) == title
  }

  var isRunning: Bool {
    guard let app = NSRunningApplication(processIdentifier: processID) else { return false }
    return !app.isTerminated && app.bundleIdentifier == browser.bundleIdentifier
  }
}

/// Called only from an explicit cover click. No browser is launched to check
/// permission. A stale request never redirects a newer player or a locked Mac.
struct BrowserPlaybackFocus: Sendable {
  static let supportedBrowsers = BrowserPlaybackTarget.allCases
  static let safariBundleIdentifier = BrowserPlaybackTarget.safari.bundleIdentifier

  let authorize: @Sendable (BrowserPlaybackRequest) async -> AutomationPermissionOutcome
  let focus: @Sendable (BrowserPlaybackRequest) async -> Bool

  static let live = Self(
    authorize: { request in
      guard request.isRunning else { return .providerNotRunning }
      return await permission(for: request.browser, prompt: true)
    },
    focus: { request in
      guard request.isRunning, !Task.isCancelled else { return false }
      return BrowserTabSelection(request: request).focusUniqueMatch()
    })

  static func safariPermissionStatus() async -> AutomationPermissionOutcome {
    await permissionStatus(for: .safari)
  }

  static func permissionStatus(for target: BrowserPlaybackTarget) async
    -> AutomationPermissionOutcome
  {
    await permission(for: target, prompt: false)
  }

  private static func permission(
    for target: BrowserPlaybackTarget, prompt: Bool
  ) async -> AutomationPermissionOutcome {
    guard
      NSRunningApplication.runningApplications(
        withBundleIdentifier: target.bundleIdentifier
      ).contains(where: { !$0.isTerminated })
    else { return .providerNotRunning }
    let provider = ProviderAutomationTarget(
      bundleIdentifier: target.bundleIdentifier,
      eventClass: UInt32(kCoreEventClass), eventID: UInt32(kAEGetData))
    return SystemAutomationPermissionRequester.permission(for: provider, prompt: prompt)
  }

  @MainActor
  @discardableResult
  func open(
    _ request: BrowserPlaybackRequest,
    isCurrent: @MainActor () -> Bool,
    activate: @MainActor () -> Void
  ) async -> Bool {
    guard !Task.isCancelled, isCurrent() else { return false }
    let permission = await authorize(request)
    guard !Task.isCancelled, isCurrent() else { return false }
    var focused = false
    if permission == .granted {
      focused = await focus(request)
    }
    guard !Task.isCancelled, isCurrent() else { return false }
    activate()
    return focused
  }
}

/// A bounded series of native Apple events to the already-running player PID.
/// Read names only. Do not request addresses, history or page contents.
struct BrowserTabSelection {
  typealias Descriptor = NSAppleEventDescriptor
  typealias Send = (Descriptor, TimeInterval) throws -> Descriptor

  private let request: BrowserPlaybackRequest
  private let send: Send
  private let deadline = ContinuousClock.now.advanced(by: .seconds(2))

  init(
    request: BrowserPlaybackRequest,
    send: @escaping Send = { event, timeout in
      try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
    }
  ) {
    self.request = request
    self.send = send
  }

  func focusUniqueMatch() -> Bool {
    do {
      let windows = try read(
        property: code("ID  "), of: all(code("cwin"), in: .null()))
      guard windows.descriptorType == typeAEList, (1...32).contains(windows.numberOfItems)
      else { return false }
      var match: (window: Descriptor, tab: Descriptor, index: Descriptor)?
      let tabClass = code(request.browser.usesCurrentTab ? "bTab" : "CrTb")
      for position in 1...windows.numberOfItems {
        guard let id = windows.atIndex(position) else { return false }
        let window = try object(
          code("cwin"), form: code("ID  "), data: id, container: .null())
        let names = try read(property: code("pnam"), of: all(tabClass, in: window))
        guard names.descriptorType == typeAEList, names.numberOfItems <= 1_000 else { return false }
        for offset in 0..<names.numberOfItems {
          guard let name = names.atIndex(offset + 1)?.stringValue, request.matches(name)
          else { continue }
          guard match == nil else { return false }
          let index = Descriptor(int32: Int32(offset + 1))
          let tab = try object(tabClass, form: code("indx"), data: index, container: window)
          match = (window, tab, index)
        }
      }

      // Recheck immediately before selection in case a tab moved during the scan.
      guard let match,
        let name = try read(property: code("pnam"), of: match.tab).stringValue,
        request.matches(name)
      else { return false }
      if request.browser.usesCurrentTab {
        try write(property: code("cTab"), of: match.window, value: match.tab)
      } else {
        try write(property: code("acTI"), of: match.window, value: match.index)
      }
      try write(property: code("pidx"), of: match.window, value: Descriptor(int32: 1))
      return true
    } catch {
      return false
    }
  }

  private enum Failure: Error { case unavailable }

  private func code(_ value: String) -> UInt32 {
    value.utf8.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
  }

  private func all(_ type: UInt32, in container: Descriptor) throws -> Descriptor {
    var ordinal = code("all ")
    guard
      let every = Descriptor(
        descriptorType: code("abso"), bytes: &ordinal, length: MemoryLayout<UInt32>.size)
    else { throw Failure.unavailable }
    return try object(type, form: code("indx"), data: every, container: container)
  }

  private func object(
    _ type: UInt32, form: UInt32, data: Descriptor, container: Descriptor
  ) throws -> Descriptor {
    let record = Descriptor.record()
    record.setDescriptor(Descriptor(typeCode: type), forKeyword: code("want"))
    record.setDescriptor(Descriptor(enumCode: form), forKeyword: code("form"))
    record.setDescriptor(data, forKeyword: code("seld"))
    record.setDescriptor(container, forKeyword: code("from"))
    guard let result = record.coerce(toDescriptorType: code("obj ")) else {
      throw Failure.unavailable
    }
    return result
  }

  private func read(property: UInt32, of container: Descriptor) throws -> Descriptor {
    let reply = try event(property: property, of: container, value: nil)
    guard let result = reply.paramDescriptor(forKeyword: keyDirectObject)
    else { throw Failure.unavailable }
    return result
  }

  private func write(property: UInt32, of container: Descriptor, value: Descriptor) throws {
    _ = try event(property: property, of: container, value: value)
  }

  private func event(
    property: UInt32, of container: Descriptor, value: Descriptor?
  ) throws -> Descriptor {
    try Task.checkCancellation()
    let remaining = ContinuousClock.now.duration(to: deadline).components
    let timeout = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
    guard timeout > 0 else { throw Failure.unavailable }
    let target = Descriptor(processIdentifier: request.processID)
    let event = Descriptor(
      eventClass: AEEventClass(kCoreEventClass),
      eventID: AEEventID(value == nil ? kAEGetData : kAESetData),
      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    let specifier = try object(
      code("prop"), form: code("prop"), data: Descriptor(typeCode: property), container: container)
    event.setParam(specifier, forKeyword: keyDirectObject)
    if let value { event.setParam(value, forKeyword: keyAEData) }
    let reply = try send(event, min(timeout, 0.6))
    if let error = reply.paramDescriptor(forKeyword: keyErrorNumber), error.int32Value != 0 {
      throw Failure.unavailable
    }
    return reply
  }
}
