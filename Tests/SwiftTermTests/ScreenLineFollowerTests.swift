//
//  ScreenLineFollowerTests.swift
//  SwiftTermTests
//

import Testing

@testable import SwiftTerm

extension LongComputingTests {
@Suite struct ScreenLineFollowerTests {
    private func rows(_ texts: [String]) -> [ScreenRow] { texts.map { ScreenRow($0) } }

    /// A transcript between a pinned row and a foot.
    private func screen(_ text: [String], top: Int, region: Int = 12, foot: [String] = ["", "> draft", "ready"]) -> [ScreenRow] {
        rows(["title"] + (top..<(top + region)).map { text.indices.contains($0) ? text[$0] : "" } + foot)
    }

    private let transcript = (0..<200).map { "\($0). text number \($0 * 7919 % 1000) of it" }

    // MARK: One line

    /// A line near the foot, the screen scrolled by one line and back: marked
    /// on all three frames, also on the last row above the foot.
    @Test func aLineNearTheFootStaysMarkedThroughOneLineUpAndBack() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        for row in 1...12 {
            follower.observe(screen(transcript, top: 100), columns: 80)
            let idID = follower.keep(row: row)
            let id = try #require(idID)
            #expect(follower.row(of: id) == row)
            follower.observe(screen(transcript, top: 99), columns: 80)
            #expect(follower.row(of: id) == (row < 12 ? row + 1 : nil))
            follower.observe(screen(transcript, top: 100), columns: 80)
            #expect(follower.row(of: id) == row)
        }
    }

