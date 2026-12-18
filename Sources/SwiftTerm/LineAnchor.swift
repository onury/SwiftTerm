//
//  LineAnchor.swift
//
//  Anchors that a host keeps on lines of the normal buffer.
//

/// A line of the normal buffer that a host keeps, to find its row again later.
///
/// Get one from ``Terminal/addLineAnchor(atRow:)`` and ask
/// ``Terminal/state(of:)`` or ``Terminal/row(of:)`` where the line is now. The
/// row moves when output scrolls, when old lines leave the scrollback, and when
/// a new width wraps the text in other places.
///
/// A program can also erase its output and print it again, for example after a
/// resize. The anchor then finds the line by its text and by the lines next to
/// it. An anchor never moves to a line that it cannot tell from another one; it
/// is lost instead.
///
/// An anchor has no accessible contents, and it belongs to the terminal that
/// made it. Only use it through that terminal.
public final class LineAnchor {
    /// Where the line of an anchor is.
    public enum State: Equatable, Sendable {
        /// The line is in the normal buffer. `row` counts from the first row of
        /// the scrollback.
        case live(row: Int)
        /// The line is not in the normal buffer. It can become live again, when
        /// the program prints the line again.
        case lost(LossReason)
    }

    /// Why an anchor is lost.
    public enum LossReason: Equatable, Sendable {
        /// The line left the top of the scrollback: newer output or a smaller
        /// scrollback size pushed it out, or the host cleared the scrollback.
        case trimmed
        /// The program erased the line.
        case erased
        /// A full reset replaced the buffer.
        case reset
        /// Other text is in the place of the line.
        case replaced
    }

    /// The first row of the logical line that the text starts in. It identifies
    /// the line only while `recycleGeneration` is the same.
    var line: BufferLine
    var recycleGeneration: UInt64
    /// The index of the first glyph of `text` in its logical line. It is not 0
    /// when the program broke the lines in other places than before.
    var start = 0
    /// The text of the logical line that the host anchored.
    var text: [LineGlyph]
    /// The glyph of `text` that the anchored row started with. The row of the
    /// anchor is the row of this glyph, which a new width can move to another
    /// row of the logical line.
    var mark: Int
    /// True when other text follows on the last row of `text`.
    var isFollowed = false
    /// True while the cursor is on the line, so that its text can be a part of
    /// what the program is about to write.
    var isOpen = false
    /// True when the program erased the start of a row of the line since the
    /// last check. What is there next can be a different line.
    var isErased = false
    var before = LineText.Neighbors()
    var after = LineText.Neighbors()

    /// True when another line had the same text. The text alone does not
    /// identify such a line.
    var repeats = false
    /// True when another line had the same text and the same neighbors.
    /// Nothing identifies such a line after the program erases it.
    var hasTwin = false
    /// False when `text` changed, so that the rows which were already searched
    /// for other lines with the same text must be searched again.
    var isCounted = true

    /// The buffer row of `line` at the last check.
    var row: Int
    /// The distance from `line` to the row of the anchor.
    var markOffset = 0
    /// The rows from `line` to the end of the logical line that `text` ends in.
    var rowCount = 1
    /// The rows around `line` that hold the neighbors.
    var neighborRowsAbove = 0
    var neighborRowsBelow = 0
    /// The contents of the rows of the text, and of the neighbors, at the last
    /// check.
    var textSignature: UInt64 = 0
    var neighborSignature: UInt64 = 0

    /// Nil while the anchor is live.
    var loss: LossReason?
    /// The screen when the anchor was last live. A copy that was there then, and
    /// did not change, is a different line.
    var screenAtLoss: LineAnchorStore.Screen?
    /// How many more rows of output are searched for the line: as many as the
    /// buffer holds, after which a line that has not come back is not looked
    /// for any more.
    var rowsToSearch = 0
    /// How many more rows drawn over in place, with nothing scrolled, are
    /// searched: ten screens. A program that prints its output again fills
    /// one screen in place at most before it scrolls; one that redraws its
    /// screen, a progress display, would otherwise keep the search going in
    /// every batch for as long as the buffer has rows.
    var redrawnRowsToSearch = 0
    static func redrawnRows(in buffer: Buffer) -> Int { buffer.rows * 10 }

