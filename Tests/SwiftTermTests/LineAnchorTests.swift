import Testing

@testable import SwiftTerm

/// Anchors that a host keeps on lines of the normal buffer.
@Suite final class LineAnchorTests {
    private let esc = "\u{1b}"

    private func makeTerminal(cols: Int = 40, rows: Int = 6, scrollback: Int = 100) -> Terminal {
        TerminalTestHarness.makeTerminal(cols: cols, rows: rows, scrollback: scrollback).terminal
    }

    private func text(_ terminal: Terminal, _ row: Int) -> String {
        terminal.normalBuffer.translateBufferLineToString(
            lineIndex: row, trimRight: true, skipNullCellsFollowingWide: true,
            characterProvider: { $0.code == 0 ? " " : $0.getCharacter() })
    }

    /// The text of the row of an anchor, nil when the anchor is lost.
    private func text(_ terminal: Terminal, of anchor: LineAnchor) -> String? {
        terminal.row(of: anchor).map { text(terminal, $0) }
    }

    private func row(_ terminal: Terminal, startingWith prefix: String) -> Int? {
        (0..<terminal.normalBuffer.lines.count).first { text(terminal, $0).hasPrefix(prefix) }
    }

    private func anchor(_ terminal: Terminal, on prefix: String) throws -> LineAnchor {
        let row = try #require(row(terminal, startingWith: prefix))
        return try #require(terminal.addLineAnchor(atRow: row))
    }

    private func lines(_ range: ClosedRange<Int>) -> [String] {
        range.map { "line \($0) has its own number" }
    }

    private func feed(_ terminal: Terminal, _ lines: [String]) {
        terminal.feed(text: lines.map { $0 + "\r\n" }.joined())
    }

    /// The lines as a program prints them that breaks its lines itself.
    private func broken(_ lines: [String], width: Int) -> [String] {
        lines.flatMap { line -> [String] in
            var rows = [""]
            for word in line.split(separator: " ") {
                if !rows[rows.count - 1].isEmpty && rows[rows.count - 1].count + 1 + word.count > width {
                    rows.append("")
                }
                rows[rows.count - 1] += (rows[rows.count - 1].isEmpty ? "" : " ") + word
            }
            return rows
        }
    }

    // MARK: Output and trimming

    @Test func outputMovesTheAnchorUntilItsLineIsTrimmed() throws {
        let terminal = makeTerminal(scrollback: 20)
        feed(terminal, lines(1...25))
        let anchor = try anchor(terminal, on: "line 20 ")
        let first = try #require(terminal.row(of: anchor))

        feed(terminal, lines(26...35))
        #expect(text(terminal, of: anchor) == "line 20 has its own number")
        #expect(try #require(terminal.row(of: anchor)) < first)

        feed(terminal, lines(36...80))
        #expect(terminal.row(of: anchor) == nil)
        #expect(terminal.state(of: anchor) == .lost(.trimmed))

        // The same text later is a different line.
        feed(terminal, lines(15...25))
        #expect(terminal.state(of: anchor) == .lost(.trimmed))
    }

    @Test func aBlankOrMissingRowHasNoAnchor() {
        let terminal = makeTerminal()
        terminal.feed(text: "one\r\n\r\nthree")
        #expect(terminal.addLineAnchor(atRow: 0) != nil)
        #expect(terminal.addLineAnchor(atRow: 1) == nil)
        #expect(terminal.addLineAnchor(atRow: -1) == nil)
        #expect(terminal.addLineAnchor(atRow: terminal.normalBuffer.lines.count) == nil)
    }