    @Test func pinnedRowsStandWhileTheTextScrolls() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        let titleID = follower.keep(row: 0)
        let title = try #require(titleID)
        let footID = follower.keep(row: 15)
        let foot = try #require(footID)
        let textID = follower.keep(row: 6)
        let text = try #require(textID)
        follower.observe(screen(transcript, top: 103), columns: 80)
        #expect(follower.row(of: title) == 0)
        #expect(follower.row(of: foot) == 15)
        #expect(follower.row(of: text) == 3)
    }

    @Test func aLineStillBeingWrittenKeepsItsMark() throws {
        var text = Array(transcript[..<30])
        text[29] = "Se"
        var follower = ScreenLineFollower()
        follower.observe(screen(text, top: 18), columns: 80)
        let idID = follower.keep(row: 12)
        let id = try #require(idID)
        text[29] = "Seasonal floods"
        follower.observe(screen(text, top: 18), columns: 80)
        #expect(follower.row(of: id) == 12)
        // The last words, and the next line, in one frame.
        text[29] = "Seasonal floods renew the soil"
        text.append("And more")
        follower.observe(screen(text, top: 19), columns: 80)
        #expect(follower.row(of: id) == 11)
        #expect(follower.text(of: id)?.text == "Seasonal floods renew the soil")
    }

    @Test func aLineKeepsItsMarkUnderSomethingDrawnOverIt() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        let idID = follower.keep(row: 11)
        let id = try #require(idID)
        func covered(_ top: Int) -> [ScreenRow] {
            var texts = screen(transcript, top: top).map(\.text)
            texts[12] = String(texts[12].prefix(14)) + " more below "
            return rows(texts)
        }
        follower.observe(covered(99), columns: 80)
        #expect(follower.row(of: id) == 12)
        follower.observe(covered(98), columns: 80)
        #expect(follower.row(of: id) == nil)
        follower.observe(covered(99), columns: 80)
        follower.observe(covered(100), columns: 80)
        #expect(follower.row(of: id) == 11)
    }

    /// The second last row of a text full of near copies, scrolled to the last
    /// one and drawn over in the same frame: what is left of it has its number.
    @Test func aNearCopyDrawnOverAsItMovesKeepsItsMark() throws {
        let text = (0..<100).map { "answer line \($0) explains a detail of the change" }
        let foot = ["", "> draft", "ready", "one more", "and the last"]
        func frame(_ top: Int, covered: Bool) -> [ScreenRow] {
            var texts = Array(text[top..<(top + 12)]) + foot
            if covered {
                let row = Array(texts[11])
                texts[11] = String(row[..<30]) + "[ 3 new lines, go down ] " + String(row.dropFirst(55))
            }
            return rows(texts)
        }
        var follower = ScreenLineFollower()
        follower.observe(frame(50, covered: false), columns: 80)
        let keptID = follower.keep(row: 10)
        let id = try #require(keptID)
        follower.observe(frame(49, covered: true), columns: 80)
        #expect(follower.row(of: id) == 11)
        follower.observe(frame(50, covered: false), columns: 80)
        #expect(follower.row(of: id) == 10)
        // With its number drawn over as well, nothing tells which line it is.
        var hidden = frame(49, covered: false).map(\.text)
        hidden[11] = "answer " + String(repeating: "#", count: 24) + " detail of the change"
        follower.observe(rows(hidden), columns: 80)
        let row = follower.row(of: id)
        #expect(row == nil || row == 11)
    }

    @Test func aLineKeepsItsMarkWhenBothNeighborsChange() throws {
        var text = transcript
        var follower = ScreenLineFollower()
        follower.observe(screen(text, top: 100), columns: 80)
        let idID = follower.keep(row: 6)
        let id = try #require(idID)
        text[104] = "something else"
        text[106] = "and something else again"
        follower.observe(screen(text, top: 100), columns: 80)
        #expect(follower.row(of: id) == 6)
    }

    @Test func aLineThatLeftIsFoundAgain() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        let idID = follower.keep(row: 6)
        let id = try #require(idID)
        for top in stride(from: 100, through: 40, by: -5) { follower.observe(screen(transcript, top: top), columns: 80) }
        #expect(follower.row(of: id) == nil)
        #expect(follower.whereabouts(of: id) == .away(lines: 54, numbered: true))
        // Straight back, nothing in common with the last frame.
        follower.observe(screen(transcript, top: 97), columns: 80)
        #expect(follower.row(of: id) == 9)
        #expect(follower.travel == -3)
    }

    /// The same line twice on screen, with other lines around it.
    @Test func aLineThatRepeatsIsToldByItsNeighbors() throws {
        var text = transcript
        text[104] = "done"
        text[108] = "done"
        var follower = ScreenLineFollower()
        follower.observe(screen(text, top: 100), columns: 80)
        let firstID = follower.keep(row: 5)
        let first = try #require(firstID)
        let secondID = follower.keep(row: 9)
        let second = try #require(secondID)
        follower.observe(screen(text, top: 104), columns: 80)
        #expect(follower.row(of: first) == 1)
        #expect(follower.row(of: second) == 5)
        follower.observe(screen(text, top: 106), columns: 80)
        #expect(follower.row(of: first) == nil)
        #expect(follower.row(of: second) == 3)
    }

    @Test func linesThatDifferByOneDigitAreNotTakenForEachOther() throws {
        let text = (0..<400).map { "step \(1000 + $0) of the same long run went through" }
        var follower = ScreenLineFollower()
        follower.observe(screen(text, top: 100), columns: 80)
        let idID = follower.keep(row: 6)
        let id = try #require(idID)
        for top in [300, 200, 20, 250] {
            follower.observe(screen(text, top: top), columns: 80)
            #expect(follower.row(of: id) == nil)
        }
        follower.observe(screen(text, top: 102), columns: 80)
        #expect(follower.row(of: id) == 4)
    }

    @Test func aLineIsFoundWrappedAtAnotherWidth() throws {
        func wrapped(_ width: Int) -> [String] {
            (0..<8).flatMap { line -> [String] in
                var rows: [String] = [], row = ""
                for word in 0..<24 {
                    let next = "w\(line * 131 + word * 17)x"
                    if row.count + next.count + 1 > width { rows.append(row); row = "" }
                    row += (row.isEmpty ? "" : " ") + next
                }
                return rows + [row]
            }
        }
        var follower = ScreenLineFollower()
        let wide = wrapped(70), narrow = wrapped(50)
        follower.observe(rows(wide), columns: 70)
        let row = wide.count / 2
        let idID = follower.keep(row: row)
        let id = try #require(idID)
        follower.observe(rows(narrow), columns: 50)
        let start = String(wide[row].split(separator: " ")[0])
        let found = try #require(follower.row(of: id))
        #expect(narrow[found].split(separator: " ").map(String.init).contains(start))
        follower.observe(rows(wide), columns: 70)
        #expect(follower.row(of: id) == row)
    }

    /// Text of long lines wrapped to a width, and which line each row is of.
    private func wrappedText(_ width: Int) -> [(text: String, line: Int)] {
        (0..<60).flatMap { line -> [(text: String, line: Int)] in
            var found: [(text: String, line: Int)] = [], row = "Fact \(line):"
            for word in 0..<(8 + line * 7 % 17) {
                let next = "w\(line * 131 + word * 17)x"
                if row.count + next.count + 1 > width {
                    found.append((row, line))
                    row = ""
                }
                row += (row.isEmpty ? "" : " ") + next
            }
            return found + [(row, line)]
        }
    }

    private func wrappedScreen(_ width: Int, top: Int) -> [ScreenRow] {
        rows(wrappedText(width)[top..<(top + 20)].map(\.text)
            + [String(repeating: "-", count: width), "> draft", String(repeating: "-", count: width), "ready"])
    }

    /// A new width: first what the terminal cut, then the text wrapped anew at
    /// another place. Lines in view are marked, the others keep their way and
    /// about their distance, and the old width brings the old numbers back.
    @Test func aNewWidthKeepsEveryLine() throws {
        var follower = ScreenLineFollower()
        for top in 58...62 { follower.observe(wrappedScreen(90, top: top), columns: 90) }
        let kept = (0..<24).map { follower.keep(row: $0) }
        let wide = wrappedText(90), narrow = wrappedText(60)
        let first = try #require(narrow.firstIndex { $0.line == wide[74].line })

        follower.observe(wrappedScreen(90, top: 62).map { ScreenRow(String($0.text.prefix(60))) }, columns: 60)
        follower.observe(wrappedScreen(60, top: first), columns: 60)
        var marked = 0, reckoned = 0
        for row in 0..<20 {
            let id = try #require(kept[row])
            // The row with the word that the kept one began with.
            let word = wide[62 + row].text.split(separator: " ")[0] == "Fact"
                ? "Fact \(wide[62 + row].line):" : String(wide[62 + row].text.split(separator: " ")[0])
            let now = try #require(narrow.firstIndex { " \($0.text) ".contains(" \(word) ") && $0.line == wide[62 + row].line })
            if (first..<(first + 20)).contains(now) {
                // The last word of a line by itself may have to wait.
                let found = follower.row(of: id)
                #expect(found == now - first || found == nil && wide[62 + row].text.count < 16, "\(word)")
                marked += 1
            } else if case .about(let lines) = follower.whereabouts(of: id) {
                let distance = now < first ? now - first : now - first - 19
                #expect((lines < 0) == (distance < 0))
                #expect(abs(lines - distance) <= 3 + abs(distance) / 2, "\(lines) for \(distance)")
                reckoned += 1
            }
        }
        #expect(marked > 4)
        #expect(marked + reckoned == 20)
        // What stands at the foot stands there still.
        for row in [21, 22, 23] { #expect(follower.row(of: try #require(kept[row])) == row) }

        follower.observe(wrappedScreen(90, top: 20), columns: 90)
        follower.observe(wrappedScreen(90, top: 21), columns: 90)
        for top in stride(from: 26, through: 61, by: 5) { follower.observe(wrappedScreen(90, top: top), columns: 90) }
        for row in 0..<15 { #expect(follower.row(of: try #require(kept[row])) == row + 1, "\(row)") }
    }

    // MARK: Way and distance

    @Test func aJumpLeavesTheWayKnown() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        follower.observe(screen(transcript, top: 99), columns: 80)
        let idID = follower.keep(row: 6)
        let id = try #require(idID)
        follower.expect(.up)
        follower.observe(screen(transcript, top: 30), columns: 80)
        #expect(follower.breaks == 1)
        #expect(follower.whereabouts(of: id) == .toward(.down))
        // And nothing said about it, the way is the last one known.
        follower.expect(nil)
        follower.observe(screen(transcript, top: 160), columns: 80)
        #expect(follower.whereabouts(of: id) == .toward(.down))
    }

    @Test func jumpsAreJoinedOnceTheTextBetweenWasSeen() throws {
        var follower = ScreenLineFollower()
        follower.observe(screen(transcript, top: 100), columns: 80)
        follower.observe(screen(transcript, top: 99), columns: 80)
        let idID = follower.keep(row: 6)
        let id = try #require(idID)
        follower.expect(.up)
        follower.observe(screen(transcript, top: 60), columns: 80)
        for top in 61...96 { follower.observe(screen(transcript, top: top), columns: 80) }
        for top in (40...95).reversed() { follower.observe(screen(transcript, top: top), columns: 80) }
        #expect(follower.whereabouts(of: id) == .away(lines: 53, numbered: true))
    }

    @Test func aTickingRowIsNoMovement() {
        var follower = ScreenLineFollower()
        for second in 0..<5 {
            follower.observe(screen(transcript, top: 100, foot: ["busy for \(second)s", "> draft", "ready"]), columns: 80)
        }
        #expect(follower.travel == 0)
        #expect(follower.breaks == 0)
    }

    // MARK: Kept by text

    @Test func aLineIsKeptByItsTextAndNeighborsAlone() throws {
        var earlier = ScreenLineFollower()
        earlier.observe(screen(transcript, top: 100), columns: 80)
        let beforeID = earlier.keep(row: 6)
        let before = try #require(beforeID)
        let text = try #require(earlier.text(of: before))
        #expect(text.text == transcript[105])
        #expect(text.above == Array(transcript[101...104]))
        #expect(text.below == Array(transcript[106...109]))

        var follower = ScreenLineFollower()
        let earlyID = follower.keep(text: text.text, above: text.above, below: text.below)
        let early = try #require(earlyID)
        follower.observe(screen(transcript, top: 150), columns: 80)
        let lateID = follower.keep(text: text.text, above: text.above, below: text.below, direction: .up)
        let late = try #require(lateID)
        #expect(follower.whereabouts(of: early) == .unknown)
        #expect(follower.whereabouts(of: late) == .toward(.up))
        follower.observe(screen(transcript, top: 103), columns: 80)
        #expect(follower.row(of: early) == 3)
        #expect(follower.row(of: late) == 3)
    }

    @Test func aLineKeptByTextIsNotFoundAmongOtherNeighbors() throws {
        var text = transcript
        text[20] = text[105]
        var follower = ScreenLineFollower()
        let idID = follower.keep(text: text[105], above: [text[104]], below: [text[106]])
        let id = try #require(idID)
        follower.observe(screen(text, top: 14), columns: 80)
        #expect(follower.row(of: id) == nil)
        follower.observe(screen(text, top: 100), columns: 80)
        #expect(follower.row(of: id) == 6)
    }

    @Test func blankRowsAndRowsOffTheScreenAreNotKept() {
        var follower = ScreenLineFollower()
        let early = follower.keep(row: 0)
        #expect(early == nil)
        follower.observe(screen(transcript, top: 100), columns: 80)
        let blank = follower.keep(row: 13)
        #expect(blank == nil)
        let below = follower.keep(row: 16)
        #expect(below == nil)
        let above = follower.keep(row: -1)
        #expect(above == nil)
        let empty = follower.keep(text: "  ")
        #expect(empty == nil)
    }

    // MARK: Any layout

    private struct Tally {
        var right = 0
        var missing = 0
        var missingAlone = 0
        var twins = 0
        var wrong: [String] = []
    }

    /// Runs a random program and keeps random rows of it. `calm` leaves out
    /// what breaks the thread: jumps, new widths and lines rewritten in place.
    private func run(seed: Int, calm: Bool, into tally: inout Tally) {
        var random = SeededGenerator(seed: UInt64(seed))
        var layout = SimulatedScreenProgram.randomLayout(&random)
        if calm {
            layout.repeating = 0
            layout.pinsTranscriptLine = false
        }
        var program = SimulatedScreenProgram(layout: layout, seed: UInt64(seed))
        program.append(random.pick(0...200))
        var follower = ScreenLineFollower()
        var kept: [(id: ScreenLineFollower.ID, content: SimulatedScreenProgram.Content)] = []
        let jumps = !calm && random.chance(50), resizes = !calm && random.chance(25), edits = !calm && random.chance(40)

        for step in 0...120 {
            if step > 0 {
                let few = max(1, program.region / 3)
                switch random.pick(0...99) {
                case 0..<25: program.stream()
                case 25..<32: program.append(min(random.pick(1...6), calm ? few : 6))
                case 32..<52:
                    let up = random.chance(60)
                    follower.expect(up ? .up : .down)
                    if calm {
                        program.scroll(by: (up ? -1 : 1) * min(program.layout.wheel, few))
                    } else {
                        program.wheel(up: up, steps: random.pick(1...3))
                    }
                case 52..<62: program.scroll(by: min(few, random.pick(1...3)) * (random.chance(50) ? 1 : -1))
                case 62..<72: program.tick()
                case 72..<75: program.queue()
                case 75..<79: program.takeQueued()
                case 79..<82: program.setFoot(min(15, max(0, program.layout.foot + random.pick(-2...2))))
                case 82..<86: if edits { program.rewriteLine() }
                case 86..<94:
                    if jumps {
                        let up = random.chance(50)
                        follower.expect(up ? .up : .down)
                        program.page(up: up)
                    }
                case 94..<96: if jumps { program.scroll(by: random.pick(-300...300)) }
                case 96..<98: if resizes { program.resize(rows: random.pick(14...60), columns: random.pick(30...140)) }
                default: break
                }
            }
            let (texts, contents) = program.frame()
            follower.observe(texts.map { ScreenRow($0) }, columns: program.layout.columns)

            for (id, content) in kept {
                func shows(_ row: Int) -> Bool {
                    contents[row].map {
                        $0.line == content.line && $0.characters.contains(content.characters.lowerBound)
                    } ?? false
                }
                if let row = follower.row(of: id) {
                    if shows(row) {
                        tally.right += 1
                    } else if let other = contents[row], program.twinRows(
                        (content.line, content.characters.lowerBound), (other.line, other.characters.lowerBound)) >= 4 {
                        tally.twins += 1
                    } else {
                        tally.wrong.append("seed \(seed) step \(step) row \(row)")
                    }
                } else if let row = contents.indices.first(where: shows), !contents[row]!.isCovered, !contents[row]!.isCopy {
                    tally.missing += 1
                    // A queued line goes from its place by the foot to another.
                    let isQueued = texts[row].hasPrefix("> ")
                    if !isQueued, program.copies(of: texts[row]) == 1 { tally.missingAlone += 1 }
                }
            }
            if kept.count < 20, let row = texts.indices.randomElement(using: &random), let content = contents[row],
               !content.isHidden, content.line > 0 || random.chance(30), let id = follower.keep(row: row) {
                kept.append((id, content))
            }
        }
    }

    /// Layouts, pages, overlays, streams and repeated lines at random, with
    /// jumps, new widths and lines rewritten: a mark may be missing, but it is
    /// never on another line. The one exception is two places of the text that
    /// read the same for four rows and more, which nothing on screen tells apart.
    @Test func aMarkIsNeverOnAnotherLine() {
        var tally = Tally()
        for seed in 1...60 { run(seed: seed, calm: false, into: &tally) }
        #expect(tally.wrong == [])
        #expect(tally.right > 30_000)
        #expect(tally.twins * 500 < tally.right)
        #expect(tally.missingAlone * 8 < tally.right)
    }

    /// While frames follow each other by less than a screen, a line whose text
    /// is there once is marked in plain view, but for a few in a hundred: a
    /// line lost on the edge of the text waits until its neighbors are back.
    @Test func aLineInPlainViewIsMarked() {
        var tally = Tally()
        for seed in 1...60 { run(seed: seed, calm: true, into: &tally) }
        #expect(tally.wrong == [])
        #expect(tally.right > 30_000)
        #expect(tally.missingAlone * 40 < tally.right, "\(tally.missingAlone) missing, \(tally.right) right")
    }
}
}