    init(line: BufferLine, row: Int, text: [LineGlyph], mark: Int) {
        self.line = line
        self.recycleGeneration = line.recycleGeneration
        self.row = row
        self.text = text
        self.mark = mark
    }

    /// The glyphs that must be the same next to the text when a part of the
    /// neighbors is different.
    private static let enoughGlyphs = 60

    /// Whether the lines next to a copy of the text show that the copy is the
    /// line of this anchor.
    func isIdentified(before: LineText.Agreement, after: LineText.Agreement) -> Bool {
        if repeats {
            return after.isFull && (before.isFull || before.isAtSameEnd)
        }
        return before.isFull || after.isFull
            || (before.hasNearest && after.hasNearest && before.count + after.count >= Self.enoughGlyphs)
            || ((before.isComplete || self.before.isEmpty) && (after.isComplete || self.after.isEmpty))
    }

    /// As `isIdentified`, for a copy with more text at its end. A line can start
    /// with all the text of another one, so this needs more.
    func isIdentifiedGrown(before: LineText.Agreement, after: LineText.Agreement) -> Bool {
        repeats ? before.isFull && after.isFull
            : before.isFull || (before.isComplete && after.isComplete)
    }

    var state: State {
        if let loss { return .lost(loss) }
        return .live(row: row + markOffset)
    }
}

/// The anchors of one terminal, and what is necessary to keep them correct.
///
/// The parser does not know the anchors. The terminal calls ``settle(_:)`` when
/// output is complete: at the end of a parsed batch, or of a synchronized
/// update. The cost of one call is a few comparisons for each anchor, and text
/// is read only where rows changed.
final class LineAnchorStore {
    /// The rows of the screen at one moment, and the last row above them.
    /// Output cannot change the rows above the screen.
    struct Screen {
        struct Row {
            let line: BufferLine
            let recycleGeneration: UInt64
            let contentGeneration: UInt64

            init(_ line: BufferLine) {
                self.line = line
                recycleGeneration = line.recycleGeneration
                contentGeneration = line.contentGeneration
            }

            var isUnchanged: Bool {
                line.recycleGeneration == recycleGeneration && line.contentGeneration == contentGeneration
            }
        }

        /// The last row above the screen, nil when there is none.
        var lastAbove: Row?
        var top = 0
        var rows: [Row] = []
        var lineCount = 0
        var cursorRow = 0

        init() {}

        init(_ buffer: Buffer) {
            let lines = buffer.lines
            lineCount = lines.count
            top = min(max(buffer.yBase, 0), lineCount)
            cursorRow = buffer.yBase + buffer.y
            if top > 0 {
                lastAbove = Row(lines[top - 1])
            }
            rows.reserveCapacity(lineCount - top)
            for row in top..<lineCount {
                rows.append(Row(lines[row]))
            }
        }

        func isUnchanged(in buffer: Buffer) -> Bool {
            let lines = buffer.lines
            guard buffer.yBase == top, lines.count == lineCount,
                  buffer.yBase + buffer.y == cursorRow else { return false }
            if let lastAbove {
                guard lines[top - 1] === lastAbove.line, lastAbove.isUnchanged else { return false }
            }
            for (index, row) in rows.enumerated() {
                guard lines[top + index] === row.line, row.isUnchanged else { return false }
            }
            return true
        }

        /// The end of the rows that were above this screen and are still in
        /// `buffer`: 0 when none of them is.
        func endOfRowsAbove(in buffer: Buffer) -> Int {
            guard let lastAbove, lastAbove.line.recycleGeneration == lastAbove.recycleGeneration else {
                return 0
            }
            return LineAnchorStore.row(of: lastAbove.line, near: top - 1, in: buffer).map { $0 + 1 } ?? 0
        }

        /// How many rows of the screen now differ from this one's, where the
        /// screen stands where it stood: the rows output drew over in place.
        func changedRows(in buffer: Buffer) -> Int {
            let lines = buffer.lines
            guard buffer.yBase == top else { return 0 }
            var changed = max(lines.count - lineCount, 0)
            for (index, row) in rows.enumerated() where top + index < lines.count {
                if lines[top + index] !== row.line || !row.isUnchanged { changed += 1 }
            }
            return changed
        }

        /// Whether `line` was on this screen with the contents that it has now.
        func holds(_ line: BufferLine) -> Bool {
            rows.contains { $0.line === line && $0.isUnchanged }
        }
    }

