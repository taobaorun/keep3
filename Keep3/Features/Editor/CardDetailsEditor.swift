import AppKit
import SwiftUI

/// A plain text note. All emphasis and indentation are local to this view.
struct CardDetailsEditor: View {
  @Binding var text: String
  let accent: Color
  @State private var editing = false
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    DetailsTextContainer(
      text: $text, editing: $editing, accent: accent, highContrast: contrast == .increased,
      dark: scheme == .dark
    )
    .overlay(alignment: .topLeading) {
      if text.isEmpty {
        Text("补充一点想法…")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .padding(.leading, DetailsTextView.inset.width)
          .padding(.top, DetailsTextView.inset.height + 1)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .background {
      let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
      if editing && (reduceTransparency || contrast == .increased) {
        shape.fill(Color(nsColor: .textBackgroundColor))
      } else {
        shape.fill(.primary.opacity(editing ? 0.052 : hovering ? 0.028 : 0))
      }
      shape.strokeBorder(
        accent.opacity(editing ? (contrast == .increased ? 1 : 0.46) : 0),
        lineWidth: 1
      )
    }
    .animation(.easeOut(duration: 0.14), value: editing)
    .animation(.easeOut(duration: 0.12), value: hovering)
    .onHover { hovering = $0 }
  }
}

private struct DetailsTextContainer: NSViewRepresentable {
  @Binding var text: String
  @Binding var editing: Bool
  let accent: Color
  let highContrast: Bool
  let dark: Bool

  func makeNSView(context: Context) -> DetailsTextView {
    let view = DetailsTextView(usingTextLayoutManager: false)
    view.configure()
    return view
  }

  func updateNSView(_ view: DetailsTextView, context: Context) {
    view.onEdit = { text = $0 }
    view.onFocus = { editing = $0 }
    view.display(text, accent: NSColor(accent), highContrast: highContrast, dark: dark)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: DetailsTextView, context: Context
  ) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    return CGSize(width: width, height: nsView.height(for: width))
  }

  static func dismantleNSView(_ view: DetailsTextView, coordinator: ()) {
    view.onEdit = nil
    view.onFocus = nil
  }
}

final class DetailsTextView: NSTextView {
  static let inset = NSSize(width: 10, height: 8)
  private static let bodyFont = NSFont.systemFont(ofSize: 14)
  private static let markerFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
  private var accent: NSColor?
  private var highContrast = false
  private var dark = false
  var onEdit: ((String) -> Void)?
  var onFocus: ((Bool) -> Void)?

  func configure() {
    isRichText = false
    importsGraphics = false
    allowsUndo = true
    drawsBackground = false
    isHorizontallyResizable = false
    isVerticallyResizable = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    textContainerInset = Self.inset
    textContainer?.lineFragmentPadding = 0
    textContainer?.widthTracksTextView = false
    textContainer?.heightTracksTextView = false
    font = Self.bodyFont
    setAccessibilityLabel("事项说明")
    setAccessibilityIdentifier("editor.details")
  }

  func display(_ text: String, accent: NSColor, highContrast: Bool, dark: Bool = false) {
    guard !hasMarkedText() else { return }
    let changed = string != text
    guard changed || self.accent != accent || self.highContrast != highContrast || self.dark != dark
    else { return }
    self.accent = accent
    self.highContrast = highContrast
    self.dark = dark
    insertionPointColor = highContrast ? .labelColor : accent
    if changed { string = text }
    formatParagraphs()
  }

  func height(for width: CGFloat) -> CGFloat {
    guard let layoutManager, let textContainer else { return 36 }
    let available = max(1, width - 2 * Self.inset.width)
    if textContainer.containerSize.width != available {
      textContainer.containerSize = NSSize(width: available, height: .greatestFiniteMagnitude)
    }
    layoutManager.ensureLayout(for: textContainer)
    let bottom = max(
      layoutManager.usedRect(for: textContainer).maxY,
      layoutManager.extraLineFragmentRect.maxY
    )
    return ceil(max(20, bottom)) + 2 * Self.inset.height
  }

