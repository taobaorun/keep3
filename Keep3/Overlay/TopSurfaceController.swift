import AppKit

struct KeyboardSurfaceVisibilityPolicy {
  static func visibleLevel(
    logicalLevel: SurfaceLevel,
    keyboardNavigationActive: Bool
  ) -> SurfaceLevel {
    logicalLevel == .hardware && keyboardNavigationActive
      ? .compact : logicalLevel
  }
}

@MainActor
struct TopSurfaceApplicationRestoration {
  private let restore: () -> Void

  init(restore: @escaping () -> Void) {
    self.restore = restore
  }

  func restoreIfAvailable() {
    restore()
  }

  static func captureFrontmostApplication() -> Self? {
    guard let application = NSWorkspace.shared.frontmostApplication,
      application.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else {
      return nil
    }
    return Self {
      guard !application.isTerminated else {
        return
      }
      application.activate()
    }
  }
}

@MainActor
final class TopSurfaceController {
  private(set) var panel: TopSurfacePanel?
  private let actions: TopSurfaceActions
  private let captureApplicationRestoration: () -> TopSurfaceApplicationRestoration?

  init(
    actions: TopSurfaceActions = .init(),
    captureApplicationRestoration:
      @escaping () -> TopSurfaceApplicationRestoration? = {
        TopSurfaceApplicationRestoration.captureFrontmostApplication()
      }
  ) {
    self.actions = actions
    self.captureApplicationRestoration = captureApplicationRestoration
  }

  var visibleInteractionFrameInScreen: CGRect? {
    guard let panel, panel.isVisible else {
      return nil
    }
    return panel.convertToScreen(panel.rendered.layout.surfaceFrameInPanel)
  }

  var isKeyboardNavigationActive: Bool {
    panel?.isKeyboardNavigationActive == true
  }

  func showOnPrimaryDisplay(
    _ content: TopSurfacePanelContent,
    focusMetrics: SurfaceMetrics
  ) {
    guard let screen = NSScreen.screens.first else {
      remove()
      return
    }
    let layout = content.layout(
      on: DisplayDescriptor(screen: screen),
      focusMetrics: focusMetrics,
      keyboardNavigationActive: isKeyboardNavigationActive
    )
    show(layout: layout, content: content)
  }

  func show(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    if let panel {
      panel.update(layout: layout, content: content)
    } else {
      panel = TopSurfacePanel(layout: layout, content: content, actions: actions)
    }
    panel?.orderFrontRegardless()
  }

  func beginKeyboardNavigation() {
    guard let panel, !panel.isKeyboardNavigationActive else { return }
    panel.beginKeyboardNavigation(restoration: captureApplicationRestoration())
  }

  func performActionWithoutRestoringPreviousApplication(
    _ action: () -> Void
  ) {
    panel?.endKeyboardNavigation(restoringPreviousApplication: false)
    action()
  }

  func endKeyboardNavigation() {
    panel?.endKeyboardNavigation()
  }

  func remove() {
    endKeyboardNavigation()
    panel?.orderOut(nil)
    panel = nil
  }
}

extension TopSurfacePanelContent {
  func layout(
    on display: DisplayDescriptor,
    focusMetrics: SurfaceMetrics,
    keyboardNavigationActive: Bool
  ) -> SurfaceLayout {
    let visibleLevel = KeyboardSurfaceVisibilityPolicy.visibleLevel(
      logicalLevel: level,
      keyboardNavigationActive: keyboardNavigationActive
    )
    switch self {
    case .focus, .calendar:
      let geometry = DisplayGeometry(descriptor: display, metrics: focusMetrics)
      return geometry.sharedEnvelopeLayout(
        containing: geometry.layout(level: visibleLevel),
        companionMetrics: .media
      )
    case .media(let media):
      let geometry = DisplayGeometry(descriptor: display, metrics: .media)
      let layout = geometry.mediaLayout(
        level: visibleLevel,
        trackChangeDirection: media.trackChangeDirection ?? media.trackPeek?.direction,
        showsTrackPeek: media.trackPeek != nil
      )
      return geometry.sharedEnvelopeLayout(
        containing: layout,
        companionMetrics: focusMetrics
      )
    }
  }
}