    /// The glyphs that the first part of a line must have to be known again at
    /// the top of the buffer, where few lines come before it.
    private static let enoughStart = 8

    private(set) var anchors: [LineAnchor] = []
    /// The buffer that the anchors are in. A full reset makes a new one.
    private var bufferRef: BufferRef
    private var screen: Screen
    /// The end of the rows that the last count of copies read.
    private var counted = Screen()
    private var isCleared = false
    /// True when an anchor moved, was lost or was found.
    private(set) var hasChanges = false

    init(_ buffer: Buffer) {
        bufferRef = buffer.selfRef
        screen = Screen(buffer)
    }

    var isEmpty: Bool { anchors.isEmpty }

    func takeChanges() -> Bool {
        defer { hasChanges = false }
        return hasChanges
    }

    func contains(_ anchor: LineAnchor) -> Bool {
        anchors.contains { $0 === anchor }
    }

    // MARK: Adding and removing

    func add(atRow row: Int, in buffer: Buffer) -> LineAnchor? {
        settle(buffer)
        guard row >= 0, row < buffer.lines.count else { return nil }
        let text = LineText(buffer, rows: 0..<buffer.lines.count)
        // The first glyph of the row, or the last one before it on a blank row
        // of a logical line.
        var glyph = text.firstGlyph(ofRow: row)
        var head = row
        while head > 0 && buffer.lines[head].isWrapped { head -= 1 }
        let end = Self.endOfLogicalLine(from: row, in: buffer)
        let range = text.firstGlyph(ofRow: head)..<text.firstGlyph(ofRow: end)
        guard !range.isEmpty else { return nil }
        glyph = min(max(glyph, range.lowerBound), range.upperBound - 1)

        let anchor = LineAnchor(line: buffer.lines[head], row: head,
                                text: Array(text.glyphs[range]), mark: glyph - range.lowerBound)
        place(anchor, at: range.lowerBound, of: text, in: buffer)
        let position = range.lowerBound
        for copy in Self.copies(of: [anchor], in: text, from: 0)[0] where copy != position {
            noteCopy(of: anchor, at: copy, in: text)
        }
        anchors.append(anchor)
        return anchor
    }

    func remove(_ anchor: LineAnchor) {
        anchors.removeAll { $0 === anchor }
    }

    // MARK: State

    /// The state of an anchor while output is not complete. It compares the
    /// text where the anchor is, and it does not search.
    func unsettledState(of anchor: LineAnchor, in buffer: Buffer) -> LineAnchor.State {
        guard anchor.loss == nil else { return anchor.state }
        guard bufferRef === buffer.selfRef else { return .lost(.reset) }
        guard let row = locate(anchor, in: buffer) else { return .lost(.erased) }
        if textSignature(of: anchor, at: row, in: buffer).hash == anchor.textSignature {
            return .live(row: row + anchor.markOffset)
        }
        let text = LineText(buffer, rows: Self.surroundings(of: anchor, at: row))
        let position = text.firstGlyph(ofRow: row) + anchor.start
        guard textEnd(of: anchor, at: position, in: text) != nil else {
            return .lost(Self.isBlank(anchor, at: row, in: text) ? .erased : .replaced)
        }
        return .live(row: text.row(ofGlyph: position + anchor.mark))
    }

    /// The end of the line of an anchor whose rows changed, nil when they do not
    /// show that line any more. It is past the end of the kept text when the
    /// line got more text.
    private func textEnd(of anchor: LineAnchor, at position: Int, in text: LineText) -> Int? {
        guard text.matches(anchor.text, at: position) else { return nil }
        let end = position + anchor.text.count
        let before = text.agreement(before: position, with: anchor.before)
        if anchor.isFollowed ? text.isBoundary(end) : text.isLineBoundary(end) {
            // The program can have drawn another line with the same text here.
            let after = text.agreement(after: end, with: anchor.after)
            return anchor.isIdentified(before: before, after: after) ? end : nil
        }
        // A different line can start with the same text.
        let grownEnd = text.logicalLine(ofGlyph: end).upperBound
        if !anchor.isErased {
            // The program appended to the line.
            if before.hasNearest || anchor.before.isEmpty { return grownEnd }
        } else if anchor.isOpen {
            // The program can draw the line again with the next part of it.
            if before.isFull { return grownEnd }
            if before.isAtSameEnd && !isCleared && anchor.text.count >= Self.enoughStart { return grownEnd }
        }
        let after = text.agreement(after: grownEnd, with: anchor.after)
        return text.isWordEnd(end) && anchor.isIdentifiedGrown(before: before, after: after) ? grownEnd : nil
    }

