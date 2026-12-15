//
//  LineText.swift
//
//  The drawn characters of a range of buffer rows as one stream, for comparing
//  text that can be broken into rows in different ways.
//

/// One drawn character and what stands between it and the character before it.
///
/// Blank cells are not glyphs: they are the `lead` of the glyph that follows
/// them. Two texts with the same glyphs are the same text whatever their rows
/// are, because a row break agrees with any lead.
struct LineGlyph: Equatable {
    enum Lead: UInt8 {
        /// The glyph touches the one before it.
        case joined = 0
        /// At least one blank cell comes before the glyph.
        case gap = 1
        /// The glyph starts a wrapped row, and the row before it ended in
        /// cells that were never written.
        case softBreak = 2
        /// The glyph is the first one of a logical line.
        case hardBreak = 3
    }

    private static let leadShift: UInt64 = 62
    private static let codeMask: UInt64 = (1 << 62) - 1
    /// Marks a code that is a hash of a grapheme cluster, not a scalar.
    private static let clusterBit: UInt64 = 1 << 61

    private let raw: UInt64

    init(code: UInt64, lead: Lead) {
        raw = (code & Self.codeMask) | UInt64(lead.rawValue) << Self.leadShift
    }

    @inline(__always)
    var code: UInt64 { raw & Self.codeMask }

    @inline(__always)
    var lead: Lead { Lead(rawValue: UInt8(truncatingIfNeeded: raw >> Self.leadShift))! }

    /// True for the punctuation, arrows, box drawing, blocks and other symbols
    /// that programs draw borders, rules and spinners with.
    var isDecoration: Bool {
        guard code & Self.clusterBit == 0 else { return false }
        switch code {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            return false
        case 0...0xBF, 0x2000...0x2BFF:
            return true
        default:
            return false
        }
    }

    /// The code for a cluster of scalars. The text is hashed, and not its
    /// identifier in the cell arena, because the arena can give an identifier
    /// to a different cluster later.
    static func clusterCode(_ scalars: [UInt32]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for scalar in scalars {
            hash = (hash ^ UInt64(scalar)) &* 0x0000_0100_0000_01b3
        }
        return (hash & (clusterBit - 1)) | clusterBit
    }

    /// Whether two leads can stand for the same text at two widths. A row
    /// break can replace a blank, and it can split a word.
    @inline(__always)
    static func agree(_ a: Lead, _ b: Lead) -> Bool {
        a == b || a.rawValue >= Lead.softBreak.rawValue || b.rawValue >= Lead.softBreak.rawValue
    }
}

/// The glyphs of consecutive buffer rows, with the row and the logical line of
/// each one.
struct LineText {
    private struct Line {
        var firstGlyph: Int
        /// The line has no letter or digit. Programs draw such lines to fit
        /// the width, so they do not identify the text next to them.
        var isDecoration: Bool
    }

    private(set) var firstRow: Int
    private(set) var glyphs: [LineGlyph] = []
    /// The index of the first glyph at or after the start of each row.
    private var rowStarts: [Int] = []
    /// The logical lines that have glyphs.
    private var lines: [Line] = []

    /// Reads `rows` of `buffer`. The range grows up to the start of the logical
    /// line that its first row belongs to.
    init(_ buffer: Buffer, rows: Range<Int>) {
        let limit = buffer.lines.count
        var start = min(max(rows.lowerBound, 0), limit)
        while start > 0 && start < limit && buffer.lines[start].isWrapped {
            start -= 1
        }
        firstRow = start
        let end = min(max(rows.upperBound, start), limit)
        rowStarts.reserveCapacity(end - start)

        var lead = LineGlyph.Lead.hardBreak
        for row in start..<end {
            let line = buffer.lines[row]
            if !line.isWrapped {
                lead = .hardBreak
            }
            rowStarts.append(glyphs.count)
            lead = append(line, lead: lead)
        }
    }

