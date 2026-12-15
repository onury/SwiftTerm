//
//  SimulatedScreenProgram.swift
//  SwiftTermTests
//
//  A full-screen program with a layout drawn from a seed, for the tests of
//  ScreenLineFollower and ScreenLineReveal.
//

@testable import SwiftTerm

/// The same numbers for the same seed, on every platform.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9e37_79b9_7f4a_7c15 &+ 0x1234_5678_9abc_def1 }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
    mutating func pick(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
}

/// A program that owns the screen and scrolls a transcript of its own in it.
/// It knows which line every row shows, so a test can check a follower's word.
struct SimulatedScreenProgram {
    /// What a row shows: a line, and which of its characters.
    struct Content: Equatable {
        /// Lines of the transcript count up from 1, other rows down from -1.
        var line: Int
        var characters: Range<Int>
        var isCovered = false
        /// Whether what is drawn over it leaves nearly nothing of it.
        var isHidden = false
        /// Whether the row is pinned and repeats the line.
        var isCopy = false
    }

    struct Layout {
        var rows = 24
        var columns = 60
        /// Rows pinned on top, and whether the first repeats a transcript line.
        var pinned = 0
        var pinsTranscriptLine = false
        /// Rows at the foot, and whether the first of them changes with time.
        var foot = 4
        var ticks = false
        /// Words drawn over a row while scrolled up, the row counted from the
        /// foot, and the column.
        var overlay: String?
        var overlayRow = 0
        var overlayColumn = 20
        /// How far a page key scrolls, or nil for a program that has none.
        var page: Int?
        /// How far a wheel step scrolls, 0 for a program that ignores it, and
        /// how much farther each further step of one batch goes.
        var wheel = 1
        var acceleration = 0
        /// How many seconds pass before a scroll is drawn.
        var delay = 0.0
        /// The share of lines that repeat others, in blocks or by themselves,
        /// and of lines that differ by a number only, in percent.
        var repeating = 0
        var numbered = 0
    }

    struct Line {
        var id: Int
        var text: String
        var rest: [Substring] = []
        var repeats = false
    }

    var layout: Layout
    var random: SeededGenerator
    private(set) var lines: [Line] = []
    private(set) var queued: [Line] = []
    private(set) var ticks = 0
    /// The first row of the transcript in view, and whether it keeps to the end.
    private(set) var top = 0
    private(set) var isAtEnd = true
    private var wrapped: [(line: Int, characters: Range<Int>)] = []
    private var nextID = 1
    private var blocks: [[String]] = []
    private var footTexts: [String] = []
    private var pinnedTexts: [String] = []
    private var counter = 0

    init(layout: Layout, seed: UInt64) {
        self.layout = layout
        random = SeededGenerator(seed: seed)
        for _ in 0..<3 {
            blocks.append((0..<random.pick(2...6)).map { _ in sentence(words: random.pick(1...6)) })
        }
        for _ in 0..<20 { footTexts.append(sentence(words: random.pick(0...8))) }
        for _ in 0..<3 { pinnedTexts.append(sentence(words: random.pick(1...6))) }
        wrap()
    }

    /// A layout of any shape.
    static func randomLayout(_ random: inout SeededGenerator) -> Layout {
        var layout = Layout()
        layout.rows = random.pick(14...60)
        layout.columns = random.pick(30...140)
        layout.pinned = random.pick(0...3)
        layout.pinsTranscriptLine = random.chance(40)
        layout.foot = random.pick(0...min(15, layout.rows - layout.pinned - 8))
        layout.ticks = random.chance(50)
        if random.chance(60) {
            layout.overlay = (0..<random.pick(1...4)).map { _ in word(&random) }.joined(separator: " ")
            layout.overlayRow = random.pick(0...3)
            layout.overlayColumn = random.pick(0...(layout.columns - 10))
        }
        let region = layout.rows - layout.pinned - layout.foot
        layout.page = random.chance(25) ? nil : random.pick(max(1, region / 3)...region + 1)
        layout.wheel = random.pick(1...5)
        layout.acceleration = random.chance(30) ? 1 : 0
        layout.delay = random.chance(50) ? 0 : Double(random.pick(1...20)) / 100
        layout.repeating = random.chance(40) ? 0 : random.pick(5...40)
        layout.numbered = random.chance(50) ? 0 : random.pick(10...90)
        return layout
    }