    // MARK: Events

    /// The program is about to erase rows. `isWholeScreen` is true when it
    /// erases all of the screen, or the scrollback.
    func willErase(_ buffer: Buffer, isWholeScreen: Bool) {
        countCopies(buffer)
        if isWholeScreen {
            isCleared = true
            for anchor in anchors { anchor.isErased = true }
        }
    }

    /// The program is about to erase a row from its start.
    func willErase(row: Int, in buffer: Buffer) {
        guard row < buffer.lines.count else { return }
        var head = row
        while head > 0 && buffer.lines[head].isWrapped { head -= 1 }
        let line = buffer.lines[head]
        for anchor in anchors where anchor.line === line {
            anchor.isErased = true
        }
    }

    /// Anchors whose text a resize must not change. The rows of the cursor are
    /// cut at the new width, and a cut line is the same line.
    func willResize(_ buffer: Buffer) -> [LineAnchor] {
        guard bufferRef === buffer.selfRef else { return [] }
        countCopies(buffer)
        return anchors.filter { anchor in
            if anchor.loss != nil { return false }
            if case .live = unsettledState(of: anchor, in: buffer) { return true }
            return false
        }
    }

    func didResize(_ buffer: Buffer, intact: [LineAnchor]) {
        for anchor in intact {
            guard let row = locate(anchor, in: buffer) else { continue }
            let text = LineText(buffer, rows: Self.surroundings(of: anchor, at: row))
            let head = text.firstGlyph(ofRow: row)
            let position = head + anchor.start
            if text.matches(anchor.text, at: position), text.isBoundary(position + anchor.text.count) {
                move(anchor, toRow: row)
                place(anchor, at: position, of: text, in: buffer, keepsNeighbors: true)
                continue
            }
            // The resize cut the rows. Keep what is left of the line.
            let end = text.firstGlyph(ofRow: Self.endOfLogicalLine(from: row, in: buffer))
            guard head < end else { continue }
            let mark = text.firstGlyph(ofRow: row + anchor.markOffset)
            anchor.start = 0
            anchor.text = Array(text.glyphs[head..<end])
            anchor.mark = min(max(mark - head, 0), anchor.text.count - 1)
            anchor.hasTwin = anchor.hasTwin || anchor.repeats
            move(anchor, toRow: row)
            place(anchor, at: head, of: text, in: buffer, keepsNeighbors: true)
        }
        // The rows that a resize changes are no longer the rows of the screen
        // that a lost anchor keeps. A copy in them is a different line.
        let lost = anchors.filter { $0.loss != nil && $0.rowsToSearch > 0 }
        if !lost.isEmpty {
            let text = LineText(buffer, rows: 0..<buffer.lines.count)
            for (anchor, copies) in zip(lost, Self.copies(of: lost, in: text, from: 0)) {
                anchor.screenAtLoss = nil
                anchor.repeats = anchor.repeats || !copies.isEmpty
            }
        }
        settle(buffer, isResize: true)
    }

    // MARK: Settling

