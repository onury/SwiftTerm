//
//  TerminalViewScreenLinesTests.swift
//  SwiftTermTests
//

#if os(macOS)
import AppKit
import Testing

@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct TerminalViewScreenLinesTests {
    /// Answers wheel reports and page keys the way a full-screen program does.
    private final class Program: TerminalViewDelegate {
        weak var view: TerminalView?
        var top = 100
        var scrolls = true
        var sent = 0

        func draw() {
            guard let view else { return }
            let rows = view.terminalDimensions.rows
            var frame = "\u{1b}[?2026h"
            for row in 0..<rows {
                let text = row < rows - 2 ? "\(top + row). line number \((top + row) * 7919 % 10007)" : "foot \(row)"
                frame += "\u{1b}[\(row + 1);1H\u{1b}[2K\(text)"
            }
            view.feed(text: frame + "\u{1b}[?2026l")
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            sent += 1
            guard scrolls else { return }
            let text = String(decoding: data, as: UTF8.self)
            let rows = source.terminalDimensions.rows
            for (key, lines) in [("\u{1b}[<64;", -1), ("\u{1b}[<65;", 1), ("\u{1b}[5~", 4 - rows), ("\u{1b}[6~", rows - 4)] {
                top += lines * (text.components(separatedBy: key).count - 1)
            }
            DispatchQueue.main.async { self.draw() }
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    private func make() -> (TerminalView, Program) {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        let program = Program()
        program.view = view
        view.terminalDelegate = program
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1006h")
        program.draw()
        return (view, program)
    }

    private func wait(_ seconds: TimeInterval = 8, until condition: () -> Bool) async {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    @Test func aRowReadsToTheEdgeOfANarrowerScreen() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        view.feed(text: "\u{1b}[?1049h\u{1b}[3;1H" + String(repeating: "abcdefgh", count: 8))
        view.setFrameSize(CGSize(width: 320, height: 400))
        let columns = view.terminalDimensions.cols
        #expect(columns < 64)
        view.feed(text: "\u{1b}[3;1Hshort\u{1b}[K")
        let cells = view.rowsCells(2..<3)
        #expect(view.rowsText(2..<3) == ["short"])
        #expect(cells.first?.count == columns)
        #expect(view.rowsAttributedCells(2..<3).first?.count == columns)
    }

    @Test func aKeptLineIsFollowedAndTheHostHears() async throws {
        let (view, program) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        #expect(view.viewportRow(of: line) == 8)
        var calls = 0
        view.onScreenLinesChanged = { calls += 1 }
        program.top -= 3
        program.draw()
        await wait { calls > 0 }
        #expect(calls == 1)
        #expect(view.viewportRow(of: line) == 11)
        // A frame that moves nothing is not worth a call.
        program.draw()
        await wait(0.05) { calls > 1 }
        #expect(calls == 1)
        view.removeScreenLine(line)
        #expect(view.viewportRow(of: line) == nil)
    }

    @Test func halfAFrameIsNotLookedAt() throws {
        let (view, _) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        view.feed(text: "\u{1b}[?2026h\u{1b}[2J")
        #expect(view.viewportRow(of: line) == 8)
        view.feed(text: "\u{1b}[?2026l")
        #expect(view.viewportRow(of: line) == nil)
    }

    @Test func aRevealBringsTheLineBack() async throws {
        let (view, program) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        for _ in 0..<12 { program.top += 10; program.draw() }
        #expect(view.viewportRow(of: line) == nil)
        var outcomes: [ScreenLineReveal.Outcome] = []
        view.reveal(line) { outcomes.append($0) }
        await wait { !outcomes.isEmpty }
        let outcome = try #require(outcomes.first)
        guard case .shown = outcome else { Issue.record("\(outcome)"); return }
        #expect(view.viewportRow(of: line) != nil)

        // In view: answered at once, and nothing is sent.
        await wait(0.2) { false }
        program.sent = 0
        view.reveal(line) { outcomes.append($0) }
        #expect(outcomes.count == 2)
        #expect(program.sent == 0)
    }

    @Test func aProgramThatIgnoresTheWheelIsAnsweredSoon() async throws {
        let (view, program) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        for _ in 0..<3 { program.top += 8; program.draw() }
        program.scrolls = false
        var outcome: ScreenLineReveal.Outcome?
        let began = Date()
        view.reveal(line) { outcome = $0 }
        await wait { outcome != nil }
        #expect(outcome == .failed(.ignored))
        #expect(Date().timeIntervalSince(began) < 3)
    }

    @Test func theHostAndTheKeyboardEndAReveal() throws {
        let (view, program) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        for _ in 0..<3 { program.top += 8; program.draw() }
        program.scrolls = false
        var outcomes: [ScreenLineReveal.Outcome] = []
        view.reveal(line) { outcomes.append($0) }
        view.cancelReveal()
        #expect(outcomes == [.cancelled])
        view.reveal(line) { outcomes.append($0) }
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        view.keyDown(with: key)
        #expect(outcomes == [.cancelled, .cancelled])
        view.cancelReveal()
        #expect(outcomes.count == 2)
    }

    /// The view gets another width, and the program draws its text wrapped anew.
    @Test func aNewWidthKeepsTheMark() throws {
        let (view, program) = make()
        let words = (0..<400).map { "word\($0 * 7919 % 10007)" }
        func draw(_ target: TerminalView) {
            let size = target.terminalDimensions
            var lines: [String] = [], line = ""
            for word in words {
                if line.count + word.count + 1 >= size.cols { lines.append(line); line = "" }
                line += (line.isEmpty ? "" : " ") + word
            }
            var frame = "\u{1b}[?2026h"
            for row in 0..<size.rows { frame += "\u{1b}[\(row + 1);1H\u{1b}[2K" + (row < size.rows - 1 ? lines[row + 4] : "foot") }
            target.feed(text: frame + "\u{1b}[?2026l")
        }
        _ = program
        draw(view)
        let line = try #require(view.keepScreenLine(atViewportRow: 6))
        let start = try #require(view.screenLineText(of: line)?.text.split(separator: " ").first)
        let before = view.terminalDimensions
        view.resize(cols: before.cols - 15, rows: before.rows)
        draw(view)
        let row = try #require(view.viewportRow(of: line))
        #expect(view.visibleRowsText(row..<(row + 1)).first?.split(separator: " ").contains(start) ?? false)
    }

    @Test func leavingTheAlternateScreenEndsFollowing() throws {
        let (view, program) = make()
        let line = try #require(view.keepScreenLine(atViewportRow: 8))
        view.feed(text: "\u{1b}[?1049l")
        #expect(view.viewportRow(of: line) == nil)
        #expect(view.keepScreenLine(atViewportRow: 0) == nil)
        var outcome: ScreenLineReveal.Outcome?
        view.reveal(line) { outcome = $0 }
        #expect(outcome == .failed(.screenClosed))
        view.feed(text: "\u{1b}[?1049h")
        program.draw()
        #expect(view.viewportRow(of: line) == nil)
        let other = try #require(view.keepScreenLine(atViewportRow: 3))
        #expect(other != line)
    }

    /// A line kept before the program opened its screen, by its text alone.
    @Test func aLineIsKeptAgainByItsText() throws {
        let (view, program) = make()
        let first = try #require(view.keepScreenLine(atViewportRow: 8))
        let text = try #require(view.screenLineText(of: first))
        let fresh = TerminalView(frame: view.frame)
        program.view = fresh
        fresh.terminalDelegate = program
        let line = try #require(fresh.keepScreenLine(matching: text))
        #expect(fresh.viewportRow(of: line) == nil)
        fresh.feed(text: "\u{1b}[?1049h")
        program.top -= 2
        program.draw()
        #expect(fresh.viewportRow(of: line) == 10)
    }

    /// Cells read from the buffer and cells read from text are the same.
    @Test func rowsReadTheSameFromTheBufferAndFromText() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        let texts = ["plain text", "wide 日本 text", "e\u{301}clair \u{1f469}\u{200d}\u{1f680} x", "a    b"]
        view.feed(text: "\u{1b}[?1049h\u{1b}[H" + texts.joined(separator: "\r\n") + "   \u{1b}[4;1Ha\u{1b}[4;6Hb")
        view.withTerminal { terminal in
            for (row, text) in texts.enumerated() {
                let read = ScreenRow(terminal.displayBuffer.lines[terminal.displayBuffer.yDisp + row], columns: terminal.cols)
                #expect(read == ScreenRow(text), "\(text)")
                #expect(read.text == text)
            }
        }
    }
}
#endif
