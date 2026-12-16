import AppKit
import SwiftUI

struct ApplicationGridLayout {
  let width: CGFloat
  let count: Int

  var columns: Int { min(7, max(1, Int((width - 42) / 52))) }
  var capacity: Int { columns * 2 }
  var pages: Int { max(1, (count + capacity - 1) / capacity) }
  var cellWidth: CGFloat { min(58, max(1, (width - 42) / CGFloat(columns))) }

  func clamped(_ page: Int) -> Int { min(pages - 1, max(0, page)) }
  func rows(page: Int) -> [Range<Int>] {
    let start = clamped(page) * capacity
    let size = min(capacity, count - start)
    guard size > 0 else { return [] }
    guard size > columns else { return [start..<(start + size)] }
    let split = start + (size + 1) / 2
    return [start..<split, split..<(start + size)]
  }

  static func height(camera: CGFloat) -> CGFloat { camera + 140 }
}