    /// Brings the anchors up to date with `buffer`, whose output is complete.
    ///
    /// - Parameter isResize: True after a resize. It can change rows above the
    ///   screen and leave the screen as it was, and it is not output.
    func settle(_ buffer: Buffer, isResize: Bool = false) {
        let wasReset = bufferRef !== buffer.selfRef
        if !wasReset && !isCleared && !isResize && screen.isUnchanged(in: buffer) {
            return
        }
        defer {
            bufferRef = buffer.selfRef
            isCleared = isCleared && isResize
            screen = Screen(buffer)
        }
        guard !anchors.isEmpty else { return }

        let unchangedEnd = wasReset || isResize ? 0 : screen.endOfRowsAbove(in: buffer)
        let drawnOver = anchors.contains { $0.loss != nil } ? screen.changedRows(in: buffer) : 0
        let onScreen = LazyText(buffer, from: min(screen.top, buffer.yBase) - Self.neighborRows)
        var searched: [LineAnchor] = []
        for anchor in anchors {
            if anchor.loss == nil {
                if wasReset {
                    lose(anchor, .reset, in: buffer)
                } else {
                    check(anchor, in: buffer, unchangedEnd: unchangedEnd, onScreen: onScreen)
                }
            } else if !isResize {
                // The output since the last search: the rows that scrolled
                // away, or with none, the screen it was drawn over.
                let scrolled = max(buffer.yBase - unchangedEnd, 0)
                if scrolled > 0 {
                    anchor.rowsToSearch = max(anchor.rowsToSearch - scrolled, 0)
                } else {
                    anchor.redrawnRowsToSearch = max(anchor.redrawnRowsToSearch - drawnOver, 0)
                    if anchor.redrawnRowsToSearch == 0 { anchor.rowsToSearch = 0 }
                }
            }
            if anchor.loss != nil {
                if isCleared || wasReset {
                    anchor.rowsToSearch = buffer.lines.maxLength
                    anchor.redrawnRowsToSearch = LineAnchor.redrawnRows(in: buffer)
                }
                if anchor.rowsToSearch > 0 {
                    searched.append(anchor)
                }
            }
        }
        if !searched.isEmpty {
            search(for: searched, in: buffer, from: unchangedEnd)
        }
    }

    /// Checks a live anchor, and loses it when its line is gone.
    private func check(_ anchor: LineAnchor, in buffer: Buffer, unchangedEnd: Int, onScreen: LazyText) {
        guard let row = locate(anchor, in: buffer) else {
            lose(anchor, isCleared ? .erased : reasonForMissingLine(anchor, in: buffer), in: buffer)
            return
        }
        move(anchor, toRow: row)
        if row + anchor.rowCount + anchor.neighborRowsBelow <= unchangedEnd {
            anchor.isOpen = false
            return
        }
        let signature = textSignature(of: anchor, at: row, in: buffer)
        let isTextUnchanged = signature.hash == anchor.textSignature
        if isTextUnchanged && neighborSignature(of: anchor, in: buffer) == anchor.neighborSignature {
            updateOpen(anchor, in: buffer)
            return
        }

        let rows = (row - Self.neighborRows)..<(signature.end + Self.neighborRows)
        let text = rows.lowerBound >= onScreen.firstRow ? onScreen.text : LineText(buffer, rows: rows)
        let position = text.firstGlyph(ofRow: row) + anchor.start
        if !isTextUnchanged {
            guard let end = textEnd(of: anchor, at: position, in: text) else {
                lose(anchor, isCleared || Self.isBlank(anchor, at: row, in: text) ? .erased : .replaced,
                     in: buffer)
                return
            }
            let keptEnd = position + anchor.text.count
            if end > keptEnd {
                anchor.text.append(contentsOf: text.glyphs[keptEnd..<end])
                anchor.isCounted = false
            }
        }
        place(anchor, at: position, of: text, in: buffer)
    }

    private func lose(_ anchor: LineAnchor, _ reason: LineAnchor.LossReason, in buffer: Buffer) {
        anchor.loss = reason
        anchor.screenAtLoss = screen
        // Nothing prints again a line that only scrolled away.
        anchor.rowsToSearch = reason == .trimmed ? 0 : buffer.lines.maxLength
        anchor.redrawnRowsToSearch = LineAnchor.redrawnRows(in: buffer)
        if reason == .trimmed {
            anchor.repeats = true
        }
        hasChanges = true
    }

    /// Why a line that the program did not clear is not in the buffer.
    private func reasonForMissingLine(_ anchor: LineAnchor, in buffer: Buffer) -> LineAnchor.LossReason {
        // Lines leave the top in order, so a row above the line that is still
        // there shows that the line did not leave that way.
        if screen.endOfRowsAbove(in: buffer) > 0 {
            return anchor.row < screen.top ? .trimmed : .erased
        }
        let above = screen.rows.prefix(max(anchor.row - screen.top, 0))
        let isRowAboveLeft = above.contains { row in
            row.line.recycleGeneration == row.recycleGeneration && Self.row(of: row.line, near: 0, in: buffer) != nil
        }
        if isRowAboveLeft { return .erased }
        return anchor.row < screen.top || buffer.lines.isFull || buffer.lines.count < screen.lineCount
            ? .trimmed : .erased
    }