    /// Appends the glyphs of one row, and returns the lead of the first glyph
    /// of the next row if that row is wrapped.
    private mutating func append(_ line: BufferLine, lead firstLead: LineGlyph.Lead) -> LineGlyph.Lead {
        let written = line.writtenColumns
        var lead = firstLead
        if written.lowerBound > 0 && lead != .hardBreak {
            lead = .gap
        }
        var unwrittenEnd = written.upperBound < line.count
        var writtenBlank = false
        for column in written {
            let cell = line.packedView(at: column)
            let code = cell.code
            switch code {
            case 0:
                // The second half of a wide character is part of it.
                if cell.width == 0 { continue }
                unwrittenEnd = true
                if lead != .hardBreak { lead = .gap }
                continue
            case 0x20, 0xA0, 0x3000:
                writtenBlank = true
                if lead != .hardBreak { lead = .gap }
                continue
            default:
                break
            }
            let glyph = LineGlyph(
                code: cell.isSimpleRune
                    ? UInt64(UInt32(bitPattern: code)) : LineGlyph.clusterCode(cell.getScalarValues()),
                lead: lead)
            if lead == .hardBreak {
                lines.append(Line(firstGlyph: glyphs.count, isDecoration: true))
            }
            if lines[lines.count - 1].isDecoration && !glyph.isDecoration {
                lines[lines.count - 1].isDecoration = false
            }
            glyphs.append(glyph)
            lead = .joined
            writtenBlank = false
            unwrittenEnd = written.upperBound < line.count
        }
        if lead == .hardBreak { return .hardBreak }
        if writtenBlank { return .gap }
        return unwrittenEnd ? .softBreak : .joined
    }

    var rows: Range<Int> { firstRow..<(firstRow + rowStarts.count) }

    /// The index of the first glyph at or after the start of `row`.
    func firstGlyph(ofRow row: Int) -> Int {
        let index = row - firstRow
        if index < 0 { return 0 }
        return index < rowStarts.count ? rowStarts[index] : glyphs.count
    }

