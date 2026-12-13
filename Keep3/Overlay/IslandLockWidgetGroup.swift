import AppKit
import CoreGraphics
import Darwin

/// A short-lived, app-owned display group for opt-in widgets. Every panel
/// joins with input disabled. This group only manages display placement.
/// These CoreGraphics entry points are not public API. They must be available
/// as a complete set, including teardown. Never move, enumerate or modify any
/// other application's windows, the user's desktops or the active Space.
@MainActor
final class IslandLockWidgetGroup {
  private struct Functions {
    typealias Connection = @convention(c) () -> UInt32
    typealias Create = @convention(c) (UInt32, Int, CFDictionary?) -> UInt64
    typealias SetLevel = @convention(c) (UInt32, UInt64, Int) -> Void
    typealias Visibility = @convention(c) (UInt32, CFArray) -> Void
    typealias Membership = @convention(c) (UInt32, CFArray, CFArray) -> Void
    typealias Destroy = @convention(c) (UInt32, UInt64) -> Void
    typealias Query = @convention(c) (UInt32, Int32, CFArray) -> Unmanaged<CFArray>?

    let connection: Connection
    let create: Create
    let setLevel: SetLevel
    let show: Visibility
    let add: Membership
    let remove: Membership
    let hide: Visibility
    let destroy: Destroy
    let query: Query?

    static func resolve() -> Functions? {
      guard
        let framework = dlopen(
          "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL)
      else { return nil }
      // Keep the framework reference for the lifetime of the resolved functions.
      guard let connection = dlsym(framework, "CGSMainConnectionID"),
        let create = dlsym(framework, "CGSSpaceCreate"),
        let setLevel = dlsym(framework, "CGSSpaceSetAbsoluteLevel"),
        let show = dlsym(framework, "CGSShowSpaces"),
        let add = dlsym(framework, "CGSAddWindowsToSpaces"),
        let remove = dlsym(framework, "CGSRemoveWindowsFromSpaces"),
        let hide = dlsym(framework, "CGSHideSpaces"),
        let destroy = dlsym(framework, "CGSSpaceDestroy")
      else {
        dlclose(framework)
        return nil
      }
      return Functions(
        connection: unsafeBitCast(connection, to: Connection.self),
        create: unsafeBitCast(create, to: Create.self),
        setLevel: unsafeBitCast(setLevel, to: SetLevel.self),
        show: unsafeBitCast(show, to: Visibility.self),
        add: unsafeBitCast(add, to: Membership.self),
        remove: unsafeBitCast(remove, to: Membership.self),
        hide: unsafeBitCast(hide, to: Visibility.self),
        destroy: unsafeBitCast(destroy, to: Destroy.self),
        query: dlsym(framework, "CGSCopySpacesForWindows").map { unsafeBitCast($0, to: Query.self) }
      )
    }
  }

  private static let functions = Functions.resolve()
  private let api: Functions
  private let owner: UInt32
  private let spaceID: UInt64
  private let widgetIDs: [UInt32]
  private var attached = true

  init?(panels: [IslandLockPanel]) {
    guard !panels.isEmpty, let api = Self.functions else { return nil }
    let ids = panels.compactMap { panel -> UInt32? in
      guard panel.isLockWidget, panel.canBecomeVisibleWithoutLogin,
        panel.ignoresMouseEvents, !panel.canBecomeKey, !panel.canBecomeMain,
        panel.windowNumber > 0
      else { return nil }
      return UInt32(exactly: panel.windowNumber)
    }
    guard ids.count == panels.count, Set(ids).count == ids.count else { return nil }
    let owner = api.connection()
    guard owner != 0 else { return nil }
    let space = api.create(owner, 1, nil)
    guard space != 0 else { return nil }
    self.api = api
    self.owner = owner
    spaceID = space
    widgetIDs = ids
    let ownSpace = [NSNumber(value: space)] as CFArray
    api.setLevel(owner, space, 400)
    api.show(owner, ownSpace)
    api.add(owner, ids.map { NSNumber(value: $0) } as CFArray, ownSpace)
  }

  /// Query membership only for the panels which this instance attached.
  var membershipConfirmed: Bool? {
    guard attached else { return false }
    guard let query = api.query else { return nil }
    for id in widgetIDs {
      // A query limited to ordinary desktops does not include an auxiliary
      // display group. Only ask about this panel and the group we created.
      let auxiliaryGroupMask: Int32 = 0x0f
      guard
        let groups = query(owner, auxiliaryGroupMask, [NSNumber(value: id)] as CFArray)?
          .takeRetainedValue()
          as? [NSNumber]
      else { return nil }
      if !groups.contains(NSNumber(value: spaceID)) { return false }
    }
    return true
  }

  func finish() {
    guard attached else { return }
    attached = false
    let ownSpace = [NSNumber(value: spaceID)] as CFArray
    api.remove(owner, widgetIDs.map { NSNumber(value: $0) } as CFArray, ownSpace)
    api.hide(owner, ownSpace)
    api.destroy(owner, spaceID)
  }
}
