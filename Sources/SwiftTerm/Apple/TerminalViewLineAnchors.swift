//
//  TerminalViewLineAnchors.swift
//
//  The line anchors of the terminal, for the host of a view.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation

extension TerminalView {
    /// Keeps an anchor on a line of the normal buffer, under the terminal's
    /// lock. It lets a host mark a line (a bookmark, a reply to a line) and
    /// find its row again after output, trimming, a resize, or a program that
    /// prints its output again.
    ///
    /// - Parameter row: A row of the normal buffer, counted from the first row
    ///   of the scrollback, as ``Terminal/getTopVisibleRow()`` counts them.
    /// - Returns: The anchor, or nil when the alternate screen shows, when
    ///   there is no such row, or when the line is blank. Keep it, and pass it
    ///   to ``removeLineAnchor(_:)`` when it is not necessary any more.
    public func addLineAnchor(atRow row: Int) -> LineAnchor? {
        withTerminal { $0.addLineAnchor(atRow: row) }
    }

    /// Stops keeping an anchor.
    public func removeLineAnchor(_ anchor: LineAnchor) {
        withTerminal { $0.removeLineAnchor(anchor) }
    }

    /// The row of the normal buffer that an anchor is on, counted from the
    /// first row of the scrollback, or nil when the anchor is lost.
    public func row(of anchor: LineAnchor) -> Int? {
        withTerminal { $0.row(of: anchor) }
    }

    /// Where the line of an anchor is, or why it is lost. See
    /// ``Terminal/state(of:)``.
    public func state(of anchor: LineAnchor) -> LineAnchor.State {
        withTerminal { $0.state(of: anchor) }
    }

    /// Scrolls the scrollback to show the line of an anchor.
    ///
    /// - Parameter fraction: Where to place the line on the screen: 0 is the
    ///   first row and 1 is the last one. A line near an end of the buffer can
    ///   only come as close to that place as the scrollback permits.
    /// - Returns: False when the anchor is lost, or when the alternate screen
    ///   shows. The view does not scroll then.
    @discardableResult
    public func scroll(to anchor: LineAnchor, placingAt fraction: Double) -> Bool {
        let target: Int? = withTerminal { terminal in
            guard !terminal.isDisplayBufferAlternate, let row = terminal.row(of: anchor) else {
                return nil
            }
            let place = min(max(fraction, 0), 1) * Double(terminal.rows - 1)
            return row - Int(place.rounded())
        }
        guard let target else { return false }
        scrollTo(row: target)
        return true
    }
}
#endif
#endif