    // MARK: Text

    private static func word(_ random: inout SeededGenerator) -> String {
        let letters = Array("etaoinshrdlucmfwypvbgkjqxz")
        return String((0..<random.pick(2...9)).map { _ in letters[min(random.pick(0...25), random.pick(0...25))] })
    }

    private mutating func sentence(words: Int) -> String {
        (0..<words).map { _ in Self.word(&random) }.joined(separator: " ")
    }

    private mutating func freshTexts() -> (texts: [String], repeat: Bool) {
        if random.chance(15) { return ([""], true) }
        if random.chance(layout.repeating) {
            return (random.chance(30) ? [["ok", "done", "----------------"][random.pick(0...2)]] : blocks[random.pick(0...2)], true)
        }
        counter += 1
        if random.chance(layout.numbered) { return (["step \(1000 + counter) of the same long run went through"], false) }
        return ([(random.chance(50) ? "\(counter). " : "") + sentence(words: random.pick(1...24))], false)
    }

    // MARK: What happens

    /// Adds whole texts at the end, at least `count` lines of them.
    mutating func append(_ count: Int) {
        finishLine()
        var added = 0
        while added < count {
            let (texts, repeats) = freshTexts()
            for text in texts {
                lines.append(Line(id: nextID, text: text, repeats: repeats))
                nextID += 1
                added += 1
            }
        }
        wrap()
    }

    mutating func append(texts: [String]) {
        for text in texts {
            lines.append(Line(id: nextID, text: text))
            nextID += 1
        }
        wrap()
    }

    /// Writes the last line a few words further, or begins another.
    mutating func stream() {
        if lines.last?.rest.isEmpty ?? true {
            let words = sentence(words: random.pick(2...24)).split(separator: " ")
            lines.append(Line(id: nextID, text: "\(nextID). \(words[0].prefix(2))", rest: [words[0].dropFirst(2)] + words.dropFirst()))
            nextID += 1
        } else {
            for _ in 0..<min(random.pick(1...4), lines[lines.count - 1].rest.count) {
                let word = lines[lines.count - 1].rest.removeFirst()
                let isFirst = lines[lines.count - 1].text.split(separator: " ").count == 2
                    && lines[lines.count - 1].text.hasSuffix(String(word.base.prefix(2)))
                lines[lines.count - 1].text += (isFirst ? "" : " ") + word
            }
        }
        wrap()
    }

    private mutating func finishLine() {
        while !(lines.last?.rest.isEmpty ?? true) { lines[lines.count - 1].rest.removeFirst() }
    }

    /// Puts a line above the foot that stands still while the rest scrolls, or
    /// gives the first of them to the transcript.
    mutating func queue() {
        queued.append(Line(id: nextID, text: "> " + sentence(words: random.pick(3...9))))
        nextID += 1
        wrap()
    }

    mutating func takeQueued() {
        guard !queued.isEmpty else { return }
        finishLine()
        lines.append(queued.removeFirst())
        wrap()
    }

    mutating func tick() { ticks += 1 }

    /// Changes the text of a line in view, which makes it another line.
    mutating func rewriteLine() {
        let visible = (top..<min(top + region, wrapped.count)).map { wrapped[$0].line }
        guard let line = visible.randomElement(using: &random), line != lines.count - 1 else { return }
        lines[line] = Line(id: nextID, text: sentence(words: random.pick(1...5)))
        nextID += 1
        wrap()
    }

    mutating func setFoot(_ rows: Int) {
        layout.foot = rows
        wrap()
    }

