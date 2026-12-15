//
//  ScreenRow.swift
//  SwiftTerm
//
//  One row of a completed frame, in the form ScreenLineFollower compares.
//

#if !SWIFTTERM_EMBEDDED

/// The text of one screen row, held by column so that two rows can be compared
/// whole, by their start, or cell by cell.
///
/// Blanks are equal however they came to be: a cell never written, a space and
/// a no-break space all read as a blank, and the blanks at the end of a row
/// are dropped.
public struct ScreenRow: Sendable, Equatable {
    /// A cell that shows nothing.
    static let blank: UInt32 = 0
    /// The second half of a wide character.
    static let wideTail: UInt32 = 1
    /// Set in the value of a cell that holds more than one scalar.
    private static let clusterBit: UInt32 = 0x8000_0000

    /// One value for each column up to the last one that shows something: a
    /// Unicode scalar, or a value that stands for a cluster in `clusters`.
    let cells: [UInt32]
    /// The same for equal rows, and 0 for a blank one.
    let key: UInt64
    /// How many cells show something.
    let ink: Int
    /// The text of the cells that hold more than one scalar, by their value.
    private let clusters: [UInt32: String]?

    /// A row from its text, each character as wide as the terminal draws it.
    public init(_ text: String) {
        var cells: [UInt32] = []
        cells.reserveCapacity(text.utf8.count)
        var clusters: [UInt32: String]?
        for character in text {
            let scalars = character.unicodeScalars
            let first = scalars.first!.value
            if scalars.count == 1 {
                cells.append(Self.cell(forScalar: first))
                if first < 0x80 { continue }
            } else {
                let value = Self.cell(forCluster: scalars.map(\.value))
                cells.append(value)
                clusters = clusters ?? [:]
                clusters![value] = String(character)
            }
            if UnicodeUtil.columnWidth(of: character, regionalIndicatorWidth: .wide) == 2 {
                cells.append(Self.wideTail)
            }
        }
        self.init(cells: cells, clusters: clusters)
    }

    /// A row from its cells, as ``cell(forScalar:)`` and
    /// ``cell(forCluster:)`` make them.
    init(cells: [UInt32], clusters: [UInt32: String]? = nil) {
        var end = cells.count
        while end > 0 && cells[end - 1] == Self.blank { end -= 1 }
        self.cells = end == cells.count ? cells : Array(cells[..<end])
        var key: UInt64 = 0xcbf2_9ce4_8422_2325
        var ink = 0
        self.cells.withUnsafeBufferPointer { cells in
            for cell in cells {
                key = (key ^ UInt64(cell)) &* 0x9e37_79b9_7f4a_7c15
                key ^= key >> 29
                if cell != Self.blank { ink += 1 }
            }
        }
        self.key = ink == 0 ? 0 : (key == 0 ? 1 : key)
        self.ink = ink
        self.clusters = clusters
    }

    static func cell(forScalar scalar: UInt32) -> UInt32 {
        scalar <= 0x20 || scalar == 0xa0 ? blank : scalar
    }

    static func cell(forCluster scalars: [UInt32]) -> UInt32 {
        var value: UInt32 = 0x811c_9dc5
        for scalar in scalars { value = (value ^ scalar) &* 0x0100_0193 }
        return value | clusterBit
    }

    public static func == (a: ScreenRow, b: ScreenRow) -> Bool { a.key == b.key }

    var isBlank: Bool { key == 0 }

    /// The text of the row, without the blanks at its end.
    public var text: String {
        var text = ""
        for cell in cells where cell != Self.wideTail {
            if cell == Self.blank {
                text.append(" ")
            } else if let cluster = clusters?[cell] {
                text.append(cluster)
            } else if let scalar = Unicode.Scalar(cell) {
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    /// Whether this row is `earlier` written further: the same cells, then more.
    func isGrown(from earlier: ScreenRow) -> Bool {
        guard earlier.ink > 0, cells.count > earlier.cells.count else { return false }
        return cells.withUnsafeBufferPointer { longer in
            earlier.cells.withUnsafeBufferPointer { shorter in
                for column in 0..<shorter.count where longer[column] != shorter[column] { return false }
                return true
            }
        }
    }

    /// Whether the two rows begin the same and share at least half of what the
    /// one with less shows, in the same columns.
    func isLike(_ other: ScreenRow) -> Bool { difference(from: other) != nil }

    /// Whether this row may be `other` with something drawn over it, or the
    /// other way around: they are alike, and differ over one stretch of columns
    /// that has next to nothing in common. Rows that differ in a digit or two
    /// are two lines, and nothing is drawn over them.
    func isDrawnOver(_ other: ScreenRow) -> Bool {
        difference(from: other).map { $0.columns.count > 3 && $0.same * 5 <= $0.columns.count } ?? false
    }

    /// Whether this row may be `other` with something drawn over it and none of
    /// `rivals`: what is left of it tells them apart.
    func isDrawnOver(_ other: ScreenRow, notOver rivals: some Sequence<ScreenRow>) -> Bool {
        guard isDrawnOver(other), let columns = difference(from: other)?.columns else { return false }
        return !rivals.contains { $0.reads(as: self, outside: columns) }
    }

    /// Whether two rows are the same but for some columns.
    private func reads(as other: ScreenRow, outside columns: Range<Int>) -> Bool {
        for column in 0..<max(cells.count, other.cells.count) where !columns.contains(column) {
            let mine = column < cells.count ? cells[column] : Self.blank
            let others = column < other.cells.count ? other.cells[column] : Self.blank
            if mine != others { return false }
        }
        return true
    }

    /// The columns from the first to the last where two rows that are alike
    /// differ, and how many cells in between show the same.
    private func difference(from other: ScreenRow) -> (columns: Range<Int>, same: Int)? {
        let least = min(ink, other.ink)
        guard least > 2, begins(like: other) else { return nil }
        return cells.withUnsafeBufferPointer { a in
            other.cells.withUnsafeBufferPointer { b in
                var same = 0, sameBefore = 0, sameWithin = 0, first = -1, last = -1
                for column in 0..<max(a.count, b.count) {
                    let mine = column < a.count ? a[column] : Self.blank
                    let others = column < b.count ? b[column] : Self.blank
                    if mine != others {
                        if first < 0 {
                            first = column
                            sameBefore = same
                        }
                        last = column
                        sameWithin = same - sameBefore
                    } else if mine != Self.blank {
                        same += 1
                    }
                }
                guard same * 2 >= least else { return nil }
                return first < 0 ? (0..<0, 0) : (first..<(last + 1), sameWithin)
            }
        }
    }

    /// Whether the first few cells that show something are the same.
    func begins(like other: ScreenRow) -> Bool {
        var left = 4
        for column in 0..<min(cells.count, other.cells.count) {
            if cells[column] != other.cells[column] { return false }
            if cells[column] != Self.blank { left -= 1 }
            if left == 0 { return true }
        }
        return left < 4 && min(ink, other.ink) == 4 - left
    }
}

#endif // !SWIFTTERM_EMBEDDED
