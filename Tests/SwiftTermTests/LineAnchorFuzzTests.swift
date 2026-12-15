import Testing

@testable import SwiftTerm

extension LongComputingTests {
/// Random output over anchored lines. Each line of the model is printed in a
/// color that is its number, so a row shows which line it is, also when two
/// lines have the same text. An anchor does not compare colors.
@Suite final class LineAnchorFuzzTests {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private final class Model {
        struct Kept {
            let anchor: LineAnchor
            let line: Int
        }

        let terminal: Terminal
        var random: Random
        var lines: [String] = []
        var kept: [Kept] = []
        /// The part of the last line that is not printed yet.
        var rest: Substring = ""
        let repeats: Bool
        var live = 0
        var lost = 0
        var wrong: [String] = []
        var log: [String] = []

        init(seed: UInt64, repeats: Bool) {
            random = Random(state: seed)
            self.repeats = repeats
            terminal = TerminalTestHarness.makeTerminal(
                cols: 40, rows: 10, scrollback: 60).terminal
        }

        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }

        func color(_ line: Int) -> String { "\u{1b}[38;2;\(line >> 16 & 255);\(line >> 8 & 255);\(line & 255)m" }

        func makeLine() -> String {
            if repeats && chance(50) {
                return ["done", "ok", "Proceed? yes", "a longer line that comes again and wraps on the narrow widths"]
                    .randomElement(using: &random)!
            }
            let words = ["alpha", "beta", "語言文字", "gamma-delta", "e", "https://example.com/a/path", "12", "1"]
            var text = "line \(lines.count)"
            for _ in 0..<Int.random(in: 0..<12, using: &random) {
                text += " " + words.randomElement(using: &random)!
            }
            return text
        }

        func finishLine() {
            terminal.feed(text: color(lines.count - 1) + rest + "\r\n")
            rest = ""
        }

        func printLines(_ count: Int) {
            if !rest.isEmpty { finishLine() }
            for _ in 0..<count {
                lines.append(makeLine())
                terminal.feed(text: color(lines.count - 1) + lines[lines.count - 1] + "\r\n")
            }
        }

        func printHalfLine() {
            if !rest.isEmpty { finishLine() }
            let line = makeLine()
            lines.append(line)
            let split = line.index(line.startIndex, offsetBy: Int.random(in: 1...line.count, using: &random))
            rest = line[split...]
            terminal.feed(text: color(lines.count - 1) + line[..<split])
            if rest.isEmpty { terminal.feed(text: "\r\n") }
        }

