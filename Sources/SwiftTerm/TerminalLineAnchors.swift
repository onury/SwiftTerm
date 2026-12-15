//
//  TerminalLineAnchors.swift
//
//  The line anchors of a terminal: the API for hosts, and the calls that the
//  terminal makes when its normal buffer changes.
//

extension Terminal {
    // MARK: API

    /// Keeps an anchor on a line of the normal buffer.
    ///
    /// The anchor is for the logical line that the row belongs to, and for the
    /// place of the row in it: after a resize it gives the row that shows the
    /// text this row started with.
    ///
    /// The terminal keeps the anchor until ``removeLineAnchor(_:)``. Remove an
    /// anchor that is not necessary any more, also a lost one: the terminal
    /// continues to look for its line. The caller synchronizes via
    /// `terminalLock`.
    ///
    /// - Parameter row: A row of the normal buffer, counted from the first row
    ///   of the scrollback.
    /// - Returns: The anchor, or nil when the alternate screen shows, when
    ///   there is no such row, or when its logical line is blank. A blank line
    ///   has nothing to find it by.
    public func addLineAnchor(atRow row: Int) -> LineAnchor? {
        guard !isCurrentBufferAlternate else { return nil }
        let store = cold.lineAnchors ?? LineAnchorStore(normalBuffer)
        guard let anchor = store.add(atRow: row, in: normalBuffer) else { return nil }
        cold.lineAnchors = store
        return anchor
    }

    /// Stops keeping an anchor. The terminal then reports it as lost, with the
    /// reason ``LineAnchor/LossReason/reset``.
    public func removeLineAnchor(_ anchor: LineAnchor) {
        guard let store = cold.lineAnchors else { return }
        store.remove(anchor)
        if store.isEmpty {
            cold.lineAnchors = nil
        }
    }

    /// The row of the normal buffer that an anchor is on, counted from the
    /// first row of the scrollback, or nil when the anchor is lost.
    public func row(of anchor: LineAnchor) -> Int? {
        guard case .live(let row) = state(of: anchor) else { return nil }
        return row
    }

    /// Where the line of an anchor is.
    ///
    /// The row is a row of the normal buffer also while the alternate screen
    /// shows. While a program holds the display for a synchronized update, an
    /// anchor whose line the program is writing again can be lost for the
    /// moment.
    public func state(of anchor: LineAnchor) -> LineAnchor.State {
        guard let store = cold.lineAnchors, store.contains(anchor) else {
            return .lost(.reset)
        }
        guard !synchronizedOutputActive && !isParsing else {
            return store.unsettledState(of: anchor, in: normalBuffer)
        }
        store.settle(normalBuffer)
        return anchor.state
    }

    // MARK: Hooks

    /// Output is complete: the end of a parsed batch or of a synchronized
    /// update. The terminal calls this only when there are anchors.
    @inline(never)
    func settleLineAnchors() {
        guard !synchronizedOutputActive else { return }
        cold.lineAnchors?.settle(normalBuffer)
    }

    /// The active buffer is about to lose the text of some or all of its rows.
    @inline(never)
    func lineAnchorsWillErase(isWholeScreen: Bool) {
        guard !isCurrentBufferAlternate else { return }
        cold.lineAnchors?.willErase(normalBuffer, isWholeScreen: isWholeScreen)
    }

    /// The active buffer is about to lose the start of the cursor row.
    @inline(never)
    func lineAnchorsWillEraseCursorRow() {
        guard !isCurrentBufferAlternate else { return }
        cold.lineAnchors?.willErase(row: normalBuffer.yBase + normalBuffer.y, in: normalBuffer)
    }

    func lineAnchorsWillResize() -> [LineAnchor] {
        cold.lineAnchors?.willResize(normalBuffer) ?? []
    }

    func lineAnchorsDidResize(_ anchors: [LineAnchor]) {
        cold.lineAnchors?.didResize(normalBuffer, intact: anchors)
    }

    /// Returns true once after the state of an anchor may have changed.
    func takeLineAnchorChanges() -> Bool {
        cold.lineAnchors?.takeChanges() ?? false
    }
}