    // MARK: Searching

    private func search(for lost: [LineAnchor], in buffer: Buffer, from unchangedEnd: Int) {
        let recent = LineText(buffer, rows: (unchangedEnd - Self.neighborRows)..<buffer.lines.count)
        let found = Self.copies(of: lost, in: recent, from: 0, isWhole: false)
        var all: LineText?
        for (anchor, positions) in zip(lost, found) {
            guard !anchor.hasTwin,
                  positions.contains(where: {
                      isCandidate(anchor, at: $0, in: recent) || isGrownCandidate(anchor, at: $0, in: recent)
                  }) else { continue }
            let text = all ?? LineText(buffer, rows: 0..<buffer.lines.count)
            all = text
            guard let copy = choose(for: anchor, in: text, buffer: buffer) else { continue }
            find(anchor, at: copy.position, isGrown: copy.isGrown, of: text, in: buffer)
        }
    }

    /// Whether a copy can be the line of `anchor` when there is no other copy.
    private func isCandidate(_ anchor: LineAnchor, at position: Int, in text: LineText) -> Bool {
        let end = position + anchor.text.count
        let before = text.agreement(before: position, with: anchor.before)
        if anchor.isOpen {
            return before.isFull
        }
        let after = text.agreement(after: end, with: anchor.after)
        // Text on the same row must be the text that was next to the line.
        guard text.isBoundary(end), text.isLineBoundary(position) || before.hasNearest,
              text.isLineBoundary(end) || after.hasNearest else { return false }
        return anchor.isIdentified(before: before, after: after)
    }

    /// Whether the line at `position` can be the line of `anchor` with more text
    /// at its end. The lines next to it must show that: a line can start with
    /// all the text of another one.
    private func isGrownCandidate(_ anchor: LineAnchor, at position: Int, in text: LineText) -> Bool {
        guard text.isLineBoundary(position), text.isWordEnd(position + anchor.text.count) else { return false }
        let before = text.agreement(before: position, with: anchor.before)
        let end = text.logicalLine(ofGlyph: position + anchor.text.count - 1).upperBound
        let after = text.agreement(after: end, with: anchor.after)
        return anchor.isIdentifiedGrown(before: before, after: after)
    }

    /// The copy of the text that is the line of `anchor`, nil when no copy or
    /// more than one can be it.
    private func choose(for anchor: LineAnchor, in text: LineText,
                        buffer: Buffer) -> (position: Int, isGrown: Bool)? {
        var copies: [Int] = []
        let oldEnd = anchor.screenAtLoss?.endOfRowsAbove(in: buffer) ?? 0
        for copy in Self.copies(of: [anchor], in: text, from: 0, isWhole: false)[0] {
            let first = text.row(ofGlyph: copy)
            let last = text.row(ofGlyph: copy + anchor.text.count - 1)
            if last < oldEnd || (first...last).allSatisfy({
                anchor.screenAtLoss?.holds(buffer.lines[$0]) == true
            }) {
                // The copy was there when the line was. It is another line.
                if text.isBoundary(copy + anchor.text.count) { anchor.repeats = true }
            } else {
                copies.append(copy)
            }
        }
        if !anchor.isOpen, copies.filter({ text.isBoundary($0 + anchor.text.count) }).count > 1 {
            anchor.repeats = true
        }
        let candidates = copies.filter { isCandidate(anchor, at: $0, in: text) }
        if !candidates.isEmpty {
            return candidates.count == 1 ? (candidates[0], anchor.isOpen) : nil
        }
        let grown = copies.filter { isGrownCandidate(anchor, at: $0, in: text) }
        return grown.count == 1 ? (grown[0], true) : nil
    }

