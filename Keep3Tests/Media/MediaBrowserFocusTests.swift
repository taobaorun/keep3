import AppKit
import ApplicationServices
import XCTest

@testable import Keep3

@MainActor
final class MediaBrowserFocusTests: XCTestCase {
  private typealias Descriptor = NSAppleEventDescriptor

  private func request(
    source: String = BrowserPlaybackFocus.safariBundleIdentifier,
    title: String? = "演出 · Live", enabled: Bool = true, sessionID: String? = nil
  ) throws -> BrowserPlaybackRequest? {
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: sessionID ?? "\(source):42", sourceBundleIdentifier: source,
          title: title, artist: nil, duration: 240, progress: 30, capabilities: ["playPause"])))
    return BrowserPlaybackRequest(session: session, enabled: enabled)
  }

  func testOnlyOptedInExplicitlySupportedSessionsProduceTabRequests() throws {
    XCTAssertNil(try request(enabled: false))
    XCTAssertNil(try request(source: "org.example.Browser"))
    XCTAssertNil(try request(title: nil))
    XCTAssertNil(try request(title: "Safari"))
    XCTAssertNil(try request(title: "   "))
    XCTAssertNil(try request(sessionID: "other:42"))
    XCTAssertNil(try request(sessionID: "com.apple.Safari:0"))
    for target in BrowserPlaybackFocus.supportedBrowsers {
      let request = try XCTUnwrap(request(source: target.bundleIdentifier))
      XCTAssertEqual(request.processID, 42)
      XCTAssertEqual(request.browser, target)
      XCTAssertFalse(request.matches("演出"))
      XCTAssertFalse(request.matches("演出 · Live 第二场"))
      XCTAssertTrue(request.matches(" 演出 · Live "))
    }
  }

  func testDeniedUnavailableOrTimedOutPermissionFallsBackWithoutSendingEvents() async throws {
    let request = try XCTUnwrap(request())
    for outcome: AutomationPermissionOutcome in [
      .denied, .revoked, .notRequested, .missingScriptingSupport, .providerNotRunning, .timedOut,
    ] {
      let focus = BrowserPlaybackFocus(
        authorize: { _ in outcome },
        focus: { _ in
          XCTFail("Denied target should never be queried")
          return false
        })
      var activationCount = 0
      let selected = await focus.open(
        request, isCurrent: { true }, activate: { activationCount += 1 })
      XCTAssertFalse(selected)
      XCTAssertEqual(activationCount, 1)
    }
  }

  func testGrantActivatesApplicationEvenWhenSelectionCannotMatch() async throws {
    let request = try XCTUnwrap(request())
    for matched in [true, false] {
      let focus = BrowserPlaybackFocus(
        authorize: { input in
          XCTAssertEqual(input, request)
          return .granted
        },
        focus: { input in
          XCTAssertEqual(input, request)
          return matched
        })
      var count = 0
      let selected = await focus.open(request, isCurrent: { true }, activate: { count += 1 })
      XCTAssertEqual(selected, matched)
      XCTAssertEqual(count, 1)
    }
  }

  func testSourceChangeDuringPermissionDialogStopsBeforeReadingAnyTitles() async throws {
    let request = try XCTUnwrap(request())
    let focus = BrowserPlaybackFocus(
      authorize: { _ in .granted },
      focus: { _ in
        XCTFail("Stale click must not select a tab")
        return false
      })
    var checks = 0
    let result = await focus.open(request) {
      checks += 1
      return checks == 1
    } activate: {
      XCTFail("Do not focus a stale app")
    }
    XCTAssertFalse(result)
  }

  func testNativeEventsSelectOnlyTheMatchingTabAndWindowWithoutReadingURLs() throws {
    for browser in BrowserPlaybackFocus.supportedBrowsers {
      let request = try XCTUnwrap(request(source: browser.bundleIdentifier))
      var events: [String] = []
      let selection = BrowserTabSelection(request: request) { event, timeout in
        XCTAssertGreaterThan(timeout, 0)
        XCTAssertLessThanOrEqual(timeout, 0.6)
        let data = try XCTUnwrap(event.paramDescriptor(forKeyword: keyDirectObject))
        let property = try XCTUnwrap(data.forKeyword(self.code("seld")))
        events.append(self.string(property.typeCodeValue))
        switch events.count {
        case 1: return self.reply(self.list([.init(int32: 4), .init(int32: 8)]))
        case 2: return self.reply(self.names(["其他音乐"]))
        case 3: return self.reply(self.names(["另一首", "演出 · Live"]))
        case 4: return self.reply(.init(string: "演出 · Live"))
        case 5, 6:
          XCTAssertEqual(event.eventID, kAESetData)
          let window = try XCTUnwrap(data.forKeyword(self.code("from")))
          XCTAssertEqual(window.forKeyword(self.code("seld"))?.int32Value, 8)
          let value = try XCTUnwrap(event.paramDescriptor(forKeyword: keyAEData))
          if events.count == 5 && browser.usesCurrentTab {
            XCTAssertEqual(value.forKeyword(self.code("seld"))?.int32Value, 2)
          } else {
            XCTAssertEqual(value.int32Value, events.count == 5 ? 2 : 1)
          }
          return self.reply(nil)
        default:
          XCTFail("Unexpected event")
          return self.reply(nil)
        }
      }
      XCTAssertTrue(selection.focusUniqueMatch())
      XCTAssertEqual(
        events,
        [
          "ID  ", "pnam", "pnam", "pnam", browser.usesCurrentTab ? "cTab" : "acTI", "pidx",
        ])
    }
  }

  func testMissingDuplicateOrReorderedTabsAreNeverSelected() throws {
    let request = try XCTUnwrap(request())
    for candidates in [["无匹配"], ["演出 · Live", "演出 · Live"], ["演出 · Live"]] {
      var count = 0
      let selection = BrowserTabSelection(request: request) { event, _ in
        XCTAssertEqual(event.eventID, kAEGetData)
        count += 1
        switch count {
        case 1: return self.reply(self.list([.init(int32: 3)]))
        case 2: return self.reply(self.names(candidates))
        default: return self.reply(.init(string: "已更换标签页"))
        }
      }
      XCTAssertFalse(selection.focusUniqueMatch())
    }
  }

  func testTransientSendErrorGivesUpImmediately() throws {
    let request = try XCTUnwrap(request())
    var count = 0
    let selection = BrowserTabSelection(request: request) { _, _ in
      count += 1
      throw CocoaError(.userCancelled)
    }
    XCTAssertFalse(selection.focusUniqueMatch())
    XCTAssertEqual(count, 1)
  }

  private func code(_ text: String) -> UInt32 {
    text.utf8.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
  }

  private func string(_ code: UInt32) -> String {
    withUnsafeBytes(of: code.bigEndian) { String(decoding: $0, as: UTF8.self) }
  }

  private func names(_ titles: [String]) -> Descriptor {
    list(titles.map(Descriptor.init(string:)))
  }

  private func list(_ items: [Descriptor]) -> Descriptor {
    let values = Descriptor.list()
    for item in items { values.insert(item, at: 0) }
    return values
  }

  private func reply(_ data: Descriptor?) -> Descriptor {
    let reply = Descriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEAnswer),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    if let data { reply.setParam(data, forKeyword: keyDirectObject) }
    return reply
  }
}
