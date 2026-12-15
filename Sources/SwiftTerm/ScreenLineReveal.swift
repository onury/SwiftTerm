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
/// looked for in steps that leave part of each screen in view, up to the end of
/// the text, and from there once the other way. A line of which nothing is known is not looked for. What it goes by is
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
        /// How many lines later this frame stands than the one it began with,
        /// where that is known: ``ScreenLineFollower/lines(since:)``.
        public var offset: Int?
        /// The rows of the screen, and those that scroll.
        public var rows: Int
        public var scrollingRows: Int

        public init(line: ScreenLineFollower.Whereabouts, travel: Int, breaks: Int, offset: Int? = nil,
                    rows: Int, scrollingRows: Int) {
            self.offset = offset
            self.line = line
            self.travel = travel
            self.breaks = breaks
            self.rows = rows
            self.scrollingRows = scrollingRows
        }

        /// The state for a line of a follower, with the place of the frame that
        /// the reveal began with.
        public init(of id: ScreenLineFollower.ID, in follower: ScreenLineFollower,
                    since began: ScreenLineFollower.Position, rows: Int) {
            self.init(line: follower.whereabouts(of: id), travel: follower.travel, breaks: follower.breaks,
                      offset: follower.lines(since: began), rows: rows, scrollingRows: follower.scrollingRows)
        }
    }

    /// How long a step may go without moving anything, and how often.
    static let patience = 0.5
    static let patienceCount = 2
    /// How long after the last movement a step counts as done.
    static let settling = 0.06
    /// The longest time to look for the line, and to go back.
    static let longest = 3.5
    static let longestReturn = longest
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
    /// How many lines later it stands than where it began, reckoned where no
    /// frame says.
    private var net = 0
    private var isCorrected = false
    private var hasTurned = false
    private var idle = 0
    private var hasMoved = false
    private var lastSteps = 0
    /// The lines that one step alone moves, and the most per step ever seen.
    private var single: Int?
    private var most = 1
    /// The most steps at once whose movement was seen.
    private var proven = 1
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
        if failure == nil { travelled += abs(moved) }
        net += moved
        if state.breaks != last.breaks, let flight {
            // Nothing says how far that was: as far as it may have been.
            var pageLines = state.rows
            if case .moves(let lines) = page { pageLines = lines }
            let lines = flight.isPage ? flight.steps * pageLines
                : flight.steps <= proven && single != nil ? flight.steps * most : max(flight.steps * most, state.scrollingRows)
            if failure == nil { travelled += lines }
            net += flight.up ? -lines : lines
        }
        if let offset = state.offset { net = offset }

        if case .shown(let row) = state.line {
            // Steps that are still landing take the line on to another row, or
            // past the screen: the answer waits for them.
            guard var flight, time - flight.sentAt < Self.patience else { return .shown(row: row) }
            if moved != 0 || state.breaks != last.breaks {
                flight.movedAt = time
                self.flight = flight
            }
            guard time - (flight.movedAt ?? flight.sentAt) >= Self.settling else { return .wait }
            return .shown(row: row)
        }
        if let failure, time - failure.at >= Self.longestReturn { return .failed(failure.reason) }
        if failure == nil, time - startedAt >= Self.longest { return fail(.timedOut, state, at: time) }

        if var flight {
            // New text can move the screen against a step. That is no answer.
            if moved * (flight.up ? -1 : 1) > 0 || state.breaks != last.breaks { flight.movedAt = time }
            self.flight = flight
            let way = (state.travel - flight.travel) * (flight.up ? -1 : 1)
            if let movedAt = flight.movedAt {
                var expected = flight.isPage ? Int.max : flight.steps * most
                var isMeasured = single != nil
                if flight.isPage, case .moves(let lines) = page { (expected, isMeasured) = (flight.steps * lines, true) }
                guard way >= expected && isMeasured || time - movedAt >= Self.settling else { return .wait }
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
                    if idle >= Self.patienceCount, hasMoved, !hasTurned, case .toward = state.line {
                        // The text ended, and only the way was known: it lies
                        // the other way after all.
                        hasTurned = true
                        idle = 0
                        lastSteps = 0
                        up = !flight.up
                        return advance(state, at: time)
                    }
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
            // It went so far that nothing was left to tell how far, or the text
            // repeats too much to tell.
            if flight.steps > proven || single == nil { most *= 2 }
            lastSteps = 0
        } else if way > 0, flight.steps > 0 {
            if flight.steps == 1 { single = way }
            most = max(most, (way + flight.steps - 1) / flight.steps)
            proven = max(proven, flight.steps)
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
        case .about(let lines):
            // Only the way is sure, and that it is not much farther.
            if let up, up != (lines < 0) {
                // It ought to have passed the line. Half a screen on, it turns.
                if abs(lines) * 2 >= state.scrollingRows {
                    guard !isCorrected else { return fail(.notFound, state, at: time) }
                    isCorrected = true
                    self.up = lines < 0
                }
            } else {
                up = lines < 0
            }
            if limit == nil { limit = travelled + abs(lines) * 3 / 2 + 2 * state.rows }
        case .toward(let direction):
            // After a jump that nothing measured, the way it took is as sure.
            if let up, up != (direction == .up) {
                guard hasTurned || state.breaks != began?.breaks else { return fail(.notFound, state, at: time) }
            } else {
                up = direction == .up
            }
        case .unknown:
            guard up != nil else { return fail(.positionUnknown, state, at: time) }
        }
        guard let up else { return fail(.positionUnknown, state, at: time) }

        let left = limit.map { $0 - travelled } ?? Int.max
        guard left >= most else { return fail(.notFound, state, at: time) }

        // Half of what one screen shows is still on the next.
        let region = max(1, state.scrollingRows)
        let stride = max(1, region / 2)
        var ahead = distance ?? Int.max
        if case .about(let lines) = state.line { ahead = abs(lines) }
        if hasMoved, ahead > 2 * region {
            switch page {
            case .untried: return .pageKey(up: up, count: 1)
            case .moves(let lines):
                // Several at once only over lines that were all seen. Over others
                // one, where part of each screen is still on the next.
                let count = isNumbered ? min(5, (ahead - 1) / max(1, lines)) : lines <= region * 3 / 4 ? 1 : 0
                if count > 0, count * lines <= left { return .pageKey(up: up, count: count) }
            case .useless: break
            }
        }
        let wanted = min(distance.map { $0 + Self.margin } ?? stride, stride, left)
        return .wheel(up: up, steps: steps(for: wanted))
    }

    /// As many steps as go no farther than asked, one at the least: one more each
    /// time, as a program may scroll farther the more steps come at once.
    private func steps(for lines: Int) -> Int {
        guard hasMoved else { return 1 }
        var steps = 1
        while steps <= lastSteps, (steps + 1) * (most + (steps < proven ? 0 : 1)) <= lines { steps += 1 }
        return steps
    }

    private mutating func fail(_ reason: Reason, _ state: State, at time: Double) -> Step {
        failure = (reason, time)
        idle = 0
        lastSteps = 1
        return goBack(state)
    }

    /// The next step back to where it began, as near as whole steps come.
    private mutating func goBack(_ state: State) -> Step {
        guard let failure else { return .failed(.positionUnknown) }
        let off = net
        let least = single ?? most
        guard abs(off) * 2 > least else { return .failed(failure.reason) }
        let up = off > 0
        if let flightUp = lastReturn, flightUp != up {
            turns += 1
            guard turns < 3 else { return .failed(failure.reason) }
        }
        lastReturn = up
        if case .moves(let lines) = page, abs(off) > 2 * lines {
            return .pageKey(up: up, count: min(8, abs(off) / lines - 1))
        }
        let stride = max(1, state.scrollingRows / 2)
        return .wheel(up: up, steps: steps(for: min(abs(off), stride)))
    }
}

#endif // !SWIFTTERM_EMBEDDED
