//
//  MarkTests.swift
//  SwiftTermTests
//
//  The host's marks: `markPattern` text drawn in `markColor`, underlined, and
//  found under the pointer as a link. The ranges are computed when a frame is
//  prepared, so these tests go through the snapshot.
//

#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Testing
@testable import SwiftTerm

private final class Quiet: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

@MainActor
@Suite(.serialized)
struct MarkTests {
    static let markColor = NSColor(srgbRed: 0.6, green: 0.3, blue: 0.9, alpha: 1)
    static let pattern = #"P#\d+(?:\.\d+)?"#

    private func makeView() -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200),
                                font: nil,
                                options: TerminalOptions(cols: 40, rows: 10, scrollback: 50))
        view.frameDriver.invalidate()
        view.withTerminal { _ in view.search.visibleMatchTimeLimit = 60_000_000_000 }
        return view
    }

    @discardableResult
    private func refresh(_ snapshot: TerminalSnapshot, from view: TerminalView) -> TerminalSnapshot.RefreshResult {
        view.withTerminal { terminal in
            snapshot.refresh(terminal: terminal, viewState: FrameViewState(view: view),
                             selection: SnapshotSelectionState(selection: view.selection),
                             search: view.search)
        }
    }

    private func attributes(_ snapshot: TerminalSnapshot, view: TerminalView, row: Int,
                            column: Int) -> [NSAttributedString.Key: Any] {
        let context = SnapshotRenderContext(viewState: FrameViewState(view: view), snapshot: snapshot)
        let line = SnapshotTextBuilder().buildAttributedString(
            row: snapshot.rows[row], absoluteRow: snapshot.firstRow + row, context: context)
        for segment in line.segments
            where column >= segment.column && column - segment.column < segment.attributedString.length {
            return segment.attributedString.attributes(at: column - segment.column, effectiveRange: nil)
        }
        Issue.record("no segment at column \(column)")
        return [:]
    }

    private func plainRun(_ snapshot: TerminalSnapshot, view: TerminalView, row: Int,
                          column: Int) -> PlainRun? {
        let context = SnapshotRenderContext(viewState: FrameViewState(view: view), snapshot: snapshot)
        let plain = SnapshotTextBuilder().plainRow(
            row: snapshot.rows[row], absoluteRow: snapshot.firstRow + row, context: context)
        return plain?.runs.first { column >= $0.start && column < $0.end }
    }

    private func sameColor(_ value: Any?, _ expected: NSColor) -> Bool {
        guard let actual = (value as? NSColor)?.usingColorSpace(.sRGB),
              let expected = expected.usingColorSpace(.sRGB) else { return false }
        return abs(actual.redComponent - expected.redComponent) < 0.001
            && abs(actual.greenComponent - expected.greenComponent) < 0.001
            && abs(actual.blueComponent - expected.blueComponent) < 0.001
    }

    @Test func theSnapshotHoldsTheMarksOfTheVisibleRowsOnlyWithAColor() {
        let view = makeView()
        view.feed(text: "P#26.20 is done; P#3 next\r\nno ref here")
        let snapshot = TerminalSnapshot()

        refresh(snapshot, from: view)
        #expect(snapshot.markRows.allSatisfy { $0.isEmpty }, "no pattern, no mark")

        view.markPattern = Self.pattern
        refresh(snapshot, from: view)
        #expect(snapshot.markRows.allSatisfy { $0.isEmpty }, "a pattern with no color marks nothing")

        view.markColor = Self.markColor
        refresh(snapshot, from: view)
        #expect(snapshot.markRows[0] == [0..<7, 17..<20])
        #expect(snapshot.markRows[1].isEmpty)
        #expect(snapshot.searchMatchChangedRows == 0...0, "the marked row is drawn again")

        refresh(snapshot, from: view)
        #expect(snapshot.searchMatchChangedRows == nil, "the same marks are not a change")

        view.markPattern = nil
        refresh(snapshot, from: view)
        #expect(snapshot.markRows.allSatisfy { $0.isEmpty })
    }

    @Test func aMarkIsDrawnInItsColorAndUnderlinedInBothBuilders() {
        let view = makeView()
        view.markPattern = Self.pattern
        view.markColor = Self.markColor
        view.feed(text: "see P#26.20 now")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)

        let marked = attributes(snapshot, view: view, row: 0, column: 5)
        #expect(sameColor(marked[.foregroundColor], Self.markColor))
        #expect(sameColor(marked[.underlineColor], Self.markColor))
        #expect(marked[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
        #expect(marked[.selectionBackgroundColor] == nil, "a mark has no fill")
        let plainText = attributes(snapshot, view: view, row: 0, column: 0)
        #expect(!sameColor(plainText[.foregroundColor], Self.markColor))
        #expect(plainText[.underlineStyle] == nil)

        let run = plainRun(snapshot, view: view, row: 0, column: 5)
        #expect(run?.start == 4 && run?.end == 11)
        #expect(run?.style.underline?.style == .single)
        if case .color(let color)? = run?.style.foreground {
            #expect(sameColor(color, Self.markColor))
        } else {
            Issue.record("the plain run's foreground is not the mark's color")
        }
    }

    @Test func aMarkOverDimTextIsDimmedInBothBuilders() {
        let view = makeView()
        view.markPattern = Self.pattern
        view.markColor = Self.markColor
        // A plain reference, then one in text drawn faint (SGR 2).
        view.feed(text: "P#26.20 \u{1b}[2mP#3 accepted\u{1b}[0m")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        let dimmed = Self.markColor.dimmedColor(towards: view.nativeBackgroundColor)
        #expect(!sameColor(dimmed, Self.markColor))

        for (column, expected) in [(0, Self.markColor), (9, dimmed)] {
            let marked = attributes(snapshot, view: view, row: 0, column: column)
            #expect(sameColor(marked[.foregroundColor], expected), "column \(column)")
            #expect(sameColor(marked[.underlineColor], expected), "column \(column)")
            let run = plainRun(snapshot, view: view, row: 0, column: column)
            if case .color(let color)? = run?.style.foreground {
                #expect(sameColor(color, expected), "column \(column)")
            } else {
                Issue.record("the plain run at column \(column) has no mark color")
            }
            if case .color(let color)? = run?.style.underline?.color {
                #expect(sameColor(color, expected), "column \(column)")
            } else {
                Issue.record("the plain run at column \(column) has no mark underline")
            }
        }
    }

    @Test func theFindBarsHighlightDrawsOverAMark() {
        let view = makeView()
        view.markPattern = Self.pattern
        view.markColor = Self.markColor
        view.highlightsAllSearchMatches = true
        view.searchMatchBackgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        view.feed(text: "P#26.20")
        #expect(view.findNext("26", scrollToResult: false))
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        let found = attributes(snapshot, view: view, row: 0, column: 2)
        #expect(found[.selectionBackgroundColor] != nil)
        let marked = attributes(snapshot, view: view, row: 0, column: 0)
        #expect(sameColor(marked[.foregroundColor], Self.markColor))
    }

    @Test func aMarkIsALinkUnderThePointer() {
        let quiet = Quiet()
        let terminal = Terminal(delegate: quiet, options: TerminalOptions(cols: 60, rows: 4))
        terminal.feed(text: "Now on P#26.21, then ~/x.swift")
        #expect(terminal.link(at: .buffer(Position(col: 9, row: 0)), mode: .explicitAndImplicit) == nil)

        terminal.hostLinkPattern = Self.pattern
        #expect(terminal.link(at: .buffer(Position(col: 9, row: 0)), mode: .explicitAndImplicit) == "P#26.21")
        #expect(terminal.link(at: .buffer(Position(col: 7, row: 0)), mode: .explicitAndImplicit) == "P#26.21")
        #expect(terminal.link(at: .buffer(Position(col: 14, row: 0)), mode: .explicitAndImplicit) == nil,
                "the comma after it is not the link")
        #expect(terminal.link(at: .buffer(Position(col: 24, row: 0)), mode: .explicitAndImplicit) == "~/x.swift",
                "a path is still found beside it")

        terminal.hostLinkPattern = nil
        #expect(terminal.link(at: .buffer(Position(col: 9, row: 0)), mode: .explicitAndImplicit) == nil)
    }

    /// A path may hold spaces, so one that ends a sentence ran on into the
    /// host's link after it, and took the click on both.
    @Test func aPathEndsWhereTheHostsLinkAfterItStarts() {
        let quiet = Quiet()
        let terminal = Terminal(delegate: quiet, options: TerminalOptions(cols: 60, rows: 4))
        terminal.hostLinkPattern = Self.pattern
        let link = { (col: Int, row: Int) in
            terminal.link(at: .buffer(Position(col: col, row: row)), mode: .explicitAndImplicit)
        }
        terminal.feed(text: "run scripts/install.sh. P#1.4 stays\r\nplans/P#4.2.md and P#4.2")
        #expect(link(6, 0) == "scripts/install.sh.")
        #expect(link(23, 0) == nil, "the space between them is neither's")
        for column in 24..<29 {
            #expect(link(column, 0) == "P#1.4", "column \(column)")
        }
        #expect(link(8, 1) == "plans/P#4.2.md", "inside a path's word it is the path's")
        #expect(link(20, 1) == "P#4.2")
    }
}
#endif
