//
//  TerminalViewScreenLines.swift
//  SwiftTerm
//
//  Lets a host keep lines of the alternate screen, where the program scrolls
//  its own text, and bring them back into view.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation

/// A line of the alternate screen that a host keeps.
///
/// The line is the program's text, not a row: it goes where the program draws
/// it. It lasts until the host removes it or the program leaves the alternate
/// screen.
public struct ScreenLine: Hashable, Sendable {
    let id: ScreenLineFollower.ID
}

/// The text of a kept line and of the lines around it, for a host that wants
/// to keep the line again after it attached to the same program anew.
public struct ScreenLineText: Hashable, Codable, Sendable {
    public var text: String
    /// The lines with text above it, the nearest last.
    public var above: [String]
    /// The lines with text below it, the nearest first.
    public var below: [String]

    public init(text: String, above: [String] = [], below: [String] = []) {
        self.text = text
        self.above = above
        self.below = below
    }
}

/// Feeds the completed frames of the alternate screen to a follower, on
/// whatever thread the program's output is parsed.
///
/// Every call that takes a terminal runs under that terminal's lock, and the
/// lock of this type is only ever taken inside it. Nothing here waits for a
/// frame to be drawn, so lines are followed in a view that is not on screen.
final class ScreenLineTracker: Sendable {
    /// A row as it was last read, with what tells whether it changed since.
    private struct ReadRow: Sendable {
        let identity: BufferLine.RenderIdentity
        let generation: UInt64
        let row: ScreenRow
    }

    private struct State: Sendable {
        var follower = ScreenLineFollower()
        var read: [ReadRow] = []
        var columns = 0
        var observedAt: UInt64 = 0
        var askedAt: UInt64 = 0
        var isAsked = false
        var onChange: (@Sendable () -> Void)?
    }

    /// While no line is kept, frames that follow each other faster than this
    /// are not all read. The last one of a batch always is.
    private static let rest: UInt64 = 4_000_000
    /// How long a frame may be the answer to a scroll that was asked for.
    private static let answering: UInt64 = 1_000_000_000

    private let state = Locked(State())

    func configure(onChange: @escaping @Sendable () -> Void) {
        state.withLock { $0.onChange = onChange }
    }

    // MARK: Frames

    /// Takes the frame that a program completed, unless another was read just
    /// now and nothing is kept.
    func frameCompleted(_ terminal: Terminal) {
        observe(terminal, mayRest: true)
    }

    /// Takes what a parsed batch of output left on the screen, unless the
    /// program holds the display for the rest of a frame.
    func batchParsed(_ terminal: Terminal) {
        guard !terminal.synchronizedOutputActive else { return }
        observe(terminal, mayRest: false)
    }

    /// Ends following when the program leaves the alternate screen.
    func bufferActivated(_ terminal: Terminal) {
        guard !terminal.isDisplayBufferAlternate else { return }
        let notify = state.withLock { state -> (@Sendable () -> Void)? in
            guard !state.read.isEmpty else { return nil }
            let wasKeeping = state.follower.isKeeping
            state.follower.reset()
            state.read = []
            return wasKeeping ? state.onChange : nil
        }
        notify?()
    }

    private func observe(_ terminal: Terminal, mayRest: Bool) {
        terminal.terminalLock.preconditionLocked()
        guard terminal.isDisplayBufferAlternate else { return }
        let notify = state.withLock { state -> (@Sendable () -> Void)? in
            let now = DispatchTime.now().uptimeNanoseconds
            if mayRest, !state.follower.isKeeping, now < state.observedAt + Self.rest { return nil }
            guard read(terminal, into: &state) else { return nil }
            state.observedAt = now
            let isAnswer = now < state.askedAt + Self.answering
            if !isAnswer && state.isAsked {
                state.follower.expect(nil)
                state.isAsked = false
            }
            // A program that nobody asked jumps when it writes more than the
            // screen holds, and that is further down.
            let moved = state.follower.observe(state.read.map(\.row), columns: state.columns,
                                               unasked: isAnswer ? nil : .down)
            return moved ? state.onChange : nil
        }
        notify?()
    }

    /// Reads the rows that changed, and says whether any did.
    private func read(_ terminal: Terminal, into state: inout State) -> Bool {
        let buffer = terminal.displayBuffer
        let lines = buffer.lines
        let columns = terminal.cols
        let count = min(terminal.rows, max(0, lines.count - buffer.yDisp))
        var changed = state.columns != columns || state.read.count != count
        if changed {
            state.columns = columns
            state.read.removeAll(keepingCapacity: true)
        }
        for index in 0..<count {
            let line = lines[buffer.yDisp + index]
            let generation = line.contentGeneration
            if index < state.read.count {
                let known = state.read[index]
                if known.identity === line.renderIdentity && known.generation == generation { continue }
            }
            let row = ReadRow(identity: line.renderIdentity, generation: generation,
                              row: ScreenRow(line, columns: columns))
            if index < state.read.count {
                if state.read[index].row != row.row { changed = true }
                state.read[index] = row
            } else {
                state.read.append(row)
            }
        }
        return changed
    }