  override func setFrameSize(_ newSize: NSSize) {
    let growing = newSize.height > frame.height
    super.setFrameSize(newSize)
    // TextKit first scrolls within the old bounds. Reveal the caret after SwiftUI
    // has applied the new height to the card's single scroll view.
    guard growing, let window, window.firstResponder === self else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window?.firstResponder === self, self.selectedRange().length == 0 else {
        return
      }
      self.scrollRangeToVisible(self.selectedRange())
    }
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    onFocus?(true)
    return true
  }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    onFocus?(false)
    return true
  }

  override func didChangeText() {
    super.didChangeText()
    invalidateIntrinsicContentSize()
    guard !hasMarkedText() else { return }
    formatParagraphs()
    onEdit?(string)
  }

  private func formatParagraphs() {
    guard let textStorage else { return }
    let source = string as NSString
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 20
    style.lineSpacing = 3
    style.paragraphSpacing = 6
    // TextKit caches resolved label colors. Follow the card's SwiftUI appearance
    // explicitly without replacing the string, undo history, or selection.
    let foreground: NSColor = dark ? .white : .black
    let body: [NSAttributedString.Key: Any] = [
      .font: Self.bodyFont,
      .foregroundColor: foreground.withAlphaComponent(highContrast ? 1 : 0.88),
      .paragraphStyle: style,
    ]
    let marker: [NSAttributedString.Key: Any] = [
      .font: Self.markerFont,
      .foregroundColor: highContrast ? foreground : (accent ?? .controlAccentColor),
    ]

    textStorage.beginEditing()
    textStorage.setAttributes(body, range: NSRange(location: 0, length: source.length))
    var start = 0
    while start < source.length {
      let range = source.paragraphRange(for: NSRange(location: start, length: 0))
      defer { start = NSMaxRange(range) }
      guard let prefix = NumberedLine(source.substring(with: range)) else { continue }
      let markerRange = NSRange(location: start, length: prefix.marker.utf16.count)
      textStorage.addAttributes(marker, range: markerRange)
      let prefixRange = NSRange(location: start, length: prefix.length)
      let separator = NSRange(location: NSMaxRange(prefixRange) - 1, length: 1)
      textStorage.addAttribute(.kern, value: 4, range: separator)
      let indented = NSMutableParagraphStyle()
      indented.setParagraphStyle(style)
      indented.headIndent = ceil(textStorage.attributedSubstring(from: prefixRange).size().width)
      textStorage.addAttribute(.paragraphStyle, value: indented, range: range)
    }
    textStorage.endEditing()
    typingAttributes = body
  }

  override func insertNewline(_ sender: Any?) {
    let selection = selectedRange()
    let source = string as NSString
    guard !hasMarkedText(), selectedRanges.count == 1, selection.length == 0,
      selection.location <= source.length
    else { return super.insertNewline(sender) }

    var start = 0
    var end = 0
    source.getParagraphStart(&start, end: nil, contentsEnd: &end, for: selection)
    let line = NSRange(location: start, length: end - start)
    guard selection.location == end, let prefix = NumberedLine(source.substring(with: line))
    else { return super.insertNewline(sender) }

    breakUndoCoalescing()
    if line.length == prefix.length {
      insertText("", replacementRange: line)
    } else if string.count + prefix.next.count + 1 <= FocusItem.maximumDetailsLength {
      insertText("\n" + prefix.next, replacementRange: selection)
    } else {
      super.insertNewline(sender)
    }
  }

  override func cancelOperation(_ sender: Any?) {
    if hasMarkedText() { super.cancelOperation(sender) } else { window?.makeFirstResponder(nil) }
  }
}

/// Preserve the writer's delimiter and spacing. Never renumber existing text.
private struct NumberedLine {
  let marker: String
  let length: Int
  let next: String

  init?(_ line: String) {
    let digits = line.prefix { $0.isASCII && $0.isNumber }
    let rest = line.dropFirst(digits.count)
    guard (1...3).contains(digits.count), let number = Int(digits),
      let delimiter = rest.first, ".、)）．".contains(delimiter)
    else { return nil }
    let space = rest.dropFirst().prefix { $0 == " " }
    guard !space.isEmpty || "、）".contains(delimiter) else { return nil }
    marker = String(digits) + String(delimiter)
    length = marker.utf16.count + space.utf16.count
    next = "\(number + 1)\(delimiter)\(space)"
  }
}
