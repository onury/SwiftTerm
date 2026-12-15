//
//  ScreenLineReveal.swift
//  SwiftTerm
//
//  Brings a line back into view on a screen that a program scrolls itself.
//

#if !SWIFTTERM_EMBEDDED

/// Decides, step by step, how to scroll a full-screen program to a line that a
/// ``ScreenLineFollower`` keeps.
///
/// The terminal can only ask: it sends a wheel step or a page key and sees
/// what the program draws. This type holds no timer and sends nothing itself.
/// Its owner hands it the state after each frame, and now and then in between,
/// and does what the answer says.
///
/// It goes one way, a bounded way, and gives up early. A line in view is the
/// answer at once. A line whose distance is known is never looked for farther
/// than that distance and one screen. A line known to lie one way only is
/// looked for in steps that leave part of each screen in view, up to the first
/// end. A line of which nothing is known is not looked for. What it goes by is
/// how far the rows moved, never that text changed, so a clock or a spinner is
/// no progress. When it fails, it scrolls back to where it began.
public struct ScreenLineReveal: Sendable {
    /// Why a line could not be brought into view.
    public enum Reason: Sendable, Equatable {
        /// Nothing says where the line is. Nothing was sent.
        case positionUnknown
        /// The program took no wheel step: it did not move the way it was asked.
        case ignored
        /// The text ended before the line came.
        case endReached
        /// The line was not where it was last known to be.
        case notFound
        /// The time for it ran out.
        case timedOut
        /// The program left its screen.
        case screenClosed
    }

    /// How it ended.
    public enum Outcome: Sendable, Equatable {
        /// The line is on this row of the screen, counted from 0 at the top.
        case shown(row: Int)
        case failed(Reason)
        /// The host or the person at the keyboard took over.
        case cancelled
    }

    /// What to do now.
    public enum Step: Sendable, Equatable {
        /// Send this many wheel steps, and say how many went with ``sent(_:)``.
        case wheel(up: Bool, steps: Int)
        /// Press Page Up or Page Down this often.
        case pageKey(up: Bool, count: Int)
        case wait
        case shown(row: Int)
        case failed(Reason)
    }

    /// What is known after a frame.
    public struct State: Sendable, Equatable {
        public var line: ScreenLineFollower.Whereabouts
        /// ``ScreenLineFollower/travel`` and ``ScreenLineFollower/breaks``.
        public var travel: Int
        public var breaks: Int
        /// The rows of the screen, and those that scroll.
        public var rows: Int
        public var scrollingRows: Int

        public init(line: ScreenLineFollower.Whereabouts, travel: Int, breaks: Int, rows: Int, scrollingRows: Int) {
            self.line = line
            self.travel = travel
            self.breaks = breaks
            self.rows = rows
            self.scrollingRows = scrollingRows
        }

        public init(of id: ScreenLineFollower.ID, in follower: ScreenLineFollower, rows: Int) {
            self.init(line: follower.whereabouts(of: id), travel: follower.travel, breaks: follower.breaks,
                      rows: rows, scrollingRows: follower.scrollingRows)
        }
    }

    /// How long a step may go without moving anything, and how often.
    static let patience = 0.5
    static let patienceCount = 2
    /// How long after the last movement a step counts as done.
    static let settling = 0.06
    /// The longest time to look for the line, and to go back.
    static let longest = 5.0
    static let longestReturn = 5.0
    /// How far past the edge of the screen the line is brought, where there is room.
    static let margin = 2

    private struct Flight: Sendable {
        var isPage: Bool
        var up: Bool
        var steps: Int
        var sentAt: Double
        var travel: Int
        var breaks: Int
        var movedAt: Double?
    }

    private enum Page: Sendable, Equatable {
        case untried, moves(Int), useless
    }

    private let startedAt: Double
    private var began: (travel: Int, breaks: Int)?
    private var seen: (travel: Int, breaks: Int)?
    private var flight: Flight?
    private var up: Bool?
    private var limit: Int?
    private var travelled = 0
    private var isCorrected = false
    private var idle = 0
    private var hasMoved = false
    private var lastSteps = 0
    /// The lines that one step alone moves, and the most per step ever seen.
    private var single: Int?
    private var most = 1
    private var page = Page.untried
    private var failure: (reason: Reason, at: Double)?
    private var turns = 0
    private var lastReturn: Bool?
    private var result: Step?

    public init(at time: Double) {
        startedAt = time
    }

    /// Says how many of the wheel steps asked for last were sent, where a
    /// limit on them let fewer pass.
    public mutating func sent(_ steps: Int) {
        guard flight?.isPage == false else { return }
        flight?.steps = steps
        lastSteps = steps
    }

    /// Takes the state after a frame, or the same state again as time passes,
    /// and says what to do.
    public mutating func next(_ state: State, at time: Double) -> Step {
        if let result { return result }
        let step = decide(state, at: time)
        switch step {
        case .shown, .failed: result = step
        case .wheel(let up, let steps):
            let askedAt = flight?.sentAt ?? time
            flight = Flight(isPage: false, up: up, steps: steps, sentAt: askedAt, travel: state.travel, breaks: state.breaks)
            lastSteps = steps
        case .pageKey(let up, let count):
            flight = Flight(isPage: true, up: up, steps: count, sentAt: time, travel: state.travel, breaks: state.breaks)
        case .wait: break
        }
        return step
    }

