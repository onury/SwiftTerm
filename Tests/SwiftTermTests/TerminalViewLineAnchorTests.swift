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

    private func topRow(_ view: TerminalView) -> Int { view.withTerminal { $0.getTopVisibleRow() } }

    @Test func scrollPlacesTheLineOnTheScreen() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 20))
        #expect(view.state(of: anchor) == .live(row: 20))

        #expect(view.scroll(to: anchor, placingAt: 0))
        #expect(topRow(view) == 20)
        #expect(view.scroll(to: anchor, placingAt: 1))
        #expect(topRow(view) == 11)
        #expect(view.scroll(to: anchor, placingAt: 1.0 / 3))
        #expect(topRow(view) == 17)

        // The place is limited to the rows that there are.
        let first = try #require(view.addLineAnchor(atRow: 0))
        #expect(view.scroll(to: first, placingAt: 0.5))
        #expect(topRow(view) == 0)
    }

    @Test func scrollDoesNothingWithoutALineToShow() throws {
        let view = makeView()
        let anchor = try #require(view.addLineAnchor(atRow: 20))
        let top = topRow(view)
        view.feed(text: "\u{1b}[?1049h")
        #expect(!view.scroll(to: anchor, placingAt: 0))
        view.feed(text: "\u{1b}[?1049l")
        #expect(topRow(view) == top)

        view.removeLineAnchor(anchor)
        #expect(view.row(of: anchor) == nil)
        #expect(!view.scroll(to: anchor, placingAt: 0))
        #expect(topRow(view) == top)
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
