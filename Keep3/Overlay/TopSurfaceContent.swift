import Foundation

struct SurfaceAppearance: Equatable, Sendable {
  static let `default` = SurfaceAppearance(
    backgroundOpacity: 0.94,
    itemSwitchEffect: .instant
  )

  let backgroundOpacity: Double
  let itemSwitchEffect: FocusItemSwitchEffect
}

enum FocusItemSwitchTransition: Equatable, Sendable {
  case instant
  case crossfade(duration: TimeInterval)
  case cardFlip(duration: TimeInterval)

  static func resolve(
    effect: FocusItemSwitchEffect,
    level: SurfaceLevel,
    reduceMotion: Bool,
    keyboardNavigationActive: Bool = false
  ) -> Self {
    guard !keyboardNavigationActive else {
      return .instant
    }
    guard level == .compact else {
      return .instant
    }
    guard !reduceMotion else {
      return effect == .instant ? .instant : .crossfade(duration: 0.12)
    }
    switch effect {
    case .instant:
      return .instant
    case .cardFlip:
      return .cardFlip(duration: 0.22)
    }
  }
}

enum FocusExpandedContentClass: Equatable, Sendable {
  case titleOnly
  case supportingContent
}

struct TopSurfaceContent: Equatable, Sendable {
  let item: FocusItem
  let position: Int
  let itemCount: Int
  let isCurrentFocus: Bool
  let scene: CardScene
  let isExpanded: Bool
  let level: SurfaceLevel
  let isHovered: Bool
  let navigationContext: SurfaceNavigationContext
  var appearance: SurfaceAppearance = .default
  var linkedMeeting: CalendarLinkedMeeting?

  let presentationRevision: UInt64

  var transitionIdentity: SurfaceTransitionIdentity {
    SurfaceTransitionIdentity(itemID: item.id, revision: presentationRevision)
  }

  var displayDetails: String? {
    nonempty(item.details)
  }

  var displaySubitems: [String] {
    item.subitems.compactMap(nonempty)
  }

  var expandedContentClass: FocusExpandedContentClass {
    displayDetails == nil && displaySubitems.isEmpty && linkedMeeting == nil
      ? .titleOnly : .supportingContent
  }

  init(
    item: FocusItem,
    position: Int,
    itemCount: Int,
    isCurrentFocus: Bool,
    isExpanded: Bool,
    level: SurfaceLevel? = nil,
    scene: CardScene = .coast,
    appearance: SurfaceAppearance = .default,
    navigationContext: SurfaceNavigationContext? = nil
  ) {
    self.item = item
    self.position = position
    self.itemCount = itemCount
    self.isCurrentFocus = isCurrentFocus
    self.isExpanded = isExpanded
    self.scene = scene
    self.level = level ?? (isExpanded ? .expanded : .compact)
    isHovered = false
    self.appearance = appearance
    self.navigationContext = navigationContext ?? .isolated(.priorities)
    presentationRevision = 0
  }

  init(
    item: FocusItem,
    position: Int,
    itemCount: Int,
    isCurrentFocus: Bool,
    presentation: FocusSurfacePayload,
    scene: CardScene = .coast,
    appearance: SurfaceAppearance = .default
  ) {
    self.item = item
    self.position = position
    self.itemCount = itemCount
    self.isCurrentFocus = isCurrentFocus
    isExpanded = presentation.isExpanded
    self.scene = scene
    level = presentation.level
    isHovered = presentation.isHovered
    self.appearance = appearance
    navigationContext = presentation.navigationContext
    presentationRevision = presentation.revision
  }

  private func nonempty(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

struct SurfaceTransitionIdentity: Hashable, Sendable {
  let itemID: UUID
  let revision: UInt64
}