    private mutating func decide(_ state: State, at time: Double) -> Step {
        if began == nil { began = (state.travel, state.breaks) }
        let last = seen ?? began!
        seen = (state.travel, state.breaks)
        let moved = state.travel - last.travel
        if failure == nil {
            travelled += abs(moved)
            if state.breaks != last.breaks, let flight {
                // Nothing says how far that was: as far as it may have been.
                var pageLines = state.rows
                if case .moves(let lines) = page { pageLines = lines }
                travelled += flight.isPage ? flight.steps * pageLines : max(flight.steps * most, state.scrollingRows)
            }
        }

        if case .shown(let row) = state.line { return .shown(row: row) }
        if let failure, time - failure.at >= Self.longestReturn { return .failed(failure.reason) }
        if failure == nil, time - startedAt >= Self.longest { return fail(.timedOut, state, at: time) }

        if var flight {
            // New text can move the screen against a step. That is no answer.
            if moved * (flight.up ? -1 : 1) > 0 || state.breaks != last.breaks { flight.movedAt = time }
            self.flight = flight
            let way = (state.travel - flight.travel) * (flight.up ? -1 : 1)
            if let movedAt = flight.movedAt {
                let expected = flight.isPage ? Int.max : flight.steps * most
                guard way >= expected && single != nil || time - movedAt >= Self.settling else { return .wait }
                self.flight = nil
                idle = 0
                learn(from: flight, way: way, hasBroken: state.breaks != flight.breaks)
            } else {
                // Nothing moved yet, or nothing could be sent.
                guard time - flight.sentAt >= Self.patience else {
                    // Nothing could be sent: ask again, the clock running on.
                    return flight.steps == 0 ? .wheel(up: flight.up, steps: 1) : .wait
                }
                self.flight = nil
                if flight.isPage && hasMoved {
                    page = .useless
                } else {
                    idle += 1
                    if let failure { return .failed(failure.reason) }
                    if idle >= Self.patienceCount { return fail(hasMoved ? .endReached : .ignored, state, at: time) }
                }
            }
        }
        return failure == nil ? advance(state, at: time) : goBack(state)
    }

    private mutating func learn(from flight: Flight, way: Int, hasBroken: Bool) {
        guard way != 0 || hasBroken else { return }
        hasMoved = true
        if flight.isPage {
            page = way > 0 && !hasBroken ? .moves((way + flight.steps - 1) / flight.steps) : .useless
        } else if hasBroken {
            // It went so far that nothing was left to tell how far.
            most *= 2
            lastSteps = max(1, flight.steps / 4)
        } else if way > 0, flight.steps > 0 {
            if flight.steps == 1 { single = way }
            most = max(most, (way + flight.steps - 1) / flight.steps)
        }
    }

    /// The next step toward the line.
    private mutating func advance(_ state: State, at time: Double) -> Step {
        var distance: Int?
        var isNumbered = false
        switch state.line {
        case .shown(let row): return .shown(row: row)
        case .away(let lines, let numbered):
            distance = abs(lines)
            isNumbered = numbered
            if let up, up != (lines < 0) {
                // It went past the line. Once, and not far, it may turn.
                guard !isCorrected, abs(lines) < state.rows else { return fail(.notFound, state, at: time) }
                isCorrected = true
            }
            up = lines < 0
            if limit == nil { limit = travelled + abs(lines) + state.rows }
        case .toward(let direction):
            if let up, up != (direction == .up) { return fail(.notFound, state, at: time) }
            up = direction == .up
        case .unknown:
            guard up != nil else { return fail(.positionUnknown, state, at: time) }
        }
        guard let up else { return fail(.positionUnknown, state, at: time) }

        let left = limit.map { $0 - travelled } ?? Int.max
        guard left >= most else { return fail(.notFound, state, at: time) }

        // What scrolls out of one screen is still on the next for a third of it.
        let region = max(1, state.scrollingRows)
        let stride = max(1, region * 2 / 3)
        if let distance, isNumbered, hasMoved, distance > 2 * region {
            switch page {
            case .untried: return .pageKey(up: up, count: 1)
            case .moves(let lines):
                let count = min(3, (distance - 1) / max(1, lines))
                if count > 0, count * lines <= left { return .pageKey(up: up, count: count) }
            case .useless: break
            }
        }
        let wanted = min(distance.map { $0 + Self.margin } ?? stride, stride, left)
        return .wheel(up: up, steps: steps(for: wanted))
    }

    /// As many steps as surely go no farther than asked, one at the least, and
    /// few until it is known how far they go.
    private func steps(for lines: Int) -> Int {
        guard hasMoved else { return 1 }
        return max(1, min(lines / most, lastSteps * 2))
    }

    private mutating func fail(_ reason: Reason, _ state: State, at time: Double) -> Step {
        failure = (reason, time)
        idle = 0
        lastSteps = 1
        return goBack(state)
    }

    /// The next step back to where it began, as near as whole steps come.
    private mutating func goBack(_ state: State) -> Step {
        guard let failure, let began else { return .failed(.positionUnknown) }
        let off = state.travel - began.travel
        let least = single ?? most
        guard abs(off) * 2 > least else { return .failed(failure.reason) }
        let up = off > 0
        if let flightUp = lastReturn, flightUp != up {
            turns += 1
            guard turns < 3 else { return .failed(failure.reason) }
        }
        lastReturn = up
        if case .moves(let lines) = page, abs(off) > 2 * lines {
            return .pageKey(up: up, count: min(3, abs(off) / lines - 1))
        }
        let stride = max(1, max(1, state.scrollingRows) * 2 / 3)
        return .wheel(up: up, steps: steps(for: min(abs(off), stride)))
    }
}

#endif // !SWIFTTERM_EMBEDDED