    private func find(_ anchor: LineAnchor, at position: Int, isGrown: Bool, of text: LineText, in buffer: Buffer) {
        let end = position + anchor.text.count
        if isGrown && !text.isLineBoundary(end) {
            let rest = end..<text.logicalLine(ofGlyph: end - 1).upperBound
            anchor.text.append(contentsOf: text.glyphs[rest])
            anchor.isCounted = false
        }
        let line = text.logicalLine(ofGlyph: position)
        // The first row of the logical line, which can be blank.
        var row = text.row(ofGlyph: line.lowerBound)
        while row > 0 && buffer.lines[row].isWrapped { row -= 1 }
        anchor.line = buffer.lines[row]
        anchor.recycleGeneration = anchor.line.recycleGeneration
        anchor.start = position - line.lowerBound
        anchor.row = row
        anchor.loss = nil
        anchor.screenAtLoss = nil
        hasChanges = true
        place(anchor, at: position, of: text, in: buffer)
    }

    // MARK: Copies

    /// Looks for other lines with the text of an anchor in the rows that came
    /// since the last count. After an erase it is too late to count them.
    private func countCopies(_ buffer: Buffer) {
        let live = anchors.filter { $0.loss == nil && !$0.hasTwin }
        guard !live.isEmpty, bufferRef === buffer.selfRef else { return }
        let start = live.allSatisfy(\.isCounted) ? counted.endOfRowsAbove(in: buffer) : 0
        let text = LineText(buffer, rows: (start - Self.neighborRows)..<buffer.lines.count)
        let unchangedEnd = screen.endOfRowsAbove(in: buffer)
        for (anchor, positions) in zip(live, Self.copies(of: live, in: text, from: text.firstGlyph(ofRow: start))) {
            anchor.isCounted = true
            for position in positions {
                let first = text.row(ofGlyph: position)
                if let row = locate(anchor, in: buffer), first >= row, first < row + anchor.rowCount { continue }
                // A copy in changed rows can be the line itself, at the place
                // where the program writes it again.
                guard first < unchangedEnd || screen.holds(buffer.lines[first]) else { continue }
                noteCopy(of: anchor, at: position, in: text)
            }
        }
        counted = screen
    }

    private func noteCopy(of anchor: LineAnchor, at position: Int, in text: LineText) {
        anchor.repeats = true
        let before = text.agreement(before: position, with: anchor.before)
        let after = text.agreement(after: position + anchor.text.count, with: anchor.after)
        if before.isComplete || anchor.before.isEmpty, after.isComplete || anchor.after.isEmpty {
            anchor.hasTwin = true
        }
    }

    /// The positions from `start` on where the text of each anchor is.
    ///
    /// - Parameter isWhole: False to find also text that goes on in the middle
    ///   of a word after the text of the anchor.
    private static func copies(of anchors: [LineAnchor], in text: LineText, from start: Int,
                               isWhole: Bool = true) -> [[Int]] {
        var found = [[Int]](repeating: [], count: anchors.count)
        // The anchors by the low bits of their first glyph.
        var buckets = [[Int]](repeating: [], count: 256)
        for (index, anchor) in anchors.enumerated() {
            buckets[Int(anchor.text[0].code & 0xFF)].append(index)
        }
        for position in max(start, 0)..<max(text.glyphs.count, start, 0) {
            let glyph = text.glyphs[position]
            let bucket = Int(glyph.code & 0xFF)
            guard !buckets[bucket].isEmpty, position == 0 || glyph.lead != .joined else { continue }
            for index in buckets[bucket] where text.matches(anchors[index].text, at: position) {
                if !isWhole || text.isBoundary(position + anchors[index].text.count) {
                    found[index].append(position)
                }
            }
        }
        return found
    }

    // MARK: Rows

    /// The rows on each side of a line that are read for its neighbors.
    private static let neighborRows = 24

    private static func surroundings(of anchor: LineAnchor, at row: Int) -> Range<Int> {
        (row - neighborRows)..<(row + anchor.rowCount + neighborRows)
    }

    private static func endOfLogicalLine(from row: Int, in buffer: Buffer) -> Int {
        var end = row + 1
        while end < buffer.lines.count && buffer.lines[end].isWrapped { end += 1 }
        return end
    }

    /// The row of a line object, nil when it is not in the buffer.
    fileprivate static func row(of line: BufferLine, near row: Int, in buffer: Buffer) -> Int? {
        let lines = buffer.lines
        let first = min(max(row, 0), lines.count)
        // Scrolling a full buffer moves lines to lower rows.
        var index = min(first, lines.count - 1)
        while index >= 0 {
            if lines[index] === line { return index }
            index -= 1
        }
        index = first + 1
        while index < lines.count {
            if lines[index] === line { return index }
            index += 1
        }
        return nil
    }

