#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct TerminalViewLineAnchorTests {
    private func makeView() -> TerminalView {
        let view = TerminalView(
            frame: .zero, font: nil,
            options: TerminalOptions(cols: 30, rows: 10, scrollback: 100))
        view.frameDriver.invalidate()
        view.withTerminal { $0.resize(cols: 30, rows: 10) }
        view.feed(text: (0..<60).map { "line \($0)\r\n" }.joined())
        return view
    }

    /// A host that waits for the program's answer may scroll half a screen at
    /// once; any other is held to the wheel's own pace.
    @Test func wheelStepsGoAtOnceOnlyWhenAskedTo() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1006h")
        #expect(view.scrollAsWheel(up: true, lines: 40, isPaced: false) == 40)
        #expect(view.scrollAsWheel(up: true, lines: 40) < 40)
    }

    @Test func aRowReadsToTheEdgeOfANarrowerScreen() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        view.feed(text: "\u{1b}[?1049h\u{1b}[3;1H" + String(repeating: "abcdefgh", count: 8))
        view.setFrameSize(CGSize(width: 320, height: 400))
        let columns = view.terminalDimensions.cols
        #expect(columns < 64)
        view.feed(text: "\u{1b}[3;1Hshort\u{1b}[K")
        #expect(view.rowsText(2..<3) == ["short"])
        #expect(view.rowsCells(2..<3).first?.count == columns)
        #expect(view.rowsAttributedCells(2..<3).first?.count == columns)
    }

    @Test func scrollPlacesTheLineOnTheScreen() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 20))
        #expect(view.state(of: anchor) == .live(row: 20))

        #expect(view.scroll(to: anchor, placingAt: 0))
        #expect(view.viewportTopRow == 20)
        #expect(view.scroll(to: anchor, placingAt: 1))
        #expect(view.viewportTopRow == 11)
        #expect(view.scroll(to: anchor, placingAt: 1.0 / 3))
        #expect(view.viewportTopRow == 17)

        // The place is limited to the rows that there are.
        let first = try #require(view.addLineAnchor(atRow: 0))
        #expect(view.scroll(to: first, placingAt: 0.5))
        #expect(view.viewportTopRow == 0)
    }

    @Test func scrollDoesNothingWithoutALineToShow() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 20))
        let top = view.viewportTopRow
        view.feed(text: "\u{1b}[?1049h")
        #expect(!view.scroll(to: anchor, placingAt: 0))
        view.feed(text: "\u{1b}[?1049l")
        #expect(view.viewportTopRow == top)

        view.removeLineAnchor(anchor)
        #expect(view.row(of: anchor) == nil)
        #expect(!view.scroll(to: anchor, placingAt: 0))
        #expect(view.viewportTopRow == top)
    }

    @Test func aChangeIsReportedOnceForAFrame() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 20))
        view.frameTick()
        var states: [LineAnchor.State] = []
        view.onLineAnchorsChanged = { states.append(view.state(of: anchor)) }

        view.feed(text: "more\r\n")
        view.frameTick()
        #expect(states.isEmpty)

        // Two changes before one frame, and then a frame with none.
        view.feed(text: "\u{1b}[3J")
        view.feed(text: "\u{1b}[2J\u{1b}[H")
        view.frameTick()
        #expect(states == [.lost(.erased)])
        view.frameTick()
        #expect(states.count == 1)
    }

    @Test func noFrameReportsAChangeInsideASynchronizedUpdate() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 55))
        view.frameTick()
        var states: [LineAnchor.State] = []
        view.onLineAnchorsChanged = { states.append(view.state(of: anchor)) }

        view.feed(text: "\u{1b}[?2026h\u{1b}[2J\u{1b}[3J\u{1b}[H")
        view.frameTick()
        #expect(states.isEmpty)
        view.feed(text: (40..<60).map { "line \($0)\r\n" }.joined() + "\u{1b}[?2026l")
        view.frameTick()
        #expect(states == [.live(row: 15)])
    }
}
#endif
