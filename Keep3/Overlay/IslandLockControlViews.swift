import AppKit
import SwiftUI

enum IslandLockControl: String, CaseIterable, Identifiable {
  case previous, toggle, next, seek, volume

  var id: Self { self }

  func isEnabled(for track: IslandLockTrack?) -> Bool {
    guard let track, let controls = track.controls else { return false }
    switch self {
    case .previous: return controls.previous
    case .toggle: return true
    case .next: return controls.next
    case .seek: return controls.seek && track.position(at: .now) != nil
    case .volume: return controls.volume != nil
    }
  }

  func title(playing: Bool) -> String {
    switch self {
    case .previous: "上一首"
    case .toggle: playing ? "暂停" : "播放"
    case .next: "下一首"
    case .seek: "播放进度"
    case .volume: "系统音量"
    }
  }
}

/// The SwiftUI preview and the lock panels share a single set of bounds.
/// These are local, top-down coordinates, converted once for AppKit.
struct IslandLockControlLayout: Equatable {
  let size: CGSize
  let volume: Bool
  var compact: Bool { size.height < (volume ? 222 : 190) }
  var inset: CGFloat { size.width < 290 ? 22 : 30 }
  var header: CGRect {
    CGRect(x: inset, y: compact ? 17 : 23, width: size.width - 2 * inset, height: compact ? 40 : 54)
  }

  var roles: [IslandLockControl] {
    IslandLockControl.allCases.filter { $0 != .volume || volume }
  }

  func rect(_ role: IslandLockControl) -> CGRect {
    switch role {
    case .previous, .next, .toggle:
      let spacing: CGFloat = size.width < 290 ? 55 : 66
      let offset = role == .previous ? -spacing : role == .next ? spacing : 0
      let side: CGFloat = compact ? 36 : 44
      return CGRect(
        x: (size.width - side) / 2 + offset, y: compact ? 91 : 116, width: side, height: side)
    case .seek:
      return CGRect(x: inset, y: compact ? 58 : 78, width: header.width, height: compact ? 20 : 22)
    case .volume:
      return CGRect(x: inset + 29, y: compact ? 133 : 166, width: header.width - 58, height: 24)
    }
  }

  func screenRect(_ role: IslandLockControl, in card: CGRect) -> CGRect {
    let local = rect(role)
    return CGRect(
      x: card.minX + local.minX, y: card.maxY - local.maxY,
      width: local.width, height: local.height)
  }
}

private struct IslandLockScrubber: View {
  let value: Double
  let enabled: Bool
  let label: String
  let submit: (Double) -> Void
  @GestureState private var draft: Double?

  private var fraction: Double { draft ?? value }

  var body: some View {
    GeometryReader { proxy in
      let width = max(1, proxy.size.width)
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.29)).frame(height: draft == nil ? 4 : 6)
        Capsule().fill(.white.opacity(0.96))
          .frame(width: width * fraction, height: draft == nil ? 4 : 6)
        if enabled {
          Circle().fill(.white).frame(width: 10, height: 10)
            .offset(x: max(0, width - 10) * fraction)
            .scaleEffect(draft == nil ? 1 : 1.2)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating($draft) { value, state, _ in
            guard enabled else { return }
            state = min(1, max(0, value.location.x / width))
          }
          .onEnded { value in
            guard enabled, value.location.x.isFinite else { return }
            submit(min(1, max(0, value.location.x / width)))
          })
    }
    .accessibilityRepresentation {
      Slider(
        value: Binding(
          get: { fraction },
          set: { next in
            guard enabled, next.isFinite else { return }
            submit(min(1, max(0, next)))
          }
        ), in: 0...1, step: 0.01
      ) { Text(label) }
      .disabled(!enabled)
      .accessibilityLabel(label)
      .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
    .allowsHitTesting(enabled)
  }
}

struct IslandLockControlView: View {
  @ObservedObject var feed: IslandLockTrackFeed
  let role: IslandLockControl
  var maySubmit: () -> Bool = { true }
  @Environment(\.accessibilityReduceMotion) private var reduced