    private func locate(_ anchor: LineAnchor, in buffer: Buffer) -> Int? {
        guard anchor.line.recycleGeneration == anchor.recycleGeneration else { return nil }
        return Self.row(of: anchor.line, near: anchor.row, in: buffer)
    }

    private static func isBlank(_ anchor: LineAnchor, at row: Int, in text: LineText) -> Bool {
        text.firstGlyph(ofRow: row) == text.firstGlyph(ofRow: row + anchor.rowCount)
    }

    private func move(_ anchor: LineAnchor, toRow row: Int) {
        if anchor.row != row {
            anchor.row = row
            hasChanges = true
        }
    }

    /// Records the place of an anchor whose text is at `position`, and what is
    /// next to it.
    ///
    /// - Parameter keepsNeighbors: True after a resize. It can cut or remove
    ///   the rows next to the line, but the lines that the program wrote there
    ///   are still the ones before the resize.
    private func place(_ anchor: LineAnchor, at position: Int, of text: LineText, in buffer: Buffer,
                       keepsNeighbors: Bool = false) {
        let end = position + anchor.text.count
        let markRow = text.row(ofGlyph: position + anchor.mark)
        if markRow - anchor.row != anchor.markOffset {
            anchor.markOffset = markRow - anchor.row
            hasChanges = true
        }
        anchor.isFollowed = !text.isLineBoundary(end)
        anchor.rowCount = Self.endOfLogicalLine(from: text.row(ofGlyph: end - 1), in: buffer) - anchor.row

        if !keepsNeighbors {
            // A side that is blank now can be between an erase and the text
            // that follows it.
            let before = text.neighbors(before: position)
            if !before.isEmpty { anchor.before = before }
            let after = text.neighbors(after: end)
            if !after.isEmpty { anchor.after = after }
        }
        anchor.neighborRowsAbove = min(Self.neighborRows, anchor.row)
        anchor.neighborRowsBelow = Self.neighborRows
        anchor.isErased = false
        anchor.textSignature = textSignature(of: anchor, at: anchor.row, in: buffer).hash
        anchor.neighborSignature = neighborSignature(of: anchor, in: buffer)
        updateOpen(anchor, in: buffer)
    }

    private func updateOpen(_ anchor: LineAnchor, in buffer: Buffer) {
        let cursorRow = buffer.yBase + buffer.y
        anchor.isOpen = cursorRow >= anchor.row && cursorRow < anchor.row + anchor.rowCount
    }

    private static func combine(_ hash: UInt64, _ line: BufferLine) -> UInt64 {
        let identity = UInt64(UInt(bitPattern: ObjectIdentifier(line)))
        var hash = (hash ^ identity) &* 0x0000_0100_0000_01b3
        hash = (hash ^ line.recycleGeneration) &* 0x0000_0100_0000_01b3
        hash = (hash ^ line.contentGeneration) &* 0x0000_0100_0000_01b3
        return hash
    }

    /// A value that changes when a row of the text of an anchor does.
    private func textSignature(of anchor: LineAnchor, at row: Int, in buffer: Buffer) -> (hash: UInt64, end: Int) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let lines = buffer.lines
        var index = row
        while index < lines.count, index < row + anchor.rowCount || lines[index].isWrapped {
            hash = Self.combine(hash, lines[index])
            index += 1
        }
        return (hash, index)
    }

    private func neighborSignature(of anchor: LineAnchor, in buffer: Buffer) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let lines = buffer.lines
        for index in max(anchor.row - anchor.neighborRowsAbove, 0)..<anchor.row {
            hash = Self.combine(hash, lines[index])
        }
        let start = anchor.row + anchor.rowCount
        for index in start..<max(min(start + anchor.neighborRowsBelow, lines.count), start) {
            hash = Self.combine(hash, lines[index])
        }
        return hash
    }

    /// The text from a row to the end of the buffer, read when it is first
    /// necessary.
    private final class LazyText {
        private let buffer: Buffer
        let firstRow: Int
        private(set) lazy var text = LineText(buffer, rows: firstRow..<buffer.lines.count)

        init(_ buffer: Buffer, from row: Int) {
            self.buffer = buffer
            firstRow = min(max(row, 0), buffer.lines.count)
        }
    }
}