    // MARK: Input

    /// Notes that a scroll was asked for, up, down, or with nil another input
    /// that may move the screen either way.
    func asked(_ direction: ScreenLineFollower.Direction?, lines: Int = 0) {
        state.withLock { state in
            state.askedAt = DispatchTime.now().uptimeNanoseconds
            state.isAsked = direction != nil
            state.follower.expect(direction, lines: lines)
        }
    }

    /// About what a page key asks for: a screen, or the half of one.
    private var pageLines: Int { state.withLock { $0.read.count / 2 } }

    /// Notes what the person typed.
    func typed(_ bytes: [UInt8]) {
        switch bytes {
        case EscapeSequences.cmdPageUp: asked(.up, lines: pageLines)
        case EscapeSequences.cmdPageDown: asked(.down, lines: pageLines)
        default: asked(nil)
        }
    }

    // MARK: Lines

    func keep(row: Int, _ terminal: Terminal) -> ScreenLine? {
        batchParsed(terminal)
        guard terminal.isDisplayBufferAlternate else { return nil }
        return state.withLock { $0.follower.keep(row: row).map(ScreenLine.init) }
    }

    func keep(_ text: ScreenLineText, _ direction: ScreenLineFollower.Direction?, _ terminal: Terminal) -> ScreenLine? {
        batchParsed(terminal)
        return state.withLock {
            $0.follower.keep(text: text.text, above: text.above, below: text.below, direction: direction)
                .map(ScreenLine.init)
        }
    }

    func remove(_ line: ScreenLine) {
        state.withLock { $0.follower.remove(line.id) }
    }

    func row(of line: ScreenLine) -> Int? {
        state.withLock { $0.follower.row(of: line.id) }
    }

    func text(of line: ScreenLine) -> ScreenLineText? {
        state.withLock { state in
            state.follower.text(of: line.id).map { ScreenLineText(text: $0.text, above: $0.above, below: $0.below) }
        }
    }

    /// Where the screen stands now.
    var position: ScreenLineFollower.Position { state.withLock { $0.follower.position } }

    /// What a reveal of the line goes by, or nil once the line is not kept.
    func revealState(of line: ScreenLine, since began: ScreenLineFollower.Position) -> ScreenLineReveal.State? {
        state.withLock { state in
            guard state.follower.keeps(line.id) else { return nil }
            return ScreenLineReveal.State(of: line.id, in: state.follower, since: began, rows: state.read.count)
        }
    }
}

extension ScreenRow {
    /// The row a line of the buffer shows in its first `columns` cells.
    init(_ line: BufferLine, columns: Int) {
        let count = min(columns, line.count)
        var clusters: [UInt32: String]?
        var cells = [UInt32](repeating: Self.blank, count: count)
        cells.withUnsafeMutableBufferPointer { cells in
            for column in 0..<count {
                let cell = line.packedCell(at: column)
                switch cell.contentTag {
                case .codepoint:
                    cells[column] = cell.widthState == .spacerTail ? Self.wideTail : Self.cell(forScalar: cell.content)
                case .grapheme:
                    let view = line.packedView(at: column)
                    let value = Self.cell(forCluster: view.getScalarValues())
                    cells[column] = value
                    clusters = clusters ?? [:]
                    clusters![value] = view.getText()
                case .backgroundPalette, .backgroundRGB:
                    break
                }
            }
        }
        self.init(cells: cells, clusters: clusters)
    }
}

extension TerminalView {
    /// Starts following lines of the alternate screen. Called once, as the
    /// view is set up.
    func configureScreenLines() {
        let queue = eventQueue
        renderOwner.screenLines.configure { queue.post(.screenLinesChanged) }
    }

    /// Runs on the main thread once the row of a kept line changed.
    func screenLinesChanged() {
#if os(macOS)
        screenLineRevealRun?.advance()
#endif
        onScreenLinesChanged?()
    }

    /// Keeps the line that the alternate screen shows on a row, counted from 0
    /// at the top, and follows it while the program scrolls: ask
    /// ``viewportRow(of:)`` where it is, and set ``onScreenLinesChanged`` to
    /// hear when that changed.
    ///
    /// Returns `nil` on the normal screen, where the terminal scrolls itself,
    /// and for a row without text.
    public func keepScreenLine(atViewportRow row: Int) -> ScreenLine? {
        withTerminal { renderOwner.screenLines.keep(row: row, $0) }
    }