        /// The text of a line broken into rows by the program.
        func rows(of line: Int, width: Int) -> [String] {
            var rows: [String] = []
            var row = ""
            var used = 0
            for word in lines[line].split(separator: " ") {
                let cells = word.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) }
                if used > 0 && used + 1 + cells > width {
                    rows.append(row)
                    row = ""
                    used = 0
                }
                row += (used > 0 ? " " : "") + word
                used += (used > 0 ? 1 : 0) + cells
            }
            rows.append(row)
            return rows.map { color(line) + $0 }
        }

        /// Erases the screen, or all, and prints the last lines again.
        func printAgain() {
            rest = ""
            let first = chance(60) ? 0 : Int.random(in: 0...lines.count, using: &random)
            var output = ["\u{1b}[2J\u{1b}[H", "\u{1b}[H\u{1b}[J", "\u{1b}[2J\u{1b}[3J\u{1b}[H", ""]
                .randomElement(using: &random)!
            // A reset is a batch of its own: it also resets the parser, which
            // then forgets a sequence that the batch ends in.
            if output.isEmpty { terminal.feed(text: "\u{1b}c") }
            let isSynchronized = chance(40)
            if isSynchronized { output = "\u{1b}[?2026h" + output }
            let hardWraps = chance(60)
            for line in first..<max(lines.count, first) {
                let rows = hardWraps ? self.rows(of: line, width: terminal.cols) : [color(line) + lines[line]]
                output += rows.joined(separator: "\r\n") + "\r\n"
            }
            if isSynchronized { output += "\u{1b}[?2026l" }
            var bytes = Array(output.utf8)[...]
            let size = chance(50) ? bytes.count : Int.random(in: 20...400, using: &random)
            while !bytes.isEmpty {
                terminal.feed(buffer: bytes.prefix(size))
                bytes = bytes.dropFirst(size)
                check("print again")
            }
        }

        /// Draws the last lines again over the screen, moved by some rows, as a
        /// program does that draws without a clear.
        func redraw() {
            rest = ""
            var output = "\u{1b}[H"
            let shown = lines.indices.suffix(Int.random(in: 1...10, using: &random))
            let rows = shown.flatMap { self.rows(of: $0, width: terminal.cols) }.suffix(terminal.rows - 1)
            for row in rows { output += "\u{1b}[2K" + row + "\r\n" }
            output += "\u{1b}[J"
            terminal.feed(text: output)
        }

        func step() {
            switch Int.random(in: 0..<100, using: &random) {
            case 0..<30:
                log.append("print"); printLines(Int.random(in: 1...8, using: &random))
            case 30..<42:
                log.append("half"); printHalfLine()
            case 42..<60:
                log.append("resize")
                terminal.resize(cols: Int.random(in: 12...60, using: &random),
                                rows: Int.random(in: 4...14, using: &random))
            case 60..<72:
                log.append("again"); printAgain()
            case 72..<80:
                log.append("redraw"); redraw()
            case 80..<86:
                log.append("alternate")
                terminal.feed(text: "\u{1b}[?1049h\u{1b}[2Jother\r\nscreen")
                if chance(60) {
                    terminal.resize(cols: Int.random(in: 12...60, using: &random), rows: terminal.rows)
                }
                check("alternate")
                terminal.feed(text: "\u{1b}[?1049l")
            case 86..<90:
                log.append("region")
                terminal.feed(text: "\u{1b}[2;5r\u{1b}[5;1H\n\u{1b}[2;1H\u{1b}[\(Int.random(in: 1...3, using: &random))M\u{1b}[r\u{1b}[99;1H\r\n")
                rest = ""
            case 90..<93:
                log.append("erase scrollback")
                chance(50) ? terminal.feed(text: "\u{1b}[3J") : terminal.clearScrollback()
            default:
                log.append("anchor"); anchor()
            }
            check(log.last!)
        }

        /// The lines whose text is on a row, in the order of their columns. A
        /// row that is drawn again can stay a continuation of the row above, so
        /// a resize can join two lines on one row.
        func lines(atRow row: Int) -> [Int] {
            let cells = terminal.buffer.lines[row]
            var found: [Int] = []
            for column in 0..<cells.count where cells[column].code > 32 {
                guard case .trueColor(let r, let g, let b) = cells[column].attribute.fg else { continue }
                let line = Int(r) << 16 | Int(g) << 8 | Int(b)
                if found.last != line { found.append(line) }
            }
            return found
        }

        /// Two lines with the same text between the same lines. Nothing tells
        /// them apart when the rest of the output is gone.
        func areTwins(_ a: Int, _ b: Int) -> Bool {
            (-1...1).allSatisfy { offset in
                lines.indices.contains(a + offset) && lines.indices.contains(b + offset)
                    && lines[a + offset] == lines[b + offset]
            }
        }

        func anchor() {
            for row in 0..<terminal.buffer.lines.count where chance(25) {
                guard let line = lines(atRow: row).first, let anchor = terminal.addLineAnchor(atRow: row) else { continue }
                kept.append(Kept(anchor: anchor, line: line))
            }
            while kept.count > 60 {
                terminal.removeLineAnchor(kept.removeFirst().anchor)
            }
        }

        func check(_ step: String) {
            for item in kept {
                guard case .live(let row) = terminal.state(of: item.anchor) else {
                    lost += 1
                    continue
                }
                live += 1
                let buffer = terminal.normalBuffer
                guard row < buffer.lines.count else {
                    wrong.append("\(step): row \(row) of \(buffer.lines.count)")
                    continue
                }
                guard !terminal.isCurrentBufferAlternate else { continue }
                let shown = lines(atRow: row)
                if !shown.contains(item.line) && !shown.contains(where: { areTwins($0, item.line) }) {
                    wrong.append("\(step): anchor of \(item.line) [\(lines[item.line])] is on "
                        + "\(shown.map { "\($0) [\(lines[$0])]" }) after \(log.suffix(6))")
                }
            }
        }
    }

    @Test func anAnchorIsOnItsOwnLineOrLost() {
        var live = 0
        for seed in 0..<15 {
            let model = Model(seed: UInt64(seed), repeats: false)
            for _ in 0..<150 where model.wrong.isEmpty { model.step() }
            #expect(model.wrong.isEmpty, "seed \(seed): \(model.wrong.first ?? "")")
            live += model.live
        }
        // The anchors must also be found again, and not only be lost.
        #expect(live > 15_000)
    }

    @Test func anAnchorOnARepeatedLineIsOnItsOwnLineOrLost() {
        var live = 0
        for seed in 0..<15 {
            let model = Model(seed: UInt64(1000 + seed), repeats: true)
            for _ in 0..<150 where model.wrong.isEmpty { model.step() }
            #expect(model.wrong.isEmpty, "seed \(seed): \(model.wrong.first ?? "")")
            live += model.live
        }
        #expect(live > 15_000)
    }
}
}
