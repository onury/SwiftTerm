#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Testing
@testable import SwiftTerm

/// A host reads each displayed cell's whole attribute, so it can tell text
/// drawn dim (a program's suggestion) from text drawn plain.
@MainActor
@Suite("Rows' attributed cells")
struct RowsAttributedCellsTests {
    @Test func dimAndPlainCellsReadApart() throws {
        let view = TerminalView(frame: .zero, font: nil, options: TerminalOptions(cols: 20, rows: 3))
        view.feed(text: "ab\u{1b}[2mcd\u{1b}[0m")
        let row = try #require(view.rowsAttributedCells(0..<1).first)
        #expect(row.prefix(4).map(\.character) == ["a", "b", "c", "d"])
        #expect(row.prefix(4).map { $0.attribute.style.contains(.dim) } == [false, false, true, true])
        #expect(view.rowsAttributedCells(5..<6).isEmpty)
    }
}
#endif
