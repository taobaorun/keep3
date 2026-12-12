import AppKit
import XCTest

@testable import Keep3

@MainActor
final class CardDetailsEditorTests: XCTestCase {
  private func editor(_ text: String) -> DetailsTextView {
    let view = DetailsTextView(usingTextLayoutManager: false)
    view.configure()
    view.display(text, accent: .systemIndigo, highContrast: false)
    view.frame.size = NSSize(width: 400, height: view.height(for: 400))
    view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
    return view
  }

  func testNumberedNoteRemainsPlainTextWithHangingIndents() throws {
    let text = "1. 调试 🧑🏽‍💻\n普通说明\n12. MCP / Skill\n1.0.6 是版本号"
    let view = editor(text)
    let storage = try XCTUnwrap(view.textStorage)
    let source = text as NSString
    func indent(_ token: String) throws -> CGFloat {
      let offset = source.range(of: token).location
      let style = try XCTUnwrap(
        storage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
      return style.headIndent
    }
    XCTAssertFalse(view.isRichText)
    XCTAssertEqual(view.string, text)
    XCTAssertGreaterThan(try indent("1. 调"), 0)
    XCTAssertGreaterThan(try indent("12."), try indent("1. 调"))
    XCTAssertEqual(try indent("普通"), 0)
    XCTAssertEqual(try indent("1.0."), 0)
    XCTAssertEqual(
      storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemIndigo)
  }

  func testActualLayoutGrowsBeyondFiveLinesAndResizes() {
    let view = editor(String(repeating: "1. 评测环境支持中英文和 emoji 🌱\n", count: 8))
    let wide = view.height(for: 410)
    let narrow = view.height(for: 135)
    XCTAssertGreaterThan(wide, 8 * 20)
    XCTAssertGreaterThan(narrow, wide)
    XCTAssertEqual(view.height(for: 410), wide)
    let one = editor("一行").height(for: 200)
    XCTAssertGreaterThan(editor("一行\n").height(for: 200), one)
    XCTAssertGreaterThan(editor("").height(for: 200), 0)
  }

  func testReturnContinuesAnExplicitListAndExitsAtAnEmptyMarker() {
    let view = editor("9. 测试流程")
    var committed: [String] = []
    view.onEdit = { committed.append($0) }
    view.insertNewline(nil)
    XCTAssertEqual(view.string, "9. 测试流程\n10. ")
    XCTAssertEqual(committed.last, view.string)
    view.insertNewline(nil)
    XCTAssertEqual(view.string, "9. 测试流程\n")
    XCTAssertEqual(committed.last, view.string)
    XCTAssertEqual(view.selectedRange().location, view.string.utf16.count)
  }

  func testChineseListDelimiterAndSpacingArePreserved() {
    for (input, output) in [("1、记录", "2、"), ("2） 复盘", "3） "), ("3.  计划", "4.  ")] {
      let view = editor(input)
      view.insertNewline(nil)
      XCTAssertEqual(view.string, input + "\n" + output)
      view.insertNewline(nil)
      XCTAssertEqual(view.string, input + "\n")
    }
  }

  func testReturnDoesNotChangePlainParagraphsSelectionsOrMidLineEdits() {
    for text in ["1.0.6", "普通说明", "2026. 计划", "链接 https://keep3.local"] {
      let view = editor(text)
      view.insertNewline(nil)
      XCTAssertEqual(view.string, text + "\n")
    }
    let view = editor("1. 甲乙")
    view.setSelectedRange(NSRange(location: 4, length: 0))
    view.insertNewline(nil)
    XCTAssertEqual(view.string, "1. 甲\n乙")
    view.setSelectedRange(NSRange(location: 3, length: 1))
    view.insertNewline(nil)
    XCTAssertEqual(view.string, "1. \n\n乙")
  }

  func testContinuingListDoesNotPushValidTextBeyondLimit() {
    let text = "1. " + String(repeating: "林", count: FocusItem.maximumDetailsLength - 4)
    let view = editor(text)
    view.insertNewline(nil)
    XCTAssertEqual(view.string, text + "\n")
  }

  func testAppearanceChangePreservesSelectionAndDoesNotSave() {
    let view = editor("1. 说明\n2. 继续写")
    let selection = NSRange(location: 3, length: 2)
    view.setSelectedRange(selection)
    view.onEdit = { _ in XCTFail("Presentation changes must not edit the note") }
    view.display(view.string, accent: .systemTeal, highContrast: true)
    XCTAssertEqual(view.selectedRange(), selection)
    XCTAssertEqual(view.string, "1. 说明\n2. 继续写")
  }

  func testSwitchingAppearanceRepaintsBodyWhilePreservingSelection() throws {
    let view = editor("1. 交付提案")
    let selection = NSRange(location: 3, length: 2)
    view.setSelectedRange(selection)
    let storage = try XCTUnwrap(view.textStorage)
    view.onEdit = { _ in XCTFail("Changing appearance must not edit the draft") }
    for dark in [true, false, true] {
      view.display(view.string, accent: .systemIndigo, highContrast: false, dark: dark)
      let color = try XCTUnwrap(
        storage.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor)
      XCTAssertEqual(color, (dark ? NSColor.white : .black).withAlphaComponent(0.88))
      XCTAssertEqual(view.selectedRange(), selection)
    }
  }

  func testMarkedTextSurvivesModelUpdatesAndOnlyCommittedTextIsSaved() {
    let view = editor("1. ")
    var committed: [String] = []
    view.onEdit = { committed.append($0) }
    view.setMarkedText(
      "ping", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: view.selectedRange())
    XCTAssertTrue(view.hasMarkedText())
    view.display("1. ", accent: .systemIndigo, highContrast: false)
    XCTAssertTrue(view.hasMarkedText())
    XCTAssertTrue(committed.isEmpty)
    view.insertText("评", replacementRange: view.markedRange())
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(committed.last, "1. 评")
    XCTAssertEqual(view.string, "1. 评")
  }

  func testUndoRestoresTextWithoutRichFormattingMutations() throws {
    let view = editor("1. 第一条")
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .titled,
      backing: .buffered, defer: false)
    window.contentView = view
    defer { window.orderOut(nil) }
    window.makeFirstResponder(view)
    view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
    let undo = try XCTUnwrap(view.undoManager)
    view.insertNewline(nil)
    XCTAssertEqual(view.string, "1. 第一条\n2. ")
    undo.undo()
    XCTAssertEqual(view.string, "1. 第一条")
    undo.redo()
    XCTAssertEqual(view.string, "1. 第一条\n2. ")
  }
}