    @Test func removingTheLastAnchorLeavesNothingToCheck() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...3))
        let first = try anchor(terminal, on: "line 1 ")
        let second = try anchor(terminal, on: "line 2 ")
        terminal.removeLineAnchor(first)
        #expect(terminal.row(of: first) == nil)
        #expect(terminal.row(of: second) == 1)
        terminal.removeLineAnchor(second)
        #expect(terminal.cold.lineAnchors == nil)
    }

    @Test func clearedAndSmallerScrollbackTrimTheLine() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...30))
        let old = try anchor(terminal, on: "line 10 ")
        let kept = try anchor(terminal, on: "line 24 ")
        let shown = try anchor(terminal, on: "line 29 ")

        terminal.changeScrollback(5)
        #expect(terminal.state(of: old) == .lost(.trimmed))
        #expect(text(terminal, of: kept) == "line 24 has its own number")

        terminal.clearScrollback()
        #expect(terminal.state(of: kept) == .lost(.trimmed))
        #expect(text(terminal, of: shown) == "line 29 has its own number")
    }

    @Test func rowsMovedByAScrollRegionKeepTheirAnchor() throws {
        let terminal = makeTerminal()
        terminal.feed(text: "one\r\ntwo\r\nthree\r\nfour\r\nfive")
        let three = try anchor(terminal, on: "three")
        let one = try anchor(terminal, on: "one")
        terminal.feed(text: "\(esc)[1;1H\(esc)[M")
        #expect(text(terminal, of: three) == "three")
        #expect(terminal.row(of: three) == 1)
        #expect(terminal.state(of: one) == .lost(.erased))
    }

    // MARK: Resize

    @Test func aNewWidthKeepsTheRowOfTheText() throws {
        let terminal = makeTerminal(cols: 40)
        let long = "abcde fghij klmno pqrst uvwxy 01234 56789 second row starts in here"
        feed(terminal, lines(1...3) + [long] + lines(4...12))
        let head = try #require(row(terminal, startingWith: "abcde"))
        let first = try #require(terminal.addLineAnchor(atRow: head))
        // This row starts in the middle of the logical line.
        let second = try #require(terminal.addLineAnchor(atRow: head + 1))
        let start = text(terminal, head + 1).prefix(6)
        let other = try anchor(terminal, on: "line 8 ")

        for cols in [17, 60, 23, 120, 40] {
            terminal.resize(cols: cols, rows: 6)
            #expect(text(terminal, of: first)?.hasPrefix("abcde") == true, "\(cols) columns")
            #expect(text(terminal, of: second)?.contains(start.prefix(5)) == true, "\(cols) columns")
            #expect(text(terminal, of: other)?.hasPrefix("line 8 has") == true, "\(cols) columns")
        }
        #expect(terminal.row(of: first) == head)
        #expect(terminal.row(of: second) == head + 1)
    }

    @Test func aResizeThatTrimsDoesNotMoveTheAnchorToAnotherLine() throws {
        let terminal = makeTerminal(cols: 40, rows: 6, scrollback: 20)
        let long = (1...30).map { "line \($0) is long enough to need two rows" }
        // The last lines are short, so the resize does not change the screen.
        feed(terminal, long + ["a", "b", "c", "d", "e", "f", "g"])
        let anchors = try (14...30).map { try anchor(terminal, on: "line \($0) ") }
        terminal.resize(cols: 25, rows: 6)
        for (number, anchor) in zip(14...30, anchors) {
            let isShown = row(terminal, startingWith: "line \(number) ") != nil
            #expect(text(terminal, of: anchor)?.hasPrefix("line \(number) ") ?? false == isShown)
            if !isShown { #expect(terminal.state(of: anchor) == .lost(.trimmed)) }
        }
        #expect(terminal.row(of: anchors[0]) == nil)
        #expect(terminal.row(of: anchors[16]) != nil)
    }

    @Test func aResizeCutsTheLineOfTheCursorAndKeepsItsAnchor() throws {
        let terminal = makeTerminal(cols: 40)
        feed(terminal, lines(1...3))
        terminal.feed(text: "the cursor stays on this line")
        let anchor = try anchor(terminal, on: "the cursor")
        terminal.resize(cols: 12, rows: 6)
        #expect(text(terminal, of: anchor)?.hasPrefix("the cursor") == true)
    }

    @Test func wideCharactersKeepTheRowOfTheText() throws {
        let terminal = makeTerminal(cols: 21)
        let wide = "漢字仮名交じり文を端末の行に置くと折り返しの位置が変わる"
        feed(terminal, lines(1...2) + [wide] + lines(3...9))
        let head = try #require(row(terminal, startingWith: "漢字"))
        let first = try #require(terminal.addLineAnchor(atRow: head))
        let second = try #require(terminal.addLineAnchor(atRow: head + 1))
        let start = try #require(text(terminal, head + 1).first)
        for cols in [9, 34, 14, 21] {
            terminal.resize(cols: cols, rows: 6)
            #expect(text(terminal, of: first)?.hasPrefix("漢字") == true)
            #expect(text(terminal, of: second)?.contains(start) == true)
        }
        feed(terminal, [])
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        #expect(terminal.row(of: first) == nil)
        let rows = [String(wide.prefix(7)), String(wide.dropFirst(7).prefix(7)), String(wide.dropFirst(14))]
        feed(terminal, lines(1...2) + rows + lines(3...9))
        #expect(text(terminal, of: first)?.hasPrefix("漢字") == true)
        #expect(text(terminal, of: second)?.contains(start) == true)
    }

    // MARK: Erasing

    @Test func anErasedLineIsLost() throws {
        for erase in ["\(esc)[2J", "\(esc)[H\(esc)[J", "\(esc)[2K"] {
            let terminal = makeTerminal()
            terminal.feed(text: "first\r\nsecond")
            let anchor = try anchor(terminal, on: "second")
            terminal.feed(text: erase)
            #expect(terminal.state(of: anchor) == .lost(.erased))
        }
    }

    @Test func eraseScrollbackLosesTheLinesInIt() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...20))
        let old = try anchor(terminal, on: "line 5 ")
        let shown = try anchor(terminal, on: "line 18 ")
        terminal.feed(text: "\(esc)[3J")
        #expect(terminal.state(of: old) == .lost(.erased))
        #expect(text(terminal, of: shown) == "line 18 has its own number")
    }

    @Test func aFullResetLosesTheAnchor() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...20))
        let anchor = try anchor(terminal, on: "line 5 ")
        terminal.feed(text: "\(esc)c")
        #expect(terminal.state(of: anchor) == .lost(.reset))
        // A line at the same row is not the line that was there.
        feed(terminal, (1...20).map { "other \($0)" })
        #expect(terminal.state(of: anchor) == .lost(.reset))
    }

    @Test func otherTextInTheSameRowIsNotTheLine() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...4))
        let anchor = try anchor(terminal, on: "line 3 ")
        terminal.feed(text: "\(esc)[3;1H\(esc)[2Ksomething else")
        #expect(terminal.state(of: anchor) == .lost(.replaced))
    }

    @Test func aLineThatStartsWithTheSameTextIsNotTheLine() throws {
        let terminal = makeTerminal()
        feed(terminal, ["step 0", "step 1", "step 2", "step 3"])
        let anchor = try anchor(terminal, on: "step 1")
        // "step 12" replaces "step 1" in the same row.
        terminal.feed(text: "\(esc)[H\(esc)[2J")
        feed(terminal, ["step 11", "step 12", "step 13"])
        #expect(terminal.row(of: anchor) == nil)
    }

    // MARK: Printing again

    @Test func aProgramThatPrintsItsOutputAgainKeepsTheAnchors() throws {
        let transcript = (1...30).map { "\($0). fact number \($0) tells something about a river and its long way to the sea" }
        for clear in ["\(esc)[2J\(esc)[3J\(esc)[H", "\(esc)c"] {
            for batch in [Int.max, 37] {
                let terminal = makeTerminal(cols: 40, rows: 8, scrollback: 200)
                feed(terminal, broken(transcript, width: 40))
                let heads = try (1...30).map { try anchor(terminal, on: "\($0). fact") }
                let headRow = try #require(terminal.row(of: heads[11]))
                let second = try #require(terminal.addLineAnchor(atRow: headRow + 1))
                let secondWord = try #require(text(terminal, headRow + 1).split(separator: " ").first)

                for cols in [23, 64, 40] {
                    terminal.resize(cols: cols, rows: 8)
                    let output = clear + broken(transcript, width: cols).map { $0 + "\r\n" }.joined()
                    var bytes = Array(output.utf8)[...]
                    while !bytes.isEmpty {
                        terminal.feed(buffer: bytes.prefix(batch))
                        bytes = bytes.dropFirst(batch)
                    }
                    for (index, anchor) in heads.enumerated() {
                        #expect(text(terminal, of: anchor)?.hasPrefix("\(index + 1). fact") == true)
                    }
                    #expect(text(terminal, of: second)?.contains(secondWord) == true)
                    let row = try #require(terminal.row(of: second))
                    #expect((0...3).contains(row - (try #require(terminal.row(of: heads[11])))))
                }
            }
        }
    }

    @Test func anAnchorIsNotSearchedInTheMiddleOfASynchronizedUpdate() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...5))
        let anchor = try anchor(terminal, on: "line 3 ")
        _ = terminal.takeLineAnchorChanges()

        terminal.feed(text: "\(esc)[?2026h\(esc)[2J\(esc)[H")
        #expect(terminal.row(of: anchor) == nil)
        feed(terminal, ["a new first line"] + lines(1...4))
        #expect(!terminal.takeLineAnchorChanges())
        terminal.feed(text: "\(esc)[?2026l")
        #expect(terminal.takeLineAnchorChanges())
        #expect(terminal.row(of: anchor) == 3)
        #expect(text(terminal, of: anchor) == "line 3 has its own number")
    }

    @Test func aLineThatIsNotPrintedAgainIsLost() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...12))
        let gone = try anchor(terminal, on: "line 4 ")
        let kept = try anchor(terminal, on: "line 9 ")
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, lines(7...12))
        #expect(terminal.state(of: gone) == .lost(.erased))
        #expect(text(terminal, of: kept) == "line 9 has its own number")
    }

    /// A program that draws over its screen in place, a progress display, is
    /// output too: a line it wrote over is looked for again as long as the
    /// buffer has rows, and not in every batch after that.
    @Test func aLineDrawnOverInPlaceIsLookedForOnlySoLong() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...12))
        let drawnOver = try anchor(terminal, on: "line 9 ")
        let row = try #require(terminal.row(of: drawnOver))
        let screenRow = row - terminal.normalBuffer.yBase + 1
        func drawOver(_ text: String) { terminal.feed(text: "\(esc)[\(screenRow);1H\(esc)[2K\(text)") }

        // Drawn over, and back at once: found again.
        drawOver("47% done")
        #expect(terminal.state(of: drawnOver) == .lost(.replaced))
        drawOver(lines(9...9)[0])
        #expect(terminal.row(of: drawnOver) == row)

        // Drawn over for longer than the buffer has rows, one batch at a
        // time: then nothing is looked for any more.
        drawOver("48% done")
        #expect(terminal.state(of: drawnOver) == .lost(.replaced))
        for percent in 0..<(terminal.normalBuffer.lines.maxLength + 1) {
            drawOver("\(percent % 100)% done")
        }
        #expect(drawnOver.rowsToSearch == 0)
    }

    @Test func identicalLinesAreToldApartByTheirNeighbors() throws {
        let terminal = makeTerminal()
        let transcript = lines(1...6) + ["same"] + lines(7...14) + ["same"] + lines(15...22)
        feed(terminal, transcript)
        let rows = (0..<terminal.normalBuffer.lines.count).filter { text(terminal, $0) == "same" }
        #expect(rows.count == 2)
        let first = try #require(terminal.addLineAnchor(atRow: rows[0]))
        let second = try #require(terminal.addLineAnchor(atRow: rows[1]))

        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, ["something new"] + transcript)
        #expect(terminal.row(of: first) == rows[0] + 1)
        #expect(terminal.row(of: second) == rows[1] + 1)

        // Only the second one comes again.
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, lines(9...14) + ["same"] + lines(15...22))
        #expect(terminal.row(of: first) == nil)
        #expect(terminal.row(of: second) == 6)
    }

    @Test func identicalLinesWithIdenticalNeighborsAreLost() throws {
        let terminal = makeTerminal()
        let block = lines(1...6) + ["same"] + lines(7...12)
        feed(terminal, block + block)
        let rows = (0..<terminal.normalBuffer.lines.count).filter { text(terminal, $0) == "same" }
        let first = try #require(terminal.addLineAnchor(atRow: rows[0]))
        let second = try #require(terminal.addLineAnchor(atRow: rows[1]))

        // Nothing tells which one a single copy is.
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, block)
        #expect(terminal.row(of: first) == nil)
        #expect(terminal.row(of: second) == nil)
    }

    @Test func aRepeatedLineNeedsTheSameLinesOnBothSides() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...6) + ["same"] + lines(7...12) + lines(1...6) + ["same"] + lines(13...18))
        let row = try #require(row(terminal, startingWith: "same"))
        let first = try #require(terminal.addLineAnchor(atRow: row))
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, lines(1...6) + ["same"] + lines(13...18))
        #expect(terminal.row(of: first) == nil)
    }

    @Test func rowsDrawnAgainWithOtherLinesLoseTheLine() throws {
        // The same text, and text that starts with it, in the same row.
        for text in ["same", "same start"] {
            let terminal = makeTerminal(rows: 8)
            feed(terminal, lines(1...3) + ["same"] + lines(4...6))
            let anchor = try anchor(terminal, on: "same")
            let rows = lines(11...13) + [text] + lines(14...16)
            terminal.feed(text: "\(esc)[H" + rows.map { "\(esc)[2K\($0)\r\n" }.joined())
            #expect(terminal.state(of: anchor) == .lost(.replaced))
        }
    }

    @Test func aCopyThatWasThereBeforeIsNotTheLine() throws {
        let terminal = makeTerminal(rows: 12)
        feed(terminal, lines(1...5) + ["same"])
        let anchor = try #require(terminal.addLineAnchor(atRow: 5))
        feed(terminal, lines(1...5))
        terminal.feed(text: "same")
        terminal.feed(text: "\(esc)[6;1H\(esc)[2K")
        #expect(terminal.state(of: anchor) == .lost(.erased))
    }

    // MARK: A line that is still written

    @Test func anAnchorOnAHalfWrittenLineFollowsIt() throws {
        let terminal = makeTerminal(cols: 30)
        feed(terminal, lines(1...5))
        terminal.feed(text: "the answer is st")
        let anchor = try anchor(terminal, on: "the answer")
        let first = terminal.row(of: anchor)
        for word in ["ill being written ", "and it goes on ", "over a second row"] {
            terminal.feed(text: word)
            #expect(terminal.row(of: anchor) == first)
        }
        terminal.feed(text: "\r\n")
        feed(terminal, lines(6...9))
        #expect(text(terminal, of: anchor)?.hasPrefix("the answer is still") == true)

        // The whole line is kept now, and not only the first part of it.
        let complete = "the answer is still being written and it goes on over a second row"
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, lines(3...5) + ["the answer is st"] + lines(1...5)
            + broken([complete], width: 20) + lines(6...9))
        #expect(terminal.row(of: anchor) == 9)
    }

    @Test func aHalfWrittenNumberIsNotTheLineWithThatNumber() throws {
        let terminal = makeTerminal()
        feed(terminal, (0...11).map { "step \($0)" })
        terminal.feed(text: "step 1")
        let row = terminal.normalBuffer.yBase + terminal.normalBuffer.y
        let anchor = try #require(terminal.addLineAnchor(atRow: row))
        terminal.feed(text: "\(esc)[2J\(esc)[3J\(esc)[H")
        feed(terminal, (0...14).map { "step \($0)" })
        let found = text(terminal, of: anchor)
        #expect(found == nil || found == "step 12")
    }

    // MARK: The alternate screen

    @Test func theAlternateScreenKeepsTheAnchors() throws {
        let terminal = makeTerminal(cols: 40)
        feed(terminal, lines(1...4) + ["a long line that the narrow width breaks"] + lines(5...12))
        let anchor = try anchor(terminal, on: "line 10 ")
        let before = terminal.row(of: anchor)

        terminal.feed(text: "\(esc)[?1049h\(esc)[2J\(esc)[Hfull screen")
        #expect(terminal.addLineAnchor(atRow: 0) == nil)
        #expect(terminal.row(of: anchor) == before)
        terminal.resize(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[2J\(esc)[3Jmore")
        #expect(terminal.row(of: anchor) == before)

        terminal.feed(text: "\(esc)[?1049l")
        #expect(text(terminal, of: anchor)?.hasPrefix("line 10 ") == true)
        #expect(terminal.row(of: anchor) != before)
    }

    @Test func aResizeBehindTheAlternateScreenCanTrimTheLine() throws {
        let terminal = makeTerminal(cols: 40, rows: 6, scrollback: 20)
        feed(terminal, (1...30).map { "line \($0) is long enough to need two rows" } + ["a", "b", "c", "d", "e", "f", "g"])
        let old = try anchor(terminal, on: "line 15 ")
        let new = try anchor(terminal, on: "line 30 ")
        terminal.feed(text: "\(esc)[?1049h")
        terminal.resize(cols: 25, rows: 6)
        terminal.feed(text: "\(esc)[?1049l")
        #expect(terminal.state(of: old) == .lost(.trimmed))
        #expect(text(terminal, of: new)?.hasPrefix("line 30 ") == true)
    }

    // MARK: Cost

    @Test func unchangedRowsAreNotAChange() throws {
        let terminal = makeTerminal()
        feed(terminal, lines(1...20))
        let anchor = try anchor(terminal, on: "line 3 ")
        _ = terminal.takeLineAnchorChanges()
        feed(terminal, lines(21...30))
        #expect(terminal.row(of: anchor) == 2)
        #expect(!terminal.takeLineAnchorChanges())
    }
}