  @discardableResult
  func commit(token: UUID, value: Double? = nil) -> Bool {
    guard maySubmit(), role.isEnabled(for: feed.track) else { return false }
    let action: IslandLockAction
    switch role {
    case .previous: action = .previous
    case .toggle: action = .toggle
    case .next: action = .next
    case .seek:
      guard let value else { return false }
      action = .seek(value)
    case .volume:
      guard let value else { return false }
      action = .volume(value)
    }
    return feed.submit(.init(token: token, action: action))
  }

  var body: some View {
    if let track = feed.track, let controls = track.controls {
      let enabled = role.isEnabled(for: track)
      let title = role.title(playing: track.playing)
      Group {
        switch role {
        case .seek:
          if let total = track.duration, let initial = track.position(at: .now) {
            TimelineView(.periodic(from: .now, by: 1)) { time in
              IslandLockScrubber(
                value: (track.position(at: time.date) ?? initial) / total,
                enabled: enabled, label: title
              ) { value in
                commit(token: controls.token, value: value)
              }
            }
          }
        case .volume:
          if let volume = controls.volume {
            IslandLockScrubber(value: volume, enabled: enabled, label: title) { value in
              commit(token: controls.token, value: value)
            }
          }
        case .previous, .toggle, .next:
          let center = role == .toggle
          Button {
            commit(token: controls.token)
          } label: {
            Image(
              systemName: center
                ? (track.playing ? "pause.fill" : "play.fill")
                : (role == .previous ? "backward.fill" : "forward.fill")
            )
            .font(.system(size: center ? 21 : 17, weight: .medium))
            .contentTransition(reduced ? .identity : .symbolEffect(.replace))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(center ? 0.17 : 0.05), in: Circle())
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .focusable(false)
          .accessibilityLabel(title)
          .opacity(enabled ? 1 : 0.38)
        }
      }
      .id(controls.token)
      .foregroundStyle(.white)
      .disabled(!enabled)
      .allowsHitTesting(enabled)
      .accessibilityIdentifier("island.lock.control.\(role.rawValue)")
    }
  }
}

struct IslandLockInteractiveCard: View {
  @ObservedObject var feed: IslandLockTrackFeed
  let material: IslandLockMaterial
  let layout: IslandLockControlLayout
  var separateControls = false

  var body: some View {
    if let track = feed.track, let controls = track.controls {
      ZStack(alignment: .topLeading) {
        IslandLockCardSurface(material: material).padding(.horizontal, 12).padding(.vertical, 8)
        IslandLockMusicCard(track: track, material: material).header(compact: layout.compact)
          .frame(width: layout.header.width, height: layout.header.height)
          .position(x: layout.header.midX, y: layout.header.midY)
        if let total = track.duration, let initial = track.position(at: .now) {
          TimelineView(.periodic(from: .now, by: 1)) { time in
            let position = (track.position(at: time.date) ?? initial).rounded(.down)
            HStack {
              Text(MediaSurfacePresentation.timeLabel(position))
              Spacer()
              Text("−" + MediaSurfacePresentation.timeLabel(max(0, total - position)))
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
          }
          .frame(width: layout.header.width, height: 14)
          .position(x: layout.header.midX, y: layout.rect(.seek).maxY + 5)
        } else {
          Text("此来源未提供播放进度").font(.caption).foregroundStyle(.white.opacity(0.8))
            .position(x: layout.header.midX, y: layout.rect(.seek).midY + 4)
        }
        if layout.volume {
          HStack {
            Image(systemName: "speaker.fill").frame(width: 20)
            Spacer()
            if controls.volume == nil {
              Text("请在输出设备上调节音量").font(.caption).lineLimit(1)
              Spacer()
            }
            Image(systemName: "speaker.wave.3.fill").frame(width: 20)
          }
          .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.86))
          .frame(width: layout.header.width)
          .position(x: layout.header.midX, y: layout.rect(.volume).midY)
        }
        if !separateControls {
          ForEach(layout.roles) { role in
            let box = layout.rect(role)
            IslandLockControlView(feed: feed, role: role)
              .frame(width: box.width, height: box.height)
              .position(x: box.midX, y: box.midY)
          }
        }
      }
      .frame(width: layout.size.width, height: layout.size.height)
      .foregroundStyle(.white)
      .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("island.lock.music")
    }
  }
}
