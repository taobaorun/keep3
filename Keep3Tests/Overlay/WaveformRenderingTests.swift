import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class WaveformRenderingTests: XCTestCase {
  private let color = MediaArtworkAccent(red: 0.15, green: 0.74, blue: 0.61)

  private func fixture(_ style: MediaWaveformStyle) -> (NSPanel, WaveformStrip) {
    let size = NSSize(width: style.intrinsicWidth, height: style.maximumHeight)
    let box = CGRect(origin: .zero, size: size)
    let panel = NSPanel(
      contentRect: box, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    let view = WaveformStrip(frame: box)
    panel.contentView = view
    return (panel, view)
  }

  func testLayerSizesAndArtworkChangesStayInsideAllThreeWaveformStyles() throws {
    for style in [MediaWaveformStyle.regular, .notchedCompact, .expanded] {
      let (panel, view) = fixture(style)
      defer { panel.contentView = nil }
      view.configure(style: style, accent: color, seed: 31, meter: nil)
      view.layoutSubtreeIfNeeded()
      let bars = try XCTUnwrap(view.layer?.sublayers)
      XCTAssertEqual(bars.count, style.barCount)
      XCTAssertEqual(
        view.intrinsicContentSize, .init(width: style.intrinsicWidth, height: style.maximumHeight))
      for (i, bar) in bars.enumerated() {
        XCTAssertEqual(
          bar.frame.minX,
          (view.bounds.width - style.intrinsicWidth) / 2 + CGFloat(i)
            * (style.barWidth + style.spacing), accuracy: 0.001)
        XCTAssertEqual(bar.frame.midY, style.maximumHeight / 2, accuracy: 0.001)
        XCTAssertEqual(bar.frame.width, style.barWidth, accuracy: 0.001)
        XCTAssertEqual(bar.cornerRadius, style.barWidth / 2, accuracy: 0.001)
        let animation = try XCTUnwrap(bar.animation(forKey: "wave") as? CAKeyframeAnimation)
        let values = try XCTUnwrap(animation.values as? [CGFloat])
        XCTAssertGreaterThan(values.count, 25)
        XCTAssertEqual(values.first ?? 0, values.last ?? 1, accuracy: 0.001)
        XCTAssertTrue(
          values.allSatisfy { (style.minimumHeight...style.maximumHeight).contains($0) })
      }
      let old = bars[0].backgroundColor
      view.configure(style: style, accent: .fallback, seed: 31, meter: nil)
      XCTAssertEqual(bars, view.layer?.sublayers)
      XCTAssertNotEqual(old, bars[0].backgroundColor)
      XCTAssertNil(view.hitTest(.init(x: 2, y: 2)))
      view.stop()
      XCTAssertTrue(bars.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    }
  }

  func testLiveBandsDoNotRecreateBarsOrAnimateSimulatedLevels() throws {
    let style = MediaWaveformStyle.notchedCompact
    let (panel, view) = fixture(style)
    defer { panel.contentView = nil }
    let meter = IslandAudioMeter()
    view.configure(style: style, accent: color, seed: 9, meter: nil)
    let first = try XCTUnwrap(view.layer?.sublayers)
    let values = (0..<512).map { Float(sin(Double($0) * 2 * Double.pi * 720 / 48000)) }
    values.withUnsafeBufferPointer {
      meter.ingest($0, coefficients: IslandAudioMeter.coefficients(rate: 48000))
    }
    view.configure(style: style, accent: color, seed: 9, meter: meter)
    let bars = try XCTUnwrap(view.layer?.sublayers)
    XCTAssertEqual(first, bars)
    let levels = try XCTUnwrap(meter.levels)
    for (i, lane) in [0, 1, 3, 4, 6, 7].enumerated() {
      XCTAssertEqual(
        bars[i].bounds.height, style.minimumHeight + style.heightRange * CGFloat(levels[lane]),
        accuracy: 0.04)
      XCTAssertNil(bars[i].animation(forKey: "wave"))
    }
    XCTAssertGreaterThan(bars[2].bounds.height, bars[0].bounds.height)
    view.configure(style: style, accent: color, seed: 9, meter: nil)
    XCTAssertNotNil(bars[0].animation(forKey: "wave"))
    panel.contentView = nil
    XCTAssertNil(bars[0].animation(forKey: "wave"))
  }

  func testNativeHostReleasesWaveformWhenRemoved() throws {
    weak var weakMeter: IslandAudioMeter?
    weak var weakView: WaveformStrip?
    autoreleasepool {
      let (panel, view) = fixture(.expanded)
      let meter = IslandAudioMeter()
      weakView = view
      weakMeter = meter
      view.configure(style: .expanded, accent: color, seed: 0, meter: meter)
      panel.contentView = nil
      view.stop()
    }
    XCTAssertNil(weakView)
    XCTAssertNil(weakMeter)
  }

  func testHostContainsExactlyOneNonInteractiveWaveformView() throws {
    let content = MediaWaveformView(
      seed: "player", isPlaying: true, style: .notchedCompact, accent: color
    )
    .environment(\.hostedInIsland, true)
    let host = NSHostingView(rootView: content)
    host.frame = CGRect(x: 0, y: 0, width: 50, height: 24)
    host.layoutSubtreeIfNeeded()
    func bars(_ item: NSView) -> [WaveformStrip] {
      if let view = item as? WaveformStrip { return [view] }
      return item.subviews.flatMap(bars)
    }
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let views = bars(host)
      XCTAssertEqual(views.count, 1)
      XCTAssertEqual(views.first?.layer?.sublayers?.count, 6)
      XCTAssertNil(views.first?.hitTest(.zero))
    }
  }
}