    /// The buffer row that shows a glyph.
    func row(ofGlyph glyph: Int) -> Int {
        // The last row that starts at or before the glyph.
        var low = 0
        var high = rowStarts.count
        while low < high {
            let middle = (low + high) / 2
            if rowStarts[middle] <= glyph {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return firstRow + max(low - 1, 0)
    }

    /// The index in `lines` of the logical line that holds a glyph.
    private func line(ofGlyph glyph: Int) -> Int {
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].firstGlyph <= glyph {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return max(low - 1, 0)
    }

    private func end(ofLine line: Int) -> Int {
        line + 1 < lines.count ? lines[line + 1].firstGlyph : glyphs.count
    }

    /// The glyphs of the logical line that holds a glyph.
    func logicalLine(ofGlyph glyph: Int) -> Range<Int> {
        let index = line(ofGlyph: glyph)
        return lines[index].firstGlyph..<end(ofLine: index)
    }

    /// Whether `text` starts at `position`. The lead of its first glyph is not
    /// compared: it belongs to what comes before the text.
    func matches(_ text: [LineGlyph], at position: Int) -> Bool {
        guard position >= 0, position + text.count <= glyphs.count else { return false }
        return glyphs.withUnsafeBufferPointer { glyphs in
            text.withUnsafeBufferPointer { text in
                for index in 0..<text.count {
                    let a = text[index]
                    let b = glyphs[position + index]
                    if a.code != b.code { return false }
                    if index > 0 && !LineGlyph.agree(a.lead, b.lead) { return false }
                }
                return true
            }
        }
    }

    /// Whether a word ends before `position`.
    func isBoundary(_ position: Int) -> Bool {
        position <= 0 || position >= glyphs.count || glyphs[position].lead != .joined
    }

    /// Whether a word, and not only a part of it, ends before `position`. After
    /// the word can come a comma, for example.
    func isWordEnd(_ position: Int) -> Bool {
        isBoundary(position) || glyphs[position].isDecoration
    }

    /// Whether a logical line ends before `position`.
    func isLineBoundary(_ position: Int) -> Bool {
        position <= 0 || position >= glyphs.count || glyphs[position].lead == .hardBreak
    }

    // MARK: Neighbors

    /// The text on one side of a line: the nearest logical lines that have
    /// letters or digits, in reading order.
    struct Neighbors: Equatable {
        var glyphs: [LineGlyph] = []
        /// The number of glyphs of the line next to the text.
        var nearestCount = 0
        /// True when there was as much text as an anchor keeps. Less text, at an
        /// end of the buffer, is more easily the same next to another line.
        var isFull = false

        var isEmpty: Bool { glyphs.isEmpty }
    }

    /// Neighbors are read until there are this many lines, with this many
    /// glyphs in them: a few short lines are easily the same in two places.
    static let neighborLines = 4
    static let neighborGlyphs = 80
    /// A long line is cut here.
    static let maximumNeighborGlyphs = 320

    private static func isFull(lines: Int, glyphs: Int) -> Bool {
        (lines >= neighborLines && glyphs >= neighborGlyphs) || glyphs >= maximumNeighborGlyphs
    }

    func neighbors(before position: Int) -> Neighbors {
        var found: [LineGlyph] = []
        var nearest = 0
        var lineCount = 0
        var end = position
        while end > 0 && !Self.isFull(lines: lineCount, glyphs: found.count) {
            let index = line(ofGlyph: end - 1)
            let start = lines[index].firstGlyph
            if !lines[index].isDecoration {
                let first = max(start, end - (Self.maximumNeighborGlyphs - found.count))
                found.append(contentsOf: glyphs[first..<end].reversed())
                lineCount += 1
                if nearest == 0 { nearest = found.count }
            }
            end = start
        }
        found.reverse()
        return Neighbors(glyphs: found, nearestCount: nearest,
                         isFull: Self.isFull(lines: lineCount, glyphs: found.count))
    }

    func neighbors(after position: Int) -> Neighbors {
        var found: [LineGlyph] = []
        var nearest = 0
        var lineCount = 0
        var start = position
        while start < glyphs.count && !Self.isFull(lines: lineCount, glyphs: found.count) {
            let index = line(ofGlyph: start)
            let end = end(ofLine: index)
            if !lines[index].isDecoration {
                let last = min(end, start + (Self.maximumNeighborGlyphs - found.count))
                found.append(contentsOf: glyphs[start..<last])
                lineCount += 1
                if nearest == 0 { nearest = found.count }
            }
            start = end
        }
        return Neighbors(glyphs: found, nearestCount: nearest,
                         isFull: Self.isFull(lines: lineCount, glyphs: found.count))
    }

    /// How far the text on one side of a position agrees with kept neighbors.
    struct Agreement {
        /// All the kept neighbors are there.
        var isComplete = false
        /// All the kept neighbors are there, and they are not only a few.
        var isFull = false
        /// There are fewer kept neighbors because the text was near the start of
        /// the buffer, and it is at the same distance from the start here.
        var isAtSameEnd = false
        /// The kept neighbor next to the text is there.
        var hasNearest = false
        /// Nothing there differs from the kept neighbors. The rows may end
        /// before the neighbors do.
        var isConsistent = true
        /// The number of glyphs that are the same, from the text on.
        var count = 0
    }

    func agreement(before position: Int, with kept: Neighbors) -> Agreement {
        var result = Agreement()
        guard !kept.isEmpty else {
            result.isAtSameEnd = skipDecoration(backFrom: position - 1) < 0
            return result
        }
        var index = position - 1
        var compared = 0
        while compared < kept.glyphs.count {
            index = skipDecoration(backFrom: index)
            guard index >= 0 else { return result }
            let a = kept.glyphs[kept.glyphs.count - 1 - compared]
            let b = glyphs[index]
            compared += 1
            let isEdge = compared == kept.nearestCount || compared == kept.glyphs.count
            guard a.code == b.code, LineGlyph.agree(a.lead, b.lead),
                  !(isEdge && a.lead != .joined && b.lead == .joined) else {
                result.isConsistent = false
                return result
            }
            if compared == kept.nearestCount { result.hasNearest = true }
            result.count = compared
            index -= 1
        }
        result.isComplete = true
        result.isFull = kept.isFull
        result.isAtSameEnd = !kept.isFull && skipDecoration(backFrom: index) < 0
        return result
    }

    func agreement(after position: Int, with kept: Neighbors) -> Agreement {
        var result = Agreement()
        guard !kept.isEmpty else { return result }
        var index = position
        for compared in 0..<kept.glyphs.count {
            index = skipDecoration(forwardFrom: index)
            guard index < glyphs.count else { return result }
            let a = kept.glyphs[compared]
            let b = glyphs[index]
            // The nearest kept line ended, so a word must end here too.
            let isCut = compared == kept.nearestCount && b.lead == .joined
            guard a.code == b.code, LineGlyph.agree(a.lead, b.lead), !isCut else {
                if isCut { result.hasNearest = false }
                result.isConsistent = false
                return result
            }
            if compared == kept.nearestCount - 1 { result.hasNearest = true }
            result.count = compared + 1
            index += 1
        }
        if kept.glyphs.count < Self.maximumNeighborGlyphs && !isBoundary(index) {
            if kept.nearestCount == kept.glyphs.count { result.hasNearest = false }
            result.isConsistent = false
            return result
        }
        result.isComplete = true
        result.isFull = kept.isFull
        return result
    }

    private func skipDecoration(backFrom index: Int) -> Int {
        var index = index
        // Only the last glyph of a line can need a check of its line.
        while index >= 0, index == glyphs.count - 1 || glyphs[index + 1].lead == .hardBreak {
            let line = line(ofGlyph: index)
            guard lines[line].isDecoration else { break }
            index = lines[line].firstGlyph - 1
        }
        return index
    }

    private func skipDecoration(forwardFrom index: Int) -> Int {
        var index = index
        while index < glyphs.count, glyphs[index].lead == .hardBreak {
            let line = line(ofGlyph: index)
            guard lines[line].isDecoration else { break }
            index = end(ofLine: line)
        }
        return index
    }
}