    /// Keeps a line by its text and its neighbors, for a host that attached
    /// anew to a program in which it kept the line before (see
    /// ``screenLineText(of:)``). The line has no row until the program shows
    /// it among one or more of those neighbors. It may be kept before the
    /// program opens the alternate screen.
    ///
    /// - Parameter direction: The way the line lies from what the screen shows
    ///   now, if the host knows. Without it ``reveal(_:completion:)`` has
    ///   nowhere to go until the line was seen.
    public func keepScreenLine(matching text: ScreenLineText,
                               direction: ScreenLineFollower.Direction? = nil) -> ScreenLine? {
        withTerminal { renderOwner.screenLines.keep(text, direction, $0) }
    }

    /// Stops following a line.
    public func removeScreenLine(_ line: ScreenLine) {
        renderOwner.screenLines.remove(line)
    }

    /// The row of the screen that shows a kept line, counted from 0 at the
    /// top, or `nil` while the line is out of view, or nothing tells which of
    /// several rows it is.
    public func viewportRow(of line: ScreenLine) -> Int? {
        renderOwner.screenLines.row(of: line)
    }

    /// A kept line's text as it reads by now, and its neighbors', or `nil` for
    /// a line that is not kept anymore.
    public func screenLineText(of line: ScreenLine) -> ScreenLineText? {
        renderOwner.screenLines.text(of: line)
    }

#if os(macOS)
    /// Brings a kept line into view by scrolling the program, the way a person
    /// would: with wheel steps, and page keys for a long way.
    ///
    /// A line in view is answered at once, and nothing is sent. Otherwise the
    /// program scrolls toward the line, no farther than the distance to it and
    /// one screen, and only until it stops moving; ``ScreenLineReveal`` has the
    /// rules. When the line does not come into view, the program is scrolled
    /// back to where it was. A key, a click or the wheel ends the reveal where
    /// it is, and so does another one.
    ///
    /// - Parameter completion: Runs on the main thread when it is over, before
    ///   this method returns where nothing has to be sent.
    public func reveal(_ line: ScreenLine, completion: @escaping (ScreenLineReveal.Outcome) -> Void) {
        cancelReveal()
        let run = ScreenLineRevealRun(view: self, line: line, completion: completion)
        screenLineRevealRun = run
        run.start()
    }

    /// Ends a reveal where it is. Its completion hears
    /// ``ScreenLineReveal/Outcome/cancelled``.
    public func cancelReveal() {
        screenLineRevealRun?.finish(.cancelled)
    }
#endif
}

#if os(macOS)
/// One reveal under way: the stepper, its clock, and the view it scrolls.
@MainActor
final class ScreenLineRevealRun {
    private weak var view: TerminalView?
    private let line: ScreenLine
    private var completion: ((ScreenLineReveal.Outcome) -> Void)?
    private var reveal = ScreenLineReveal(at: ProcessInfo.processInfo.systemUptime)
    private var timer: Timer?
    private var isSending = false
    private let began: ScreenLineFollower.Position

    init(view: TerminalView, line: ScreenLine, completion: @escaping (ScreenLineReveal.Outcome) -> Void) {
        self.view = view
        self.line = line
        self.completion = completion
        began = view.renderOwner.screenLines.position
    }

    func start() {
        advance()
        guard completion != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard self != nil else { return timer.invalidate() }
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Looks at the last frame and does the next step.
    func advance() {
        guard completion != nil, !isSending else { return }
        guard let view else { return finish(.cancelled) }
        guard view.isShowingAlternateBuffer,
              let state = view.renderOwner.screenLines.revealState(of: line, since: began) else {
            return finish(.failed(.screenClosed))
        }
        isSending = true
        defer { isSending = false }
        switch reveal.next(state, at: ProcessInfo.processInfo.systemUptime) {
        case .wait: break
        case .shown(let row): finish(.shown(row: row))
        case .failed(let reason): finish(.failed(reason))
        case .wheel(let up, let steps): reveal.sent(view.scrollAsWheel(up: up, lines: steps))
        case .pageKey(let up, let count):
            for _ in 0..<count { up ? view.pageUp() : view.pageDown() }
        }
    }

    func finish(_ outcome: ScreenLineReveal.Outcome) {
        timer?.invalidate()
        timer = nil
        if view?.screenLineRevealRun === self { view?.screenLineRevealRun = nil }
        let completion = completion
        self.completion = nil
        completion?(outcome)
    }
}
#endif

#endif
#endif // !SWIFTTERM_EMBEDDED