    mutating func resize(rows: Int, columns: Int) {
        let first = wrapped.indices.contains(top) ? wrapped[top] : nil
        layout.rows = rows
        layout.columns = columns
        wrap()
        if !isAtEnd, let first {
            top = wrapped.firstIndex { $0.line == first.line && $0.characters.upperBound >= first.characters.lowerBound } ?? 0
            wrap()
        }
    }

    /// Moves the view through the transcript, down for a positive number, and
    /// returns how far it went.
    @discardableResult
    mutating func scroll(by rows: Int) -> Int {
        let old = top
        top = max(0, min(top + rows, lastTop))
        isAtEnd = top == lastTop
        return top - old
    }

    /// Takes wheel steps as one batch, and a page key, as the layout says.
    @discardableResult
    mutating func wheel(up: Bool, steps: Int) -> Int {
        var rows = 0
        if layout.wheel > 0 { for step in 0..<steps { rows += layout.wheel + step * layout.acceleration } }
        return scroll(by: up ? -rows : rows)
    }

    @discardableResult
    mutating func page(up: Bool) -> Int {
        layout.page.map { scroll(by: up ? -$0 : $0) } ?? 0
    }

    // MARK: The screen

    var region: Int { max(1, layout.rows - layout.pinned - layout.foot - queued.count) }
    private var lastTop: Int { max(0, wrapped.count - region) }

    private mutating func wrap() {
        // Like a program would, leave some rows for the text.
        layout.foot = max(0, min(layout.foot, layout.rows - layout.pinned - queued.count - 6))
        wrapped.removeAll(keepingCapacity: true)
        for (index, line) in lines.enumerated() {
            let text = Array(line.text)
            var start = 0
            repeat {
                var end = min(start + layout.columns, text.count)
                if end < text.count, let space = text[start..<end].lastIndex(of: " "), space > start { end = space }
                wrapped.append((index, start..<end))
                start = end
                while start < text.count && text[start] == " " { start += 1 }
            } while start < text.count
        }
        top = isAtEnd ? lastTop : min(top, lastTop)
    }

    /// The rows of the screen, and what each one shows.
    func frame() -> (rows: [String], contents: [Content?]) {
        var rows: [String] = []
        var contents: [Content?] = []
        func add(_ text: String, _ content: Content?) {
            rows.append(text)
            contents.append(content)
        }
        for row in 0..<layout.pinned {
            if row == 0, layout.pinsTranscriptLine, wrapped.indices.contains(top),
               let line = lines[..<wrapped[top].line].last(where: { $0.id % 7 == 0 && !$0.repeats && !$0.text.isEmpty }) {
                let text = String(line.text.prefix(layout.columns))
                add(text, Content(line: line.id, characters: 0..<text.count, isCopy: true))
            } else {
                add(String(pinnedTexts[row].prefix(layout.columns)), Content(line: -1 - row, characters: 0..<1))
            }
        }
        for row in top..<(top + region) {
            guard wrapped.indices.contains(row) else { add("", nil); continue }
            let line = lines[wrapped[row].line]
            let text = String(Array(line.text)[wrapped[row].characters])
            add(text, text.isEmpty ? nil : Content(line: line.id, characters: wrapped[row].characters))
        }
        if let overlay = layout.overlay, !isAtEnd {
            let row = rows.count - 1 - layout.overlayRow
            if row >= layout.pinned {
                var text = Array(rows[row])
                let words = Array(" " + overlay + " ")
                while text.count < layout.overlayColumn + words.count { text.append(" ") }
                text.replaceSubrange(layout.overlayColumn..<(layout.overlayColumn + words.count), with: words)
                rows[row] = String(text.prefix(layout.columns))
                contents[row]?.isCovered = true
                let own = contents[row]?.characters.count ?? 0
                contents[row]?.isHidden = min(own, layout.overlayColumn) + max(0, own - layout.overlayColumn - words.count) < 8
            }
        }
        for line in queued {
            add(String(line.text.prefix(layout.columns)),
                Content(line: line.id, characters: 0..<min(line.text.count, layout.columns)))
        }
        for row in 0..<layout.foot {
            let text = row == 0 && layout.ticks ? "busy for \(ticks)s" : footTexts[row]
            add(String(text.prefix(layout.columns)), text.isEmpty ? nil : Content(line: -10 - row, characters: 0..<1))
        }
        return (rows, contents)
    }

