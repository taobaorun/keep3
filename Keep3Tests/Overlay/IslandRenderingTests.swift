import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class IslandRenderingTests: XCTestCase {
  func testNativeIslandRenderStates() throws {
    let snapshot = NSHostingView(
      rootView: IslandTestSheet()
        .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
        .environment(\.colorScheme, .light)
        .environment(\.displayScale, 2))
    // AppKit-backed scroll views do not draw in a standalone ImageRenderer.
    // Cache our own unpresented view so the selected agenda is in the proof.
    let size = snapshot.fittingSize
    snapshot.frame = CGRect(origin: .zero, size: size)
    snapshot.layoutSubtreeIfNeeded()
    snapshot.displayIfNeeded()
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
        pixelsHigh: Int(ceil(size.height)) * 2, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ))
    bitmap.size = size
    snapshot.cacheDisplay(in: snapshot.bounds, to: bitmap)
    let image = try XCTUnwrap(bitmap.cgImage)
    XCTAssertEqual(image.width, 2224)
    XCTAssertGreaterThan(image.height, 1200)
    let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
    attachment.name = "Keep3-Island"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

/// Render the shipping SwiftUI views, with only the sample inputs and their
/// desktop backdrop supplied by this test. Never capture the actual desktop.
private struct IslandTestSheet: View {
  let style = TopSurfacePresentationStyle.notchAttached(notchSize: CGSize(width: 185, height: 32))
  let track = MediaSession.normalize(
    .init(
      sessionID: "sample", sourceBundleIdentifier: "com.apple.Music",
      title: "Across the Shore", artist: "Northbound", album: "June",
      applicationName: "音乐", duration: 256, progress: 94,
      capabilities: ["previous", "playPause", "next", "seek"]))
  private var event: CalendarEvent {
    let start = Date.now.addingTimeInterval(600)
    return CalendarEvent(
      id: "review", title: "夏日展览设计评审", startDate: start,
      endDate: start.addingTimeInterval(1800), isAllDay: false,
      source: .init(id: "work", name: "工作", rgb: 0x5ddab1),
      meeting: MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij")))
  }

  private var calendar: CalendarSurfacePayload {
    .init(
      state: .content(events: [event], isRefreshing: false, refreshFailure: nil),
      level: .expanded, revision: 1)
  }

  func music(_ expanded: Bool, peek: Bool = false) -> MediaSurfacePayload {
    MediaSurfacePayload(
      sessionID: "sample", contentRevision: 1, isExpanded: expanded,
      areControlsEnabled: true, session: track, playbackState: .playing,
      trackPeek: peek
        ? .init(direction: .next, title: "Across the Shore", artist: "Northbound") : nil,
      navigationContext: .init(
        availableComponents: [.media, .priorities, .calendar], transitionCause: .gesture))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(alignment: .firstTextBaseline) {
        Text("Keep3").font(.system(size: 33, weight: .bold, design: .rounded))
        Text("屏幕顶部").font(.title2.weight(.semibold))
        Spacer()
        Text("1.3.1").font(.body.monospacedDigit()).foregroundStyle(.secondary)
      }
      row {
        sample("正在播放", height: 100) {
          player(music(false), width: 273, height: 32)
        }
        sample("切歌速览", height: 100) {
          player(music(false, peek: true), width: 273, height: 64)
        }
      }
      row {
        sample("调节音量", height: 92) {
          IslandNoticeView(
            notice: .volume(level: 72, muted: false), style: style,
            size: .init(width: 369, height: 32), onOpen: {})
        }
        sample("日程提醒", height: 92) {
          IslandNoticeView(
            notice: .calendar(event), style: style,
            size: .init(width: 315, height: 64), onOpen: {})
        }
      }
      row {
        sample("播放器", height: 240) {
          player(music(true), width: 344, height: 175)
        }
        sample("播放与日程", height: 240) {
          IslandPairView(
            media: music(true), calendar: calendar, style: style,
            size: .init(width: 428, height: 196), actions: .init())
        }
      }
      row {
        sample("日历", height: 286) {
          CalendarSurfaceView(
            payload: calendar, presentationStyle: style,
            surfaceSize: .init(width: 399, height: 189), onActivateSurface: {},
            onRequestKeyboardNavigation: {}, onSurfaceNavigation: { _ in })
        }
        sample("锁屏控制 · 可选开启", height: 286) {
          IslandLockExample(material: .glass, feed: .demo(.demo())).frame(width: 510).padding(
            .top, 14)
        }
      }
      row {
        sample("设备与电量", height: 115) {
          IslandNoticeView(
            notice: .connected("AirPods Pro 2"), style: style,
            size: .init(width: 335, height: 64), onOpen: {}
          )
          .environment(\.islandOptions, .init(device: .example(.seal)))
        }
        sample("工作专注", height: 115) {
          IslandNoticeView(
            notice: .focus(true), style: style, size: .init(width: 335, height: 32), onOpen: {}
          )
          .environment(\.islandOptions, .init(focused: true, focusProfile: .work))
        }
      }
    }
    .environment(\.islandOptions, .init(canPair: true))
    .padding(36).frame(width: 1112).background(Color(nsColor: .windowBackgroundColor))
  }

  private func player(_ source: MediaSurfacePayload, width: CGFloat, height: CGFloat) -> some View {
    MediaSurfaceView(
      payload: source, presentationStyle: style, surfaceSize: CGSize(width: width, height: height),
      onAction: { _ in }, onActivateSurface: {}, onRequestKeyboardNavigation: {},
      onSurfaceNavigation: { _ in }
    )
    .frame(width: width, height: height)
  }

  private func row<V: View>(@ViewBuilder _ views: () -> V) -> some View {
    HStack(alignment: .top, spacing: 20, content: views)
  }

  private func sample<V: View>(_ name: String, height: CGFloat, @ViewBuilder _ view: () -> V)
    -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(name).font(.system(size: 14, weight: .medium))
      ZStack(alignment: .top) {
        LinearGradient(
          colors: [
            Color(red: 0.65, green: 0.79, blue: 0.84),
            Color(red: 0.93, green: 0.87, blue: 0.74),
          ],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        Rectangle().fill(.white.opacity(0.16)).frame(height: 37)
        view()
      }
      .frame(width: 510, height: height)
      .clipShape(.rect(cornerRadius: 14))
    }
  }
}
