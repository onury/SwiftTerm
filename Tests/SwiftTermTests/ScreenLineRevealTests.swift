//
//  ScreenLineRevealTests.swift
//  SwiftTermTests
//

import Testing

@testable import SwiftTerm

extension LongComputingTests {
@Suite struct ScreenLineRevealTests {
    private typealias State = ScreenLineReveal.State

    private func state(_ line: ScreenLineFollower.Whereabouts, travel: Int = 0, breaks: Int = 0) -> State {
        State(line: line, travel: travel, breaks: breaks, rows: 24, scrollingRows: 20)
    }

    @Test func aLineInViewIsAnsweredAndNothingIsSent() {
        for row in [0, 11, 23] {
            var reveal = ScreenLineReveal(at: 0)
            let step = reveal.next(state(.shown(row: row)), at: 0)
            #expect(step == .shown(row: row))
        }
    }

    /// The line comes into view before the last step has landed: the answer is
    /// the row it comes to rest on.
    @Test func theAnswerWaitsForStepsThatAreStillLanding() {
        var reveal = ScreenLineReveal(at: 0)
        var step = reveal.next(state(.away(lines: 3, numbered: true)), at: 0)
        #expect(step == .wheel(up: false, steps: 1))
        step = reveal.next(state(.shown(row: 19), travel: 3), at: 0.02)
        #expect(step == .wait)
        step = reveal.next(state(.shown(row: 18), travel: 4), at: 0.05)
        #expect(step == .wait)
        step = reveal.next(state(.shown(row: 18), travel: 4), at: 0.08)
        #expect(step == .wait)
        step = reveal.next(state(.shown(row: 18), travel: 4), at: 0.12)
        #expect(step == .shown(row: 18))
    }

    @Test func aLineOfUnknownPlaceIsNotLookedFor() {
        var reveal = ScreenLineReveal(at: 0)
        let step = reveal.next(state(.unknown), at: 0)
        #expect(step == .failed(.positionUnknown))
        // Nor is one that only the way is known to.
        var other = ScreenLineReveal(at: 0)
        let next = other.next(state(.toward(.up)), at: 0)
        #expect(next == .failed(.positionUnknown))
    }

    @Test func twoStepsThatMoveNothingAreTheEnd() {
        var reveal = ScreenLineReveal(at: 0)
        var step = reveal.next(state(.away(lines: -60, numbered: true)), at: 0)
        #expect(step == .wheel(up: true, steps: 1))
        step = reveal.next(state(.away(lines: -60, numbered: true)), at: 0.4)
        #expect(step == .wait)
        step = reveal.next(state(.away(lines: -60, numbered: true)), at: 0.5)
        #expect(step == .wheel(up: true, steps: 1))
        step = reveal.next(state(.away(lines: -60, numbered: true)), at: 0.9)
        #expect(step == .wait)
        step = reveal.next(state(.away(lines: -60, numbered: true)), at: 1.0)
        #expect(step == .failed(.ignored))
        // And that is final.
        step = reveal.next(state(.shown(row: 1)), at: 1.1)
        #expect(step == .failed(.ignored))
    }

    @Test func stepsThatCannotBeSentAreAskedForAgain() {
        var reveal = ScreenLineReveal(at: 0)
        var step = reveal.next(state(.away(lines: -9, numbered: true)), at: 0)
        #expect(step == .wheel(up: true, steps: 1))
        reveal.sent(0)
        step = reveal.next(state(.away(lines: -9, numbered: true)), at: 0.1)
        #expect(step == .wheel(up: true, steps: 1))
        reveal.sent(1)
        step = reveal.next(state(.away(lines: -9, numbered: true)), at: 0.2)
        #expect(step == .wait)
    }

    /// The reported steps: a line near the foot, the screen scrolled by one
    /// line and back, and a reveal from each of the three frames.
    @Test func aLineNearTheFootIsRevealedWithoutAStep() throws {
        var layout = SimulatedScreenProgram.Layout()
        layout.foot = 5
        layout.overlay = "jump back"
        var program = SimulatedScreenProgram(layout: layout, seed: 7)
        program.append(600)
        program.scroll(by: -40)
        var simulated = SimulatedReveal(program: program, follower: ScreenLineFollower())
        simulated.observe()
        simulated.program.scroll(by: 1)
        simulated.observe()
        let (texts, contents) = simulated.program.frame()
        let row = try #require((0..<(simulated.program.region - 1)).last { contents[$0] != nil && texts[$0].count > 8 })
        let idID = simulated.follower.keep(row: row)
        let id = try #require(idID)
        for (lines, shown) in [(0, row), (-1, row + 1), (1, row)] {
            simulated.program.scroll(by: lines)
            simulated.observe()
            #expect(simulated.follower.row(of: id) == shown)
            let step = simulated.run(id)
            #expect(step == .shown(row: shown))
        }
        #expect(simulated.wheelSteps == 0)
        #expect(simulated.pageKeys == 0)
    }

    /// Programs of any layout: the bounds hold for each of them.
    @Test func aRevealKeepsWithinItsBounds() {
        var shown = 0, known = 0, knownShown = 0
        for seed in 1...150 {
            var random = SeededGenerator(seed: UInt64(seed))
            var layout = SimulatedScreenProgram.randomLayout(&random)
            layout.repeating = 0
            if random.chance(15) { layout.wheel = 0 }
            var program = SimulatedScreenProgram(layout: layout, seed: UInt64(seed))
            program.append(random.pick(20...400))
            var simulated = SimulatedReveal(program: program, follower: ScreenLineFollower())
            simulated.observe()
            for lines in [-2, 1] { simulated.program.scroll(by: lines); simulated.observe() }
            let (texts, contents) = simulated.program.frame()
            guard let row = texts.indices.filter({
                contents[$0].map { $0.line > 0 && !$0.isCovered && !$0.isCopy } ?? false
                    && simulated.program.copies(of: texts[$0]) == 1
            }).randomElement(using: &random), let id = simulated.follower.keep(row: row) else { continue }
            let line = contents[row]!

            let up = random.chance(70)
            for _ in 0..<random.pick(0...40) {
                simulated.follower.expect(up ? .up : .down)
                simulated.program.scroll(by: (up ? -1 : 1) * random.pick(1...max(1, simulated.program.region / 3)))
                simulated.observe()
            }
            let before = simulated.program.top
            let place = simulated.follower.whereabouts(of: id)
            let step = simulated.run(id)
            let comment = Comment(rawValue: "seed \(seed), from \(place) to \(step)")

            if case .shown(let row) = step {
                shown += 1
                #expect(simulated.program.frame().contents[row]?.line == line.line, comment)
            } else {
                // Back where it began, as near as whole steps come.
                #expect(abs(simulated.program.top - before) <= max(1, layout.wheel), comment)
            }
            if case .shown = place {
                #expect(simulated.wheelSteps + simulated.pageKeys == 0, comment)
            }
            if case .away(let lines, _) = place {
                #expect(simulated.travelled <= abs(lines) + layout.rows, comment)
                if layout.wheel > 0 {
                    known += 1
                    if case .shown = step { knownShown += 1 }
                }
            }
            if layout.wheel == 0 { #expect(simulated.time < 1.5, comment) }
            #expect(simulated.time < 10.1, comment)
        }
        #expect(shown > 75)
        #expect(knownShown * 100 >= known * 95, "\(knownShown) of \(known)")
    }
}
}