    /// How many rows in a row read the same around two places of the
    /// transcript, the two themselves among them: what a reader would have to go
    /// by to tell one from the other.
    func twinRows(_ a: (line: Int, character: Int), _ b: (line: Int, character: Int)) -> Int {
        func index(_ place: (line: Int, character: Int)) -> Int? {
            wrapped.firstIndex { lines[$0.line].id == place.line
                && ($0.characters.contains(place.character) || $0.characters.lowerBound == place.character) }
        }
        guard let first = index(a), let second = index(b), text(first) == text(second) else { return 0 }
        var rows = 1
        for step in [-1, 1] {
            var offset = step
            while let text = text(first + offset), text == self.text(second + offset) {
                if !text.isEmpty { rows += 1 }
                offset += step
            }
        }
        return rows
    }

    private func text(_ row: Int) -> String? {
        wrapped.indices.contains(row)
            ? String(Array(lines[wrapped[row].line].text)[wrapped[row].characters]) : nil
    }

    /// How many lines of the whole program read like this one.
    func copies(of text: String) -> Int {
        var copies = 0
        for part in wrapped where String(Array(lines[part.line].text)[part.characters]) == text { copies += 1 }
        for row in 0..<layout.foot where footTexts[row] == text { copies += 1 }
        for row in 0..<layout.pinned where pinnedTexts[row] == text { copies += 1 }
        for line in queued where line.text == text { copies += 1 }
        return copies
    }
}

/// A simulated program, the follower that watches it, and a clock, to run a
/// reveal against.
struct SimulatedReveal {
    var program: SimulatedScreenProgram
    var follower: ScreenLineFollower
    /// Whether text goes on being written meanwhile.
    var streams = false
    private(set) var time = 0.0
    private(set) var wheelSteps = 0
    private(set) var pageKeys = 0
    /// How far the view moved while the line was looked for.
    private(set) var travelled = 0
    private var pending: [(at: Double, up: Bool, steps: Int, pages: Int)] = []

    init(program: SimulatedScreenProgram, follower: ScreenLineFollower) {
        self.program = program
        self.follower = follower
    }

    mutating func observe() {
        follower.observe(program.frame().rows.map { ScreenRow($0) }, columns: program.layout.columns)
    }

    /// Runs the clock until the reveal ends.
    mutating func run(_ id: ScreenLineFollower.ID) -> ScreenLineReveal.Step {
        var reveal = ScreenLineReveal(at: time)
        var allowance = 6.0
        var frames = 0
        let began = program.top
        let place = follower.position
        var farthest = 0
        while true {
            let step = reveal.next(ScreenLineReveal.State(of: id, in: follower, since: place, rows: program.layout.rows), at: time)
            switch step {
            case .shown, .failed:
                travelled = farthest
                return step
            case .wheel(let up, let steps):
                let granted = min(steps, Int(allowance))
                allowance -= Double(granted)
                reveal.sent(granted)
                wheelSteps += granted
                follower.expect(up ? .up : .down)
                if granted > 0 { pending.append((time + program.layout.delay, up, granted, 0)) }
            case .pageKey(let up, let count):
                pageKeys += count
                follower.expect(up ? .up : .down)
                pending.append((time + program.layout.delay, up, 0, count))
            case .wait: break
            }
            time += 0.016
            allowance = min(6, allowance + 1.6)
            frames += 1
            while let first = pending.first, first.at <= time {
                pending.removeFirst()
                if first.steps > 0 { program.wheel(up: first.up, steps: first.steps) }
                for _ in 0..<first.pages { program.page(up: first.up) }
            }
            farthest = max(farthest, abs(program.top - began))
            if frames % 60 == 0 { program.tick() }
            if streams && frames % 5 == 0 { program.stream() }
            observe()
        }
    }
}
