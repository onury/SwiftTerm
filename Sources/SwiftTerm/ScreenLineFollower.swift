//
//  ScreenLineFollower.swift
//  SwiftTerm
//
//  Follows lines of text on a screen that a program redraws in place.
//

#if !SWIFTTERM_EMBEDDED

/// Keeps track of lines on a screen that a program redraws in place.
///
/// A program on the alternate screen scrolls its own text by drawing other
/// rows, and the terminal hears nothing of it: there is no scrollback, and no
/// line object that moves. What the terminal does have is the text of every
/// completed frame. Handed those frames one after the other, the follower says
/// on which row a kept line stands now.
///
/// **Rows are compared, never classified.** Two frames are lined up by the
/// rows they have in common, and each kept line goes where the rows around it
/// went: a row that a program pins stands still, and a row of its text takes
/// the scroll, in the same frame and by the same rule. No row is left out, and
/// no size, position or wording is assumed.
///
/// **A missing answer is the only wrong one allowed.** Where the evidence does
/// not name one row (a line that repeats, with the same lines around it, after
/// a jump) the line is not shown. It is found again by its own text and the
/// lines around it.
///
/// **Numbers are for distance.** Rows that scroll are numbered as they are
/// seen, so the follower can say how far away a line is and which way. Frames
/// with nothing in common start another run of numbers, an *island*. Two
/// islands are joined when a frame fits both. A number is never a reason to
/// refuse a row that shows the line among its own neighbors.
///
/// The follower is a value with no clock, no view and no terminal. Use
/// ``observe(_:columns:)`` for each completed frame.
public struct ScreenLineFollower: Sendable {
    /// Names a kept line.
    public struct ID: Hashable, Sendable {
        let value: UInt64
    }

    /// A way through the program's text.
    public enum Direction: Sendable, Equatable {
        /// Toward earlier text.
        case up
        /// Toward later text.
        case down
    }

    /// Where a kept line is, seen from the current frame.
    public enum Whereabouts: Sendable, Equatable {
        /// On this row of the screen, counted from 0 at the top.
        case shown(row: Int)
        /// Out of view by this many lines: negative above, positive below.
        /// `numbered` says that every line on the way there has been seen.
        case away(lines: Int, numbered: Bool)
        /// Out of view by some lines, reckoned from numbers at another width,
        /// where the text takes another number of rows.
        case about(lines: Int)
        /// Out of view in this direction, the distance not known.
        case toward(Direction)
        /// Not shown, and nothing says where it is.
        case unknown
    }

    /// How a row took part in the last scroll it was seen in.
    private enum Motion: UInt8, Sendable {
        case unknown, scrolls, stands
        /// It stood while the frame jumped, which two lines that read the same
        /// may do by chance.
        case stood

        /// Whether the row counts as one beside the text for now.
        var isApart: Bool { self == .stands || self == .stood }
    }

    /// A line's number in an island.
    private struct Place: Sendable, Equatable {
        var island: Int
        var line: Int
    }

    /// Lines numbered together, at one width.
    private struct Island: Sendable {
        let columns: Int
        var lines: [Int: UInt64] = [:]
        /// The text a line had before something was drawn over it, or while.
        var others: [Int: UInt64] = [:]
        var low = Int.max
        var high = Int.min

        /// Whether a line reads like this, or nil where no line is known.
        func reads(_ key: UInt64, at line: Int) -> Bool? {
            guard let known = lines[line] else { return nil }
            return known == key || !others.isEmpty && others[line] == key
        }
    }

    /// The rows around a line when it was last shown.
    private struct Surroundings: Sendable {
        var rows: [ScreenRow]
        var motion: [Motion]
        var at: Int
        /// The rows came from the host: the nearest lines with text, without
        /// the blank rows between them.
        var given = false
    }

    /// A line as it was at one width.
    private struct Seen: Sendable {
        var place: Place
        var columns: Int
        var text: ScreenRow
        var start: Int
    }

    private struct Kept: Sendable {
        var row: Int?
        /// The texts the line was seen with, with how often: still being
        /// written, or with something drawn over it.
        var texts: [(row: ScreenRow, seen: Int)]
        /// How many visible characters of its row come before the line. Only a
        /// new width puts other text in front of a line.
        var start = 0
        var columns: Int?
        var place: Place?
        /// Where it was at other widths, and how it read there.
        var others: [Seen] = []
        var stood = false
        /// In how many frames that moved it was seen to stand.
        var standings = 0
        /// How many frames ago it was last shown, while none of them jumped.
        var missed: Int? = nil
        /// How often the frames had jumped when it was last shown.
        var jumps = 0
        var surroundings: Surroundings?
        /// The rows around it when it last scrolled, while it stands: a program
        /// may pin a line that scrolled away, and the line itself comes back.
        var scrolledAmong: Surroundings?
        var hasScrolled = false
        /// It was only seen on the first row or the last, where it may be a copy
        /// the program pins: the rows beside it are not the lines beside it.
        var isOnEdge = false
        var isPinnedOnTop = false
        var direction: Direction?

        /// The text it was mostly seen with, the last of several.
        var usualText: ScreenRow {
            var text = texts[0]
            for other in texts where other.seen >= text.seen { text = other }
            return text.row
        }
    }

    private var kept: [ID: Kept] = [:]
    private var nextID: UInt64 = 0

    // The last frame.
    private var rows: [ScreenRow] = []
    private var columns = 0
    private var motion: [Motion] = []
    private var unique: [UInt64: Int] = [:]

    // Where it stands: its island, and the number of its first row.
    private var island = 0
    private var top = 0
    private var islands: [Int: Island] = [:]
    private var nextIsland = 0
    /// Islands that took the numbers of another, and how far theirs moved.
    private var joined: [Int: Place] = [:]
    private var lineCount = 0
    /// The place of each text, and the further ones of a text with several.
    private var places: [UInt64: Place] = [:]
    private var morePlaces: [UInt64: [Place]] = [:]
    /// Texts that stood on one screen more than once.
    private var repeaters: Set<UInt64> = []
    /// Islands known to lie one above the other.
    private var order: [(upper: Place, lower: Place)] = []
    /// About where the first line of each island lies in the whole text, and
    /// about where the frame stands in it: how far it went, and for a jump that
    /// nothing measured a screen at the least. Good for the way to a line where
    /// the order of the islands does not tell.
    private var origins: [Int: Int] = [:]
    private var reckoned = 0
    /// Places of two islands that show the same text at different widths, and
    /// how many lines of the second one line of the first takes.
    private struct Link: Sendable {
        var first: ClosedRange<Int>
        var firstIsland: Int
        var second: ClosedRange<Int>
        var secondIsland: Int
        var ratio: Double
    }
    private var links: [Link] = []
    /// The frame before and how far its rows went, while the numbers run on.
    private var carried: (rows: [ScreenRow], shift: Int)?
    /// What was known before the last new width, for as long as the program may
    /// still be drawing its text for it.
    private struct Reflow: Sendable {
        var rows: [ScreenRow]
        var motion: [Motion]
        var top: Place
        var kept: [ID: Kept]
        var frames = 0
        /// Whether the program drew its text anew since. What the terminal cut
        /// or widened before that is not it.
        var isRedrawn = false
        var isLinked = false
    }
    private var reflow: Reflow?
    /// How often a frame was placed by what it shows and not by how it moved.
    private var jumps = 0
    private var expected: Direction?
    private var asked = 0
    /// The way last asked for: one scroll can land in several jumps.
    private var lastAsked: Direction?
    private var unasked: Direction?

    /// How far the frames have moved through the program's text since the
    /// follower began: up by one when later text came into view by one line.
    public private(set) var travel = 0
    /// How often a frame had nothing to tell how far it moved.
    public private(set) var breaks = 0

    /// How far from a line its neighbors are compared.
    static let reach = 12
    /// The neighbors that must agree for a line to be found again.
    static let firm = 6
    /// The most lines that are numbered at once.
    static let lineLimit = 20_000

    public init() {}

    // MARK: Keeping

    /// Keeps the line on a row of the last frame, or nothing for a row that is
    /// blank or not there.
    public mutating func keep(row: Int) -> ID? {
        guard rows.indices.contains(row), !rows[row].isBlank else { return nil }
        var line = Kept(row: row, texts: [(rows[row], 1)], columns: columns)
        settle(&line, at: row)
        line.isOnEdge = isEdge(row) && motion[row] != .scrolls
        return add(line)
    }

    /// Keeps a line by its text and the lines around it, for a host that
    /// begins to watch a program in which it kept the line before. The line is
    /// not shown until it is seen among those neighbors.
    ///
    /// - Parameters:
    ///   - above: The lines with text above it, the nearest last.
    ///   - below: The lines with text below it, the nearest first.
    ///   - direction: The way the line lies from the current frame, if known.
    public mutating func keep(text: String, above: [String] = [], below: [String] = [],
                              direction: Direction? = nil) -> ID? {
        let row = ScreenRow(text)
        guard !row.isBlank else { return nil }
        let before = above.map { ScreenRow($0) }.filter { !$0.isBlank }
        let after = below.map { ScreenRow($0) }.filter { !$0.isBlank }
        var line = Kept(row: nil, texts: [(row, 1)], columns: nil)
        line.surroundings = Surroundings(
            rows: before + [row] + after,
            motion: Array(repeating: .unknown, count: before.count + 1 + after.count),
            at: before.count, given: true)
        line.direction = direction
        if !rows.isEmpty {
            orient(&line)
            var stream: InkStream?
            if let row = locate(line, stream: &stream) { show(&line, at: row) }
        }
        return add(line)
    }

    public mutating func remove(_ id: ID) {
        kept[id] = nil
    }

    /// Forgets every line and every frame, for a screen that begins anew.
    public mutating func reset() {
        let nextID = nextID
        self = ScreenLineFollower()
        self.nextID = nextID
    }

    private mutating func add(_ line: Kept) -> ID {
        nextID += 1
        let id = ID(value: nextID)
        kept[id] = line
        return id
    }

    // MARK: Asking

    /// Whether a line is kept still.
    public func keeps(_ id: ID) -> Bool { kept[id] != nil }

    /// Whether any line is kept.
    public var isKeeping: Bool { !kept.isEmpty }

    /// The row that shows a kept line now, or nil while none is known to.
    public func row(of id: ID) -> Int? { kept[id]?.row }

    /// The text of a kept line as it was mostly seen, and up to `count` lines
    /// with text on each side of it, to keep it again with
    /// ``keep(text:above:below:direction:)``.
    public func text(of id: ID, neighbors count: Int = 4) -> (text: String, above: [String], below: [String])? {
        guard let line = kept[id] else { return nil }
        let text = line.usualText
        let around: Surroundings
        if let row = line.row {
            around = Surroundings(rows: rows, motion: motion, at: row)
        } else if let surroundings = line.surroundings {
            around = surroundings
        } else {
            return (text.text, [], [])
        }
        func neighbors(_ indices: some Sequence<Int>) -> [String] {
            var found: [String] = []
            for index in indices where !around.rows[index].isBlank {
                if around.motion[index].isApart && !line.stood { continue }
                found.append(around.rows[index].text)
                if found.count == count { break }
            }
            return found
        }
        return (text.text,
                neighbors((0..<around.at).reversed()).reversed(),
                neighbors((around.at + 1)..<max(around.at + 1, around.rows.count)))
    }

    /// Where a kept line is, seen from the last frame.
    public func whereabouts(of id: ID) -> Whereabouts {
        guard let line = kept[id] else { return .unknown }
        if let row = line.row { return .shown(row: row) }
        guard let last = line.place, let visible = numberedRows else {
            // Only seen pinned on top: the line it is a copy of came before.
            return line.isPinnedOnTop ? .toward(.up) : .unknown
        }
        // Its number would be that of the row it was pinned on.
        if line.isPinnedOnTop, last.island != island || last.line <= top + visible.upperBound { return .toward(.up) }
        // At a width it was seen at before, the line has its number of then.
        let place = last.island == island ? last : line.others.first { $0.place.island == island }?.place ?? last
        if place.island == island {
            let first = top + visible.lowerBound
            let last = top + visible.upperBound
            let lines = place.line < first ? place.line - first : max(0, place.line - last)
            guard let known = islands[island] else { return .unknown }
            // It ought to be in view. The program put lines in or took some
            // away, and it is close by.
            if lines == 0 { return .about(lines: 2 * place.line < first + last ? -1 : 1) }
            return .away(lines: lines, numbered: known.low <= place.line && place.line <= known.high)
        }
        if let here = reckon(place, in: island) {
            let first = top + visible.lowerBound, last = top + visible.upperBound
            // Close to the screen nothing but the way is sure.
            if here < first { return .about(lines: min(-1, here - first)) }
            if here > last { return .about(lines: max(1, here - last)) }
            return here - first < last - here ? .about(lines: -1) : .about(lines: 1)
        }
        return direction(to: place).map { .toward($0) } ?? .unknown
    }

    /// How many rows of the last frame are not known to stand still.
    public var scrollingRows: Int {
        numberedRows.map { $0.count } ?? rows.count
    }

    private var numberedRows: ClosedRange<Int>? {
        guard let first = motion.firstIndex(where: { !$0.isApart }),
              let last = motion.lastIndex(where: { !$0.isApart }) else { return nil }
        return first...last
    }

    /// A frame's place in the program's text, to measure from later.
    public struct Position: Sendable, Equatable {
        fileprivate var island: Int
        fileprivate var line: Int
    }

    /// Where the last frame stands.
    public var position: Position { Position(island: island, line: top) }

    /// How many lines later the last frame stands than an earlier one did, or
    /// nil while nothing says: not before one screen led to the other, or one of
    /// them was known from before.
    public func lines(since position: Position) -> Int? {
        var place = Place(island: position.island, line: position.line)
        while let join = joined[place.island] {
            place = Place(island: join.island, line: place.line + join.line)
        }
        return place.island == island ? top - place.line : nil
    }

    // MARK: Observing

    /// Says which way the program was asked to scroll, so that a frame with
    /// nothing in common with the last one is known to lie that way. It holds
    /// until the next frame that moves.
    ///
    /// - Parameter lines: About how many lines that asks for, which says how far
    ///   a jump went that nothing else tells. Several calls add up.
    public mutating func expect(_ direction: Direction?, lines: Int = 0) {
        asked = direction == nil ? 0 : (direction == expected ? asked : 0) + lines
        expected = direction
        lastAsked = direction
    }

    /// Takes the next completed frame, its rows from the top, and returns
    /// whether the row of any kept line changed.
    ///
    /// - Parameter unasked: The way to take a jump for that nothing else tells
    ///   the way of.
    @discardableResult
    public mutating func observe(_ next: [ScreenRow], columns width: Int, unasked: Direction? = nil) -> Bool {
        guard !next.isEmpty else { return false }
        self.unasked = unasked
        if width == columns, next == rows { return false }
        let shown = kept.mapValues(\.row)
        let index = Self.index(next)
        var stream: InkStream?
        for (key, row) in index where row < 0 {
            // A program may pin a copy of a line at the edge of the screen. That
            // does not make it one that repeats in the text.
            let places = next.indices.filter { next[$0].key == key }
            if places.count > 2 || !places.contains(0) && !places.contains(next.count - 1) { repeaters.insert(key) }
        }
        if rows.isEmpty {
            columns = width
            begin(next, index, motion: Array(repeating: .unknown, count: next.count))
            for (id, var line) in kept {
                orient(&line)
                kept[id] = line
            }
            locateLost(&stream)
        } else if width != columns {
            rewrap(next, index, columns: width)
            linkWidths(&stream)
            locateLost(&stream)
        } else {
            follow(next, index, &stream)
        }
        // Only now, so that lines were looked for among what was known before.
        record()
        prune()
        if let origin = origins[island] { reckoned = origin + top } else { origins[island] = reckoned - top }
        return shown.contains { kept[$0.key]?.row != $0.value }
    }

    /// Where each text stands that is on the screen once, and -1 for one that
    /// repeats.
    private static func index(_ rows: [ScreenRow]) -> [UInt64: Int] {
        var index: [UInt64: Int] = [:]
        index.reserveCapacity(rows.count)
        for (row, text) in rows.enumerated() where !text.isBlank {
            if index.updateValue(row, forKey: text.key) != nil { index[text.key] = -1 }
        }
        return index
    }

    /// Takes a frame that has nothing to do with the one before.
    private mutating func begin(_ next: [ScreenRow], _ index: [UInt64: Int], motion seed: [Motion]) {
        rows = next
        unique = index
        motion = seed
        if let place = bestPlace() {
            island = place.island
            top = place.line
            for row in rows.indices where motion[row] == .unknown && !rows[row].isBlank
                && islands[island]?.lines[top + row] == rows[row].key {
                motion[row] = .scrolls
            }
        } else {
            island = newIsland()
            top = 0
        }
    }

    private mutating func newIsland() -> Int {
        nextIsland += 1
        islands[nextIsland] = Island(columns: columns)
        return nextIsland
    }

    // MARK: Two frames

    /// Rows that went the same way from one frame to the next.
    private struct Group {
        var shift: Int
        /// The first and last row of the earlier frame it was seen on.
        var first: Int
        var last: Int
        /// How many texts, each on both screens once, went this way.
        var count = 0
        /// How many rows with text went along in all.
        var rows = 0
        /// How many of the texts were not known to stand still, and to scroll.
        var moving = 0
        var scrolling = 0
        /// How many rows right beside it ought to have come along and did not.
        var strays = 0
        var touchesTop = false
        var touchesBottom = false
        /// Whether it went the way the program was asked to scroll.
        var isExpected = false
        /// How many rows with text did not stand still, whichever way they went.
        var free = 0

        /// Whether the group says where its rows went, and is not a line or two
        /// that repeat by chance on another part of the text.
        var isSolid: Bool {
            if touchesTop || touchesBottom { return count > 0 }
            // Where it went the way it was asked to, less will do.
            return count > 1 && strays * 3 <= rows && rows * (isExpected ? 3 : 2) >= free
        }
    }

    /// How the rows of one frame went to the next.
    private struct Alignment {
        var groups: [Group] = []
        /// The group of each earlier row that is on both screens once.
        var anchor: [Int]
        /// The group above, and the one below, that an earlier row goes with
        /// because every row in between goes with it too.
        var above: [Int]
        var below: [Int]
        /// How many texts went one other way that does not fit these groups.
        var crossing = 0
        var heightChange: Int

        func stands(_ group: Group) -> Bool {
            group.shift == 0 && (group.touchesTop || heightChange == 0)
                || group.shift == heightChange && group.touchesBottom
        }
    }

    private func align(to next: [ScreenRow], _ index: [UInt64: Int]) -> Alignment {
        let count = rows.count
        // The texts on both screens once, in the order they kept.
        var pairs: [(from: Int, to: Int)] = []
        for row in 0..<count where !rows[row].isBlank {
            let key = rows[row].key
            if unique[key] == row, let to = index[key], to >= 0 { pairs.append((row, to)) }
        }
        let all = pairs
        pairs = Self.inOrder(pairs)
        var crossing = 0
        if pairs.count < all.count {
            let kept = Set(pairs.map(\.from))
            var shifts: [Int: Int] = [:]
            for pair in all where !kept.contains(pair.from) { shifts[pair.to - pair.from, default: 0] += 1 }
            crossing = shifts.values.max() ?? 0
        }

        // Rows that match by chance, among others that ought to have come along
        // and did not, say nothing, and hide from their neighbors what they miss.
        var alignment = align(pairs, to: next)
        for _ in 0..<8 {
            let chance = alignment.groups.filter { !$0.isSolid && $0.count > 0 && $0.strays >= $0.count }.map(\.count).min()
            guard let chance else { break }
            let groups = alignment.groups
            let anchor = alignment.anchor
            pairs.removeAll {
                let group = groups[anchor[$0.from]]
                return group.count == chance && !group.isSolid && group.strays >= group.count
            }
            alignment = align(pairs, to: next)
        }
        alignment.crossing = crossing
        return alignment
    }

    private func align(_ pairs: [(from: Int, to: Int)], to next: [ScreenRow]) -> Alignment {
        let count = rows.count
        var alignment = Alignment(
            anchor: Array(repeating: -1, count: count), above: Array(repeating: -1, count: count),
            below: Array(repeating: -1, count: count), heightChange: next.count - count)
        // The edges of the screen are fixed points as well.
        var group = Group(shift: 0, first: -1, last: -1, touchesTop: true)
        func differences(from: Int, to: Int, _ shift: Int) -> Int {
            var differences = 0
            for row in (from + 1)..<max(from + 1, to) where rows[row] != next[row + shift] { differences += 1 }
            return differences
        }
        for (from, to) in pairs + [(count, next.count)] {
            let shift = to - from
            let isEdge = from == count
            if shift != group.shift || differences(from: group.last, to: from, shift) > 2 {
                alignment.groups.append(group)
                group = Group(shift: shift, first: from, last: from)
                group.isExpected = expected.map { $0 == .up ? shift > 0 : shift < 0 } ?? false
            }
            group.last = from
            if isEdge {
                group.touchesBottom = true
            } else {
                group.count += 1
                if motion[from] != .stands { group.moving += 1 }
                if motion[from] == .scrolls { group.scrolling += 1 }
                alignment.anchor[from] = alignment.groups.count
            }
        }
        alignment.groups.append(group)

        // Carry each group on to the equal rows right beside it.
        var current = 0
        for row in 0..<count {
            if alignment.anchor[row] >= 0 {
                current = alignment.anchor[row]
            } else if current >= 0 {
                let to = row + alignment.groups[current].shift
                if !next.indices.contains(to) || next[to] != rows[row] { current = -1 }
            }
            alignment.above[row] = current
        }
        current = alignment.groups.count - 1
        for row in (0..<count).reversed() {
            if alignment.anchor[row] >= 0 {
                current = alignment.anchor[row]
            } else if current >= 0 {
                let to = row + alignment.groups[current].shift
                if !next.indices.contains(to) || next[to] != rows[row] { current = -1 }
            }
            alignment.below[row] = current
        }

        // Between two groups, count the rows of both frames that went with
        // neither. As many as both have ought to have matched.
        var isReached = Array(repeating: false, count: next.count)
        for row in 0..<count {
            let numbers = [alignment.anchor[row], alignment.above[row], alignment.below[row]].filter { $0 >= 0 }
            for number in numbers { isReached[row + alignment.groups[number].shift] = true }
            if !rows[row].isBlank { for number in Set(numbers) { alignment.groups[number].rows += 1 } }
        }
        for number in alignment.groups.indices.dropFirst() {
            let above = alignment.groups[number - 1], below = alignment.groups[number]
            var earlier = 0, later = 0
            for row in (above.last + 1)..<max(above.last + 1, below.first)
            where !rows[row].isBlank && alignment.above[row] < 0 && alignment.below[row] < 0 {
                // A row written further, or drawn over, came along as well.
                let came = [above.shift, below.shift].contains {
                    let to = row + $0
                    return next.indices.contains(to) && !isReached[to]
                        && (next[to].isGrown(from: rows[row]) || next[to].isDrawnOver(rows[row]))
                }
                if !came { earlier += 1 }
            }
            let first = above.last + above.shift + 1
            for row in first..<max(first, below.first + below.shift) where !next[row].isBlank && !isReached[row] { later += 1 }
            alignment.groups[number - 1].strays += min(earlier, later)
            alignment.groups[number].strays += min(earlier, later)
        }
        var free = 0
        for row in 0..<count where !rows[row].isBlank {
            let stands = [alignment.anchor[row], alignment.above[row], alignment.below[row]].contains {
                $0 >= 0 && alignment.stands(alignment.groups[$0])
            }
            if !stands { free += 1 }
        }
        for number in alignment.groups.indices { alignment.groups[number].free = free }
        return alignment
    }

    /// The longest run of pairs that go down both screens together.
    private static func inOrder(_ pairs: [(from: Int, to: Int)]) -> [(from: Int, to: Int)] {
        var sorted = true
        for index in pairs.indices.dropFirst() where pairs[index].to < pairs[index - 1].to { sorted = false; break }
        if sorted { return pairs }
        var ends: [Int] = []
        var previous = Array(repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[ends[middle]].to < pair.to { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = ends[low - 1] }
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var result: [(from: Int, to: Int)] = []
        var index = ends.last ?? -1
        while index >= 0 {
            result.append(pairs[index])
            index = previous[index]
        }
        return result.reversed()
    }

    private mutating func follow(_ next: [ScreenRow], _ index: [UInt64: Int], _ stream: inout InkStream?) {
        let alignment = align(to: next, index)
        let groups = alignment.groups

        // The group that carries the numbers on.
        var main: Int?
        for (number, group) in groups.enumerated()
        where group.isSolid && !alignment.stands(group) && group.moving > 1 {
            // A few lines that also stand elsewhere in the text look like a
            // scroll. Other lines that went another way, or the way the program
            // was asked to go, give them away.
            let isBackward = expected.map { ($0 == .up) == (group.shift < 0) } ?? false
            if group.count < 2 * Self.firm, isBackward || alignment.crossing > 1 { continue }
            if main.map({ group.moving > groups[$0].moving }) ?? true { main = number }
        }
        var still = 0, stillScrolling = 0
        for group in groups where group.isSolid && alignment.stands(group) {
            still += group.moving
            stillScrolling += group.scrolling
        }
        if let number = main {
            // Where the rows at the foot moved under text that stands, the text
            // was not scrolled.
            let above = groups.filter { $0.touchesTop && alignment.stands($0) }.map(\.moving).max() ?? 0
            if stillScrolling > groups[number].moving
                || groups[number].scrolling == 0 && above > groups[number].moving { main = nil }
        }

        // Without one, the frame stood still or it jumped.
        var jumped = false
        if main == nil {
            var gone = 0
            // A row or two that stand may say something else, but not more.
            var standing = 0
            for row in rows.indices where !rows[row].isBlank {
                let isFound = alignment.anchor[row] >= 0 || alignment.above[row] >= 0 || alignment.below[row] >= 0
                // A row that is blank now was cleared, or left when a scroll was
                // asked for.
                let isSame = next.indices.contains(row)
                    && (next[row].isBlank && expected == nil || next[row].isGrown(from: rows[row]))
                if isFound || isSame {
                    standing = 0
                } else if motion[row] == .stands {
                    standing += 1
                    if standing > 2 { gone += standing == 3 ? 3 : 1 }
                } else {
                    gone += 1
                }
            }
            // Rows that moved, if not surely, did not stand still.
            let loose = groups.filter { !$0.isSolid && !alignment.stands($0) }.map(\.rows).max() ?? 0
            // Text that stands is above what changed. What stands below it is
            // the foot as well, and no sign that the text did.
            let head = groups.first { $0.isSolid && $0.touchesTop && alignment.stands($0) }
            let kept = (head?.scrolling ?? 0) + ((head?.moving ?? 0) - (head?.scrolling ?? 0)) / 3
            jumped = gone > 2 && (expected == nil ? gone > kept : gone >= kept)
                || loose > max(2, stillScrolling)
        }
        let moved = jumped || main != nil

        // Which rows take part in the scroll, and which do not.
        var nextMotion = Array(repeating: Motion.unknown, count: next.count)
        for row in rows.indices {
            for number in [alignment.anchor[row], alignment.above[row], alignment.below[row]] where number >= 0 {
                let group = groups[number]
                guard group.isSolid else { continue }
                let to = row + group.shift
                if number == main {
                    nextMotion[to] = .scrolls
                } else if moved && alignment.stands(group) {
                    // Text that scrolled before and stands now is text still,
                    // and one that repeats may be another that came by.
                    nextMotion[to] = jumped && (motion[row] == .unknown || motion[row] == .stood) ? .stood
                        : motion[row] == .scrolls ? (group.scrolling > 2 ? .unknown : .scrolls)
                        : motion[row] != .stands && (repeats(rows[row].key) || otherImage(of: row, in: next, alignment) ?? false)
                        ? .unknown : .stands
                } else if !moved || !alignment.stands(group) {
                    nextMotion[to] = motion[row]
                }
                break
            }
        }
        for row in next.indices where nextMotion[row] == .unknown && rows.indices.contains(row)
            && motion[row] == .stands && rows[row] != next[row] {
            // A row between two that stand, its text new.
            let above = row == 0 || nextMotion[row - 1] == .stands
            let below = row == next.count - 1 || nextMotion[row + 1] == .stands
                || (row + 1 < rows.count && motion[row + 1] == .stands && alignment.heightChange == 0)
            if above && below { nextMotion[row] = .stands }
        }
        if let main {
            // The rows that the scroll brought in.
            let group = groups[main]
            let entered = group.shift < 0
                ? (group.last + group.shift + 1)..<(group.last + 1) : group.first..<(group.first + group.shift)
            for row in entered where next.indices.contains(row) && nextMotion[row] == .unknown {
                // On the very edge it may as well be a copy that the program
                // pins there. The next scroll tells.
                if row == 0 || row == next.count - 1 { continue }
                nextMotion[row] = .scrolls
            }
        }
        if let main {
            // A line that scrolled up to the edge and reads the same there after
            // the text went on is a copy that the program pins from then on.
            for row in [0, next.count - 1] where rows.indices.contains(row) && !next[row].isBlank
                && next[row] == rows[row] && !nextMotion[row].isApart {
                let from = row - groups[main].shift
                if !rows.indices.contains(from) || rows[from] != next[row] { nextMotion[row] = .stood }
            }
        }
        if let main {
            // A row among them that something is drawn over scrolls as well.
            let shift = groups[main].shift
            for row in next.indices where nextMotion[row] == .unknown && rows.indices.contains(row - shift)
                && next[row].isDrawnOver(rows[row - shift]) {
                nextMotion[row] = .scrolls
            }
        }
        if moved {
            // A row or two with new text inside rows that stand stand as well.
            for row in next.indices where nextMotion[row] == .unknown && (row == 0 || nextMotion[row - 1] == .stands) {
                let end = (row..<next.count).first { nextMotion[$0] != .unknown } ?? next.count
                if end - row < 3, end == next.count || nextMotion[end] == .stands {
                    for inside in row..<end { nextMotion[inside] = .stands }
                }
            }
        }

        var targets: [ID: Int] = [:]
        for (id, line) in kept {
            if let row = line.row {
                let isRepeated = line.texts.contains { repeats($0.row.key) }
                targets[id] = target(of: row, in: next, alignment, main: main, moved: moved, jumped: jumped,
                                     isRepeated: isRepeated)
            }
        }
        let before = Surroundings(rows: rows, motion: motion, at: 0)

        if jumped, var old = reflow, !old.isRedrawn {
            // The text of the new width, drawn over what the terminal had.
            old.isRedrawn = true
            old.isLinked = false
            redraw(next, index, from: old)
            linkWidths(&stream)
            locateLost(&stream)
            return
        }
        if jumped {
            jumps += 1
            var way = expected ?? unasked ?? lastAsked
            for group in groups where group.count == 1 && group.strays == 0 && !alignment.stands(group) {
                way = group.shift < 0 ? .down : .up
            }
            let from = Place(island: island, line: top)
            begin(next, index, motion: nextMotion)
            if origins[island] == nil, let way { 
                let lines = max(next.count, way == expected ? asked : 0)
                reckoned += way == .down ? lines : -lines
            }
            if island == from.island {
                travel += top - from.line
            } else {
                breaks += 1
                let here = Place(island: island, line: top)
                if let way, direction(to: from) == nil {
                    order.append(way == .down ? (from, here) : (here, from))
                }
            }
        } else {
            if moved {
                // Rows that turn out to stand never had a number.
                for row in rows.indices where motion[row] == .unknown && next.indices.contains(row)
                    && nextMotion[row] == .stands && islands[island]?.lines[top + row] == rows[row].key {
                    setLine(top + row, of: island, to: nil)
                }
            }
            if let main {
                top -= groups[main].shift
                travel -= groups[main].shift
            }
            carried = (rows, main.map { groups[$0].shift } ?? 0)
            rows = next
            unique = index
            motion = nextMotion
        }
        if moved {
            expected = nil
            asked = 0
        }
        // What scrolls was drawn by the program.
        if main != nil, reflow?.isLinked ?? false { reflow = nil }
        linkWidths(&stream)

        for id in kept.keys {
            kept[id]!.missed = jumped ? nil : kept[id]!.missed.map { $0 + 1 }
            guard var line = kept[id], let was = line.row else { continue }
            if let row = targets[id] {
                if motion[row] == .stands, line.hasScrolled, line.scrolledAmong == nil {
                    line.scrolledAmong = before
                    line.scrolledAmong!.at = was
                }
                show(&line, at: row)
                if moved { line.standings = motion[row] == .scrolls ? 0 : line.standings + (line.stood ? 1 : 0) }
            } else {
                line.surroundings = before
                line.surroundings!.at = was
                line.row = nil
                line.missed = 0
                if moved, motion.indices.contains(was), motion[was] == .stands, before.motion[was] != .scrolls {
                    line.stood = true
                    line.place = nil
                }
                if let among = line.scrolledAmong {
                    line.surroundings = among
                    line.scrolledAmong = nil
                    line.stood = false
                }
            }
            kept[id] = line
        }
        locateLost(&stream)
    }

    /// For a row on the edge of its group, whether the next group takes it to a
    /// row that it may be as well or the row has a near copy, and nil for any
    /// other row. Something drawn
    /// over a row can hide just what tells it from others.
    private func otherImage(of row: Int, in next: [ScreenRow], _ alignment: Alignment) -> Bool? {
        let groups = alignment.groups
        let number = alignment.anchor[row]
        guard number >= 0 else { return nil }
        var isEdge = false
        for (edge, beside) in [(groups[number].first, number - 1), (groups[number].last, number + 1)]
        where row == edge && groups.indices.contains(beside) && groups[beside].count > 0
            && groups[beside].shift != groups[number].shift {
            isEdge = true
            let other = row + groups[beside].shift
            if next.indices.contains(other), next[other].isLike(rows[row]) { return true }
        }
        guard isEdge else { return nil }
        return rows.indices.contains { $0 != row && rows[$0].isLike(rows[row]) }
    }

    /// The row a row of the last frame went to, or nil when it is gone or
    /// nothing says which of several it is.
    private func target(of row: Int, in next: [ScreenRow], _ alignment: Alignment, main: Int?, moved: Bool,
                        jumped: Bool, isRepeated: Bool) -> Int? {
        let groups = alignment.groups
        func isUsable(_ number: Int) -> Bool {
            guard number >= 0, groups[number].isSolid else { return false }
            // Text that scrolls does not stand still next to a pinned row while
            // the rest of it moves, unless enough of it does.
            guard moved, alignment.stands(groups[number]) else {
                // Nor does it go with what stands when that takes other rows.
                let isOdd = groups[number].shift != 0 && number != main && motion[row] == .scrolls
                    && groups[number].scrolling < 3
                return !jumped && !isOdd
            }
            // After a jump, only what was seen to stand is known to do so.
            if jumped && motion[row] != .stands { return false }
            switch motion[row] {
            case .scrolls: return groups[number].scrolling > 2
            case .unknown, .stood: return !repeats(rows[row].key)
            case .stands: return true
            }
        }
        func settled(_ a: Int, _ b: Int) -> Int? {
            switch motion[row] {
            case .scrolls: return a == main ? a : (b == main ? b : nil)
            case .stands: return alignment.stands(groups[a]) ? a : (alignment.stands(groups[b]) ? b : nil)
            case .unknown, .stood: return nil
            }
        }
        let anchor = alignment.anchor[row]
        if anchor >= 0 {
            guard isUsable(anchor) else { return nil }
            if motion[row] != .stands, let other = otherImage(of: row, in: next, alignment),
               isRepeated || other { return nil }
            return row + groups[anchor].shift
        }

        // After a jump, a row that repeats is no witness of standing still.
        if jumped && motion[row] != .stands { return nil }

        // The nearest groups on each side, and the rows between that went
        // nowhere known.
        var above = -1, below = -1
        var loose = 0
        var adjoins = true
        for other in (0..<row).reversed() {
            let number = alignment.anchor[other] >= 0 ? alignment.anchor[other] : alignment.above[other]
            if isUsable(number) { above = number; break }
            if !rows[other].isBlank { loose += 1; adjoins = false }
        }
        if above < 0, isUsable(0) { above = 0 }
        for other in (row + 1)..<max(row + 1, rows.count) {
            let number = alignment.anchor[other] >= 0 ? alignment.anchor[other] : alignment.below[other]
            if isUsable(number) { below = number; break }
            if !rows[other].isBlank { loose += 1 }
        }
        if below < 0, isUsable(groups.count - 1) { below = groups.count - 1 }

        func lands(_ number: Int) -> Int? {
            guard number >= 0 else { return nil }
            let to = row + groups[number].shift
            return next.indices.contains(to) ? to : nil
        }
        let fromAbove = lands(above), fromBelow = lands(below)

        // The same text where one side or both put it.
        let sameAbove = fromAbove.map { next[$0] == rows[row] } ?? false
        let sameBelow = fromBelow.map { next[$0] == rows[row] } ?? false
        if sameAbove && sameBelow {
            if fromAbove == fromBelow { return fromAbove }
            return settled(above, below).map { row + groups[$0].shift }
        }
        if sameAbove && alignment.above[row] == above { return fromAbove }
        if sameBelow && alignment.below[row] == below { return fromBelow }

        // Other text in its place: written further, or drawn over.
        func isNew(_ to: Int) -> Bool { unique[next[to].key] == nil }
        if let to = fromAbove, to != row || !moved, adjoins || fromAbove == fromBelow, loose < 2, isNew(to),
           next[to].isGrown(from: rows[row]) { return to }
        // Right beside many rows that all went one way, it went with them if what
        // is left of it fits no other row as well.
        for number in [above, below] where number >= 0 && number == main && groups[number].rows >= Self.firm {
            guard let to = lands(number), to != row, isNew(to),
                  number == above ? adjoins : alignment.below[row + 1..<rows.count].first == number else { continue }
            if next[to].isDrawnOver(rows[row], notOver: rows.indices.lazy.filter { $0 != row }.map { rows[$0] }) { return to }
        }
        guard loose < 2, above >= 0, below >= 0 else { return nil }
        if fromAbove == fromBelow, let to = fromAbove {
            guard isNew(to), next[to].isDrawnOver(rows[row]) else { return nil }
            // Both sides took it along, which leaves one row for it. Where
            // nothing moved it may be another line written in its place.
            if to != row { return to }
            return moved || rows.indices.contains { $0 != row && rows[$0].isLike(rows[row]) } ? nil : to
        }
        // Between two groups it went with either one. Something drawn over a row
        // leaves how it begins, and stays itself where it was drawn.
        if rows.indices.contains(where: { $0 != row && rows[$0].begins(like: rows[row]) }) && motion[row] != .stands { return nil }
        let ends = Set([fromAbove, fromBelow].compactMap { $0 }).filter {
            !(moved && $0 == row && motion[row] != .stands) && next[$0].begins(like: rows[row])
        }
        guard ends.count == 1, let to = ends.first, isNew(to), next[to].isDrawnOver(rows[row]) else { return nil }
        return to
    }

    // MARK: Showing and finding

    private mutating func show(_ line: inout Kept, at row: Int) {
        let text = rows[row]
        if let known = line.texts.firstIndex(where: { $0.row == text }) {
            line.texts[known].seen += 1
        } else if let last = line.texts.indices.last, text.isGrown(from: line.texts[last].row) {
            line.texts[last].row = text
        } else {
            line.texts.append((text, 1))
            if line.texts.count > 4 { line.texts.remove(at: 1) }
        }
        settle(&line, at: row)
    }

    private func isEdge(_ row: Int) -> Bool { row == 0 || row == rows.count - 1 }

    private func settle(_ line: inout Kept, at row: Int) {
        line.row = row
        if !isEdge(row) { line.isOnEdge = false }
        line.isPinnedOnTop = row == 0 && motion[row] != .scrolls
        line.jumps = jumps
        line.columns = columns
        line.stood = motion[row] == .stands
        if !line.stood {
            line.hasScrolled = motion[row] == .scrolls
            line.place = Place(island: island, line: top + row)
            line.scrolledAmong = nil
        } else if !line.hasScrolled {
            line.place = nil
        }
        line.surroundings = nil
        line.direction = nil
        line.others.removeAll { $0.columns == columns }
    }

    /// Puts a line whose direction the host gave above or below the frame.
    private mutating func orient(_ line: inout Kept) {
        guard let direction = line.direction, line.place == nil else { return }
        nextIsland += 1
        let there = Place(island: nextIsland, line: 0), here = Place(island: island, line: top)
        order.append(direction == .up ? (there, here) : (here, there))
        line.place = there
        line.direction = nil
    }

    private mutating func locateLost(_ stream: inout InkStream?) {
        for id in kept.keys {
            guard var line = kept[id], line.row == nil else { continue }
            guard let row = locate(line, stream: &stream) else { continue }
            if line.columns != columns { rebase(&line, at: row, &stream) }
            show(&line, at: row)
            kept[id] = line
        }
    }

    /// Finds a line that is not shown on the current frame.
    private func locate(_ line: Kept, stream: inout InkStream?) -> Int? {
        if line.columns == columns, let place = line.place, place.island == island {
            // Its number says which row.
            let row = place.line - top
            if rows.indices.contains(row), motion[row] != .stands {
                let isRepeated = repeats(rows[row].key)
                let (agree, differ) = evidence(for: line, at: row, numbered: false)
                if line.texts.contains(where: { $0.row == rows[row] }),
                   agree > 0, agree >= 3 * differ + (isRepeated || line.jumps != jumps ? Self.firm / 2 : 0) {
                    return row
                }
                if agree > 0, agree >= differ, rows[row].isGrown(from: line.texts.last!.row) { return row }
                // Both texts were seen on that line, with and without something over it.
                if !isRepeated, !line.texts.contains(where: { $0.row == rows[row] }),
                   agree > 0, agree >= differ, let known = islands[island], known.reads(rows[row].key, at: place.line) ?? false,
                   line.texts.contains(where: {
                       known.reads($0.row.key, at: place.line) ?? false && rows[row].isDrawnOver($0.row)
                   }) { return row }
                if agree > 2, differ * 3 <= agree, places[rows[row].key] == nil,
                   !rows.indices.contains(where: { $0 != row && rows[$0].begins(like: line.texts[0].row) }),
                   line.texts.allSatisfy({ rows[row].begins(like: $0.row) }),
                   line.texts.contains(where: { rows[row].isDrawnOver($0.row) }) { return row }
            }
        }
        if line.columns == columns || line.columns == nil {
            var best: (row: Int, agree: Int)?
            var second = 0
            for row in rows.indices where !rows[row].isBlank {
                let isSame = line.texts.contains { $0.row == rows[row] }
                // A word or two may begin any row, above all one that stands.
                guard isSame || !motion[row].isApart && line.texts.last!.row.ink > 3
                        && rows[row].isGrown(from: line.texts.last!.row) else { continue }
                // Around its own number the numbers only repeat what is shown.
                let isOwn = line.place == Place(island: island, line: top + row)
                let (agree, differ) = evidence(for: line, at: row, numbered: !isOwn)
                let given = line.surroundings?.given ?? false
                let needed = given ? min(2, line.surroundings!.rows.count - 1) : Self.firm
                guard agree >= max(1, needed) + 3 * differ else { continue }
                if best == nil || agree > best!.agree {
                    second = best?.agree ?? 0
                    best = (row, agree)
                } else {
                    second = max(second, agree)
                }
            }
            if let best, best.agree >= 2 * second { return best.row }
            // Text that stood by itself a moment ago, and is drawn elsewhere now.
            if line.standings > 1, let missed = line.missed, missed < 4, let text = line.texts.last?.row, text.ink > 15,
               let row = unique[text.key], row >= 0, !repeats(text.key) { return row }
        }
        if let row = recognize(line) { return row }
        // Text that stood, back in its place by the edge of the screen.
        if line.standings > 1, let around = line.surroundings, !around.given {
            for row in [around.at, around.at + rows.count - around.rows.count] where rows.indices.contains(row)
                && !repeats(rows[row].key)
                && line.texts.contains(where: { $0.row == rows[row] }) { return row }
        }
        guard line.columns != columns else { return nil }
        // A width it was seen at before: it has its number and its text of then.
        if let seen = line.others.first(where: { $0.columns == columns && $0.place.island == island }) {
            let row = seen.place.line - top
            if rows.indices.contains(row), !motion[row].isApart, rows[row] == seen.text, !repeats(seen.text.key) {
                let (agree, differ) = evidence(around: seen.place, at: row)
                if agree >= Self.firm + 3 * differ { return row }
            }
        }
        return locateRewrapped(line, &stream)
    }

    /// Finds a line by its own text and by the lines next to it, in their order,
    /// where the program put lines between them, took some away or wrote some
    /// anew since the line was last shown.
    ///
    /// The nearest lines say the most. A text that is like no other needs little
    /// beside it; one that repeats, or of a word or two, needs lines on both
    /// sides. A copy of it on the same screen that is as good says that nothing
    /// tells which it is.
    private func recognize(_ line: Kept) -> Int? {
        let above = knownNeighbors(of: line, -1), below = knownNeighbors(of: line, 1)
        guard !above.isEmpty || !below.isEmpty || line.stood || line.isOnEdge else { return nil }
        var best: (row: Int, score: Int)?, second = 0
        // It may have been kept with something drawn over it, which is gone now.
        for row in rows.indices where !rows[row].isBlank
            && line.texts.contains(where: { $0.row == rows[row] || rows[row].isDrawnOver($0.row) }) {
            let here = Surroundings(rows: rows, motion: motion, at: row)
            let up = agreement(above, neighbors(of: here, -1, stood: line.stood))
            let down = agreement(below, neighbors(of: here, 1, stood: line.stood))
            var score = up.count + down.count + (up.isNearest ? 2 : 0) + (down.isNearest ? 2 : 0)
            let isPlain = repeats(rows[row].key) || rows[row].ink < Self.tellingInk
            let isTelling = !isPlain && rows[row].ink >= 2 * Self.tellingInk
            // It has another number here: a copy, unless lines came or went
            // between this row and the place it was numbered at.
            let isElsewhere = line.place.map { $0.island == island && $0.line != top + row } ?? false
            let agreed = up.count + down.count
            // The program writes on at one side of a line, and folds or opens
            // what is there. Where both sides go another way after a few lines,
            // it is a passage that stands here as well.
            let isSame = columns != (line.columns ?? columns) && agreed >= Self.firm / 2
                || max(up.share, down.share) >= (isTelling && !isElsewhere ? 0.5 : 0.75)
            let isEnough = isSame && (isPlain || isElsewhere
                ? false
                : isTelling ? (up.isNearest && down.isNearest && agreed > 1) || agreed >= 4
                : (up.isNearest && down.isNearest) || ((up.isNearest || down.isNearest) && agreed >= Self.firm / 2))
            // A line that the program pins is a copy of one of its text.
            let isPinned = isTelling && (line.isOnEdge || line.stood && above.isEmpty)
            if isEnough || isPinned, isTelling { score += 2 }
            if !isEnough && !isPinned { score = min(score, 1) }
            if best == nil || score > best!.score {
                second = best?.score ?? 0
                best = (row, score)
            } else {
                second = max(second, score)
            }
        }
        guard let best, best.score > 1, best.score >= second + 2 else { return nil }
        return best.row
    }

    /// The visible characters that make a text tell itself from others.
    private static let tellingInk = 12

    /// The lines with text known on one side of a line, the nearest first. A
    /// line leaves the screen by its edge, where the frame shows one side of it:
    /// the other one is among the numbered lines.
    private func knownNeighbors(of line: Kept, _ step: Int) -> [UInt64] {
        var numbered: [UInt64] = []
        if !line.stood, let place = line.place, let known = islands[place.island] {
            var number = place.line + step, gap = 0
            while numbered.count < Self.reach, gap < 4 {
                if let key = known.lines[number] {
                    gap = 0
                    if key != 0 { numbered.append(key) }
                } else {
                    gap += 1
                }
                number += step
            }
        }
        let seen = line.surroundings.map { neighbors(of: $0, step, stood: line.stood) } ?? []
        return numbered.count >= seen.count ? numbered : seen
    }

    /// The lines with text on one side of a row, the nearest first: those that
    /// go with the program's text, or for a line that stands those beside it.
    private func neighbors(of around: Surroundings, _ step: Int, stood: Bool) -> [UInt64] {
        var found: [UInt64] = []
        var row = around.at + step
        while around.rows.indices.contains(row), found.count < Self.reach {
            if !around.rows[row].isBlank, around.given || around.motion[row].isApart == stood {
                found.append(around.rows[row].key)
            }
            row += step
        }
        return found
    }

    /// How many of the lines on one side are there in their order, others
    /// between them or not, and whether the nearest one is in its place. A line
    /// that repeats only counts as the nearest. The share is of the lines that
    /// both sides have, those that repeat as well.
    private func agreement(_ known: [UInt64], _ shown: [UInt64]) -> (count: Int, isNearest: Bool, share: Double) {
        guard let first = known.first, !shown.isEmpty else { return (0, false, 0) }
        func inOrder(where counts: (UInt64) -> Bool) -> Int {
            var lengths = [Int](repeating: 0, count: shown.count + 1)
            for key in known {
                let isCounted = counts(key)
                var diagonal = 0
                for index in shown.indices {
                    let above = lengths[index + 1]
                    lengths[index + 1] = isCounted && key == shown[index] ? diagonal + 1 : max(above, lengths[index])
                    diagonal = above
                }
            }
            return lengths[shown.count]
        }
        let isNearest = first == shown[0]
        return (inOrder { !repeats($0) } + (isNearest && repeats(first) ? 1 : 0), isNearest,
                min(known.count, shown.count) < 3 ? 0 : Double(inOrder { _ in true }) / Double(min(known.count, shown.count)))
    }

    /// Whether a text is known to stand at several places of the program's
    /// text, so that seeing it says little about where it is.
    private func repeats(_ key: UInt64) -> Bool {
        if repeaters.contains(key) { return true }
        guard let more = morePlaces[key] else { return false }
        for (index, place) in more.enumerated() where more[..<index].contains(where: { $0.island == place.island }) {
            return true
        }
        return false
    }

    /// How many of the lines around a kept line stand around a row, and how
    /// many others stand there. A line that repeats counts for nothing.
    ///
    /// The numbers know more lines than the line was last seen among, but do
    /// not tell whether its own number still holds: the program may have added
    /// or taken lines since. Without `numbered` only the latter count.
    private func evidence(for line: Kept, at row: Int, numbered: Bool = true) -> (agree: Int, differ: Int) {
        var best = (agree: 0, differ: 0)
        func better(_ other: (agree: Int, differ: Int)) -> Bool {
            other.agree - 2 * other.differ > best.agree - 2 * best.differ || best == (0, 0)
        }
        if numbered, let place = line.place { best = evidence(around: place, at: row) }
        guard let around = line.surroundings else { return best }
        var found = (agree: 0, differ: 0)
        if around.given {
            for step in [-1, 1] {
                var near = row + step, known = around.at + step
                while around.rows.indices.contains(known) {
                    while rows.indices.contains(near) && rows[near].isBlank { near += step }
                    guard rows.indices.contains(near) else { break }
                    if rows[near] == around.rows[known] { found.agree += 1 } else { found.differ += 1 }
                    near += step
                    known += step
                }
            }
        } else {
            for step in 1...Self.reach {
                for offset in [-step, step] where rows.indices.contains(row + offset)
                    && around.rows.indices.contains(around.at + offset) {
                    guard (around.motion[around.at + offset].isApart) == line.stood,
                          line.stood || !motion[row + offset].isApart else { continue }
                    let known = around.rows[around.at + offset].key
                    let key = rows[row + offset].key
                    if known != key { found.differ += 1 } else if key != 0 && !repeats(key) { found.agree += 1 }
                }
            }
        }
        return better(found) ? found : best
    }

    /// The same for the lines numbered around a place.
    private func evidence(around place: Place, at row: Int) -> (agree: Int, differ: Int) {
        guard let known = islands[place.island], !known.lines.isEmpty else { return (0, 0) }
        var agree = 0, differ = 0
        for step in 1...Self.reach {
            for offset in [-step, step] where rows.indices.contains(row + offset) && !motion[row + offset].isApart {
                let key = rows[row + offset].key
                guard let isSame = known.reads(key, at: place.line + offset) else { continue }
                if !isSame { differ += 1 } else if key != 0 && !repeats(key) { agree += 1 }
            }
        }
        return (agree, differ)
    }

    // MARK: Numbers

    /// Gives a number its text, or takes it away. `keepingOld` keeps what it had
    /// as another text of the same line: with and without something drawn over
    /// it, which of the two is which is not known.
    private mutating func setLine(_ line: Int, of island: Int, to key: UInt64?, keepingOld: Bool = false) {
        guard islands[island] != nil else { return }
        let place = Place(island: island, line: line)
        let old = key.map { islands[island]!.lines.updateValue($0, forKey: line) }
            ?? islands[island]!.lines.removeValue(forKey: line)
        if old == key { return }
        if key != nil {
            islands[island]!.low = min(islands[island]!.low, line)
            islands[island]!.high = max(islands[island]!.high, line)
        }
        lineCount += (key == nil ? 0 : 1) - (old == nil ? 0 : 1)
        let other = islands[island]!.others.removeValue(forKey: line)
        if let other, other != key { setPlace(place, of: other, isSet: false) }
        if let old, old != 0 {
            if keepingOld { islands[island]!.others[line] = old } else { setPlace(place, of: old, isSet: false) }
        }
        if let key, key != 0, other != key { setPlace(place, of: key, isSet: true) }
    }

    private mutating func setPlace(_ place: Place, of key: UInt64, isSet: Bool) {
        guard key != 0 else { return }
        if isSet {
            if morePlaces[key] != nil {
                morePlaces[key]!.append(place)
            } else if let first = places[key] {
                morePlaces[key] = [first, place]
            } else {
                places[key] = place
            }
        } else if var more = morePlaces[key] {
            more.removeAll { $0 == place }
            morePlaces[key] = more.count == 1 ? nil : more
            places[key] = more[0]
        } else {
            places[key] = nil
        }
    }

    /// Numbers the rows of the frame, and joins another island that it shows.
    private mutating func record() {
        var other: Place?
        for row in rows.indices where !motion[row].isApart {
            let key = rows[row].key
            // The first row and the last may be a copy that the program pins. A
            // text that is known elsewhere gets no second number from there
            // before it was seen to scroll.
            if motion[row] == .unknown, row == 0 || row == rows.count - 1 { continue }
            if key != 0, other == nil {
                if let more = morePlaces[key] {
                    if more.count <= 4, let place = more.first(where: { $0.island != island }) {
                        other = Place(island: place.island, line: place.line - row)
                    }
                } else if let place = places[key], place.island != island {
                    other = Place(island: place.island, line: place.line - row)
                }
                if let place = other, !isFirm(fit(at: place)) { other = nil }
            }
            if let known = islands[island]!.lines[top + row], known != key {
                var isSame = false
                if let carried, carried.rows.indices.contains(row - carried.shift) {
                    let before = carried.rows[row - carried.shift]
                    isSame = before.key == known && rows[row].isDrawnOver(before)
                }
                setLine(top + row, of: island, to: key, keepingOld: isSame)
            } else {
                setLine(top + row, of: island, to: key)
            }
        }
        carried = nil
        if let other { join(other) }
    }

    /// How well the frame fits a place: rows that read as the lines numbered
    /// there, and rows that read otherwise.
    private func fit(at place: Place) -> (agree: Int, differ: Int) {
        guard let known = islands[place.island], known.columns == columns else { return (0, 0) }
        var agree = 0, differ = 0
        for row in rows.indices where !motion[row].isApart {
            let key = rows[row].key
            guard let isSame = known.reads(key, at: place.line + row) else { continue }
            if !isSame {
                differ += 1
            } else if key != 0, !repeats(key) {
                agree += 1
            }
        }
        return (agree, differ)
    }

    private func isFirm(_ fit: (agree: Int, differ: Int)) -> Bool {
        guard fit.agree >= 3 * fit.differ else { return false }
        if fit.agree >= Self.firm { return true }
        // Fewer will do where they are all that the frame shows.
        let shown = rows.indices.lazy.filter { !motion[$0].isApart && !rows[$0].isBlank }.count
        return fit.agree > 2 && fit.agree + fit.differ >= shown
    }

    /// The place the whole frame fits, if it was seen before.
    private func bestPlace() -> Place? {
        var best: (place: Place, agree: Int)?
        var tried: [Place] = []
        for row in rows.indices where !motion[row].isApart && !rows[row].isBlank {
            let key = rows[row].key
            guard let first = places[key] else { continue }
            let found = morePlaces[key] ?? [first]
            guard found.count <= 4 else { continue }
            for place in found {
                let candidate = Place(island: place.island, line: place.line - row)
                if tried.contains(candidate) { continue }
                tried.append(candidate)
                let fit = fit(at: candidate)
                if isFirm(fit), best.map({ fit.agree > $0.agree }) ?? true { best = (candidate, fit.agree) }
            }
            if tried.count > 24 { break }
        }
        return best?.place
    }

    /// Joins the island that the frame fits as well as its own.
    private mutating func join(_ other: Place) {
        // The smaller one takes the numbers of the larger.
        let intoOther = islands[other.island]!.lines.count > islands[island]!.lines.count
        let source = intoOther ? island : other.island
        let target = intoOther ? other.island : island
        let delta = intoOther ? other.line - top : top - other.line
        let lines = islands[source]!.lines
        for (line, key) in lines {
            setLine(line, of: source, to: nil)
            if islands[target]!.lines[line + delta] == nil || intoOther { setLine(line + delta, of: target, to: key) }
        }
        islands[source] = nil
        joined[source] = Place(island: target, line: delta)
        func moved(_ place: Place) -> Place {
            place.island == source ? Place(island: target, line: place.line + delta) : place
        }
        for id in kept.keys { kept[id]!.place = kept[id]!.place.map(moved) }
        for id in kept.keys {
            for index in kept[id]!.others.indices { kept[id]!.others[index].place = moved(kept[id]!.others[index].place) }
        }
        for index in links.indices {
            if links[index].firstIsland == source {
                links[index].firstIsland = target
                links[index].first = (links[index].first.lowerBound + delta)...(links[index].first.upperBound + delta)
            }
            if links[index].secondIsland == source {
                links[index].secondIsland = target
                links[index].second = (links[index].second.lowerBound + delta)...(links[index].second.upperBound + delta)
            }
        }
        order = order.map { (moved($0.upper), moved($0.lower)) }.filter { $0.upper.island != $0.lower.island }
        origins[source] = nil
        if var pending = reflow {
            pending.top = moved(pending.top)
            for id in pending.kept.keys {
                pending.kept[id]!.place = pending.kept[id]!.place.map(moved)
                for index in pending.kept[id]!.others.indices {
                    pending.kept[id]!.others[index].place = moved(pending.kept[id]!.others[index].place)
                }
            }
            reflow = pending
        }
        if intoOther {
            island = target
            top += delta
        }
    }

    /// The way from the frame to a place in another island.
    private func direction(to place: Place) -> Direction? {
        func reaches(_ from: Int, _ to: Int) -> Bool {
            var seen: Set<Int> = [from], open = [from]
            while let current = open.popLast() {
                if current == to { return true }
                for step in order where step.upper.island == current {
                    // A line beyond the place the frame was at when it jumped
                    // may have been jumped over.
                    if let line = reckon(place, in: current), line > step.upper.line + rows.count { continue }
                    if let line = reckon(place, in: step.lower.island), line < step.lower.line { continue }
                    if seen.insert(step.lower.island).inserted { open.append(step.lower.island) }
                }
                for link in links {
                    for (one, two) in [(link.firstIsland, link.secondIsland), (link.secondIsland, link.firstIsland)]
                    where one == current && seen.insert(two).inserted { open.append(two) }
                }
            }
            return false
        }
        let up = reaches(place.island, island), down = reaches(island, place.island)
        if up != down { return up ? .up : .down }
        guard let origin = origins[place.island], let here = origins[island] else { return nil }
        return origin + place.line < here + top + rows.count / 2 ? .up : .down
    }

    /// About where a place of another width is in an island, by the texts that
    /// both are known to share.
    private func reckon(_ place: Place, in island: Int) -> Int? {
        func shifted(_ line: Int, _ from: ClosedRange<Int>, _ to: ClosedRange<Int>, _ ratio: Double) -> Int {
            if line < from.lowerBound { return to.lowerBound - Int((Double(from.lowerBound - line) * ratio).rounded(.up)) }
            if line > from.upperBound { return to.upperBound + Int((Double(line - from.upperBound) * ratio).rounded(.up)) }
            let part = Double(line - from.lowerBound) / Double(max(1, from.count - 1))
            return to.lowerBound + Int(part * Double(to.count - 1))
        }
        var open = [(place.island, place.line)], seen: Set<Int> = [place.island]
        while !open.isEmpty {
            let (current, line) = open.removeFirst()
            if current == island { return line }
            for link in links.reversed() {
                if link.firstIsland == current, seen.insert(link.secondIsland).inserted {
                    open.append((link.secondIsland, shifted(line, link.first, link.second, link.ratio)))
                }
                if link.secondIsland == current, seen.insert(link.firstIsland).inserted {
                    open.append((link.firstIsland, shifted(line, link.second, link.first, 1 / link.ratio)))
                }
            }
        }
        return nil
    }

    /// Forgets the numbers farthest away once there are too many.
    private mutating func prune() {
        guard lineCount > Self.lineLimit else { return }
        let goal = Self.lineLimit * 3 / 4
        for old in islands.keys.sorted() where old != island && lineCount > goal {
            for line in Array(islands[old]!.lines.keys) { setLine(line, of: old, to: nil) }
            islands[old] = nil
        }
        while lineCount > goal, let known = islands[island], known.low < known.high {
            if top - known.low > known.high - top {
                setLine(known.low, of: island, to: nil)
                islands[island]!.low += 1
            } else {
                setLine(known.high, of: island, to: nil)
                islands[island]!.high -= 1
            }
        }
    }

    // MARK: Another width

    /// The visible characters of a frame one after the other, with the row of
    /// each: what stays the same when text is wrapped again.
    private struct InkStream {
        var cells: [UInt32] = []
        var rows: [Int] = []
        /// Whether a word begins with the character.
        var begins: [Bool] = []

        mutating func append(_ text: ScreenRow, row: Int) {
            var isBlank = true
            for cell in text.cells {
                if cell != ScreenRow.blank {
                    cells.append(cell)
                    rows.append(row)
                    begins.append(isBlank)
                }
                isBlank = cell == ScreenRow.blank
            }
        }

        init(_ texts: [ScreenRow], where isIncluded: (Int) -> Bool = { _ in true }) {
            for (row, text) in texts.enumerated() where isIncluded(row) { append(text, row: row) }
        }

        /// Where a text stands that is looked for at a place and a little around it.
        func start(of text: ArraySlice<UInt32>, near place: Int) -> Int? {
            cells.withUnsafeBufferPointer { cells in
                text.withUnsafeBufferPointer { text in
                    for step in 0...48 {
                        // 0, 1, -1, 2, -2 and so on: what is drawn over a row is
                        // a few words.
                        let at = place + (step % 2 == 0 ? -step / 2 : step / 2 + 1)
                        if at >= 0 && at + text.count <= cells.count && cells[at] == text[0] && begins[at] {
                            var length = 1
                            while length < text.count && cells[at + length] == text[length] { length += 1 }
                            if length == text.count { return at }
                        }
                    }
                    return nil
                }
            }
        }

        func starts(of pattern: ArraySlice<UInt32>) -> [Int] {
            guard let first = pattern.first, cells.count >= pattern.count else { return [] }
            var found: [Int] = []
            cells.withUnsafeBufferPointer { cells in
                pattern.withUnsafeBufferPointer { pattern in
                    for start in 0...(cells.count - pattern.count) where cells[start] == first && begins[start] {
                        var length = 1
                        while length < pattern.count && cells[start + length] == pattern[length] { length += 1 }
                        if length == pattern.count { found.append(start) }
                    }
                }
            }
            return found
        }
    }

    private mutating func rewrap(_ next: [ScreenRow], _ index: [UInt64: Int], columns width: Int) {
        var old = Reflow(rows: rows, motion: motion, top: Place(island: island, line: top), kept: kept)
        for id in kept.keys {
            guard let row = kept[id]!.row else { continue }
            old.kept[id]!.surroundings = Surroundings(rows: rows, motion: motion, at: row)
        }
        // Another width before the program drew anything for the last one.
        if let reflow, !reflow.isRedrawn {
            old.rows = reflow.rows
            old.motion = reflow.motion
            old.top = reflow.top
            old.kept.merge(reflow.kept) { $1 }
        }
        columns = width
        redraw(next, index, from: old)
    }

    /// Begins anew with a frame that shows the text of an earlier one at
    /// another width.
    private mutating func redraw(_ next: [ScreenRow], _ index: [UInt64: Int], from old: Reflow) {
        // What stood by an edge stands there still, its text as long as fits.
        var seed = Array(repeating: Motion.unknown, count: next.count)
        var stood: [Int: Int] = [:]
        for isFoot in [false, true] {
            var misses = 0, unsure: [(row: Int, to: Int)] = []
            for step in 0..<min(old.rows.count, next.count) {
                let row = isFoot ? old.rows.count - 1 - step : step
                let to = isFoot ? next.count - 1 - step : step
                let text = old.rows[row]
                // Of a rule that is drawn twice it was never sure that it stood.
                // It did if something beyond it does.
                let mayStand = old.motion[row] == .stands || old.motion[row] != .scrolls && repeats(text.key)
                guard mayStand, seed[to] == .unknown else { break }
                let isSame = next[to] == text || next[to].isDrawnOver(text)
                    || next[to].isGrown(from: text) || text.isGrown(from: next[to])
                misses = isSame ? 0 : misses + 1
                if misses > 1 { break }
                guard isSame else { continue }
                unsure.append((row, to))
                guard old.motion[row] == .stands else { continue }
                for (row, to) in unsure {
                    stood[row] = to
                    seed[to] = .stands
                }
                unsure = []
                let before = isFoot ? to + 1 : to - 1
                if seed.indices.contains(before) { seed[before] = .stands }
            }
        }
        for (id, line) in old.kept where kept[id] != nil { kept[id] = line }
        var targets: [ID: Int] = [:]
        for id in kept.keys {
            guard let row = kept[id]!.row else { continue }
            if old.kept[id] == nil {
                kept[id]!.surroundings = Surroundings(rows: rows, motion: motion, at: row)
            } else if let to = stood[row], !next[to].isBlank,
                      kept[id]!.texts.contains(where: { $0.row == old.rows[row] }) {
                targets[id] = to
            }
            kept[id]!.row = nil
        }
        reflow = old
        breaks += 1
        begin(next, index, motion: seed)
        for (id, row) in targets {
            guard var line = kept[id] else { continue }
            show(&line, at: row)
            kept[id] = line
        }
    }

    /// Finds lines of the frame before a new width in this one, so that the
    /// numbers of both are known to run along the same text.
    private mutating func linkWidths(_ stream: inout InkStream?) {
        guard let old = reflow else { return }
        reflow!.frames += 1
        if old.frames > 8 { reflow = nil }
        guard !old.isLinked, old.top.island != island else { return }
        let motion = motion
        if stream == nil { stream = InkStream(rows, where: { !motion[$0].isApart }) }
        var pairs: [(from: Int, to: Int)] = []
        for row in old.rows.indices where !old.motion[row].isApart && old.rows[row].ink > 15 {
            let starts = stream!.starts(of: old.rows[row].cells.filter { $0 != ScreenRow.blank }[...])
            if starts.count == 1 { pairs.append((row, stream!.rows[starts[0]])) }
        }
        pairs = Self.inOrder(pairs)
        guard let first = pairs.first, let last = pairs.last else { return }
        let span = last.from - first.from
        links.removeAll {
            $0.firstIsland == old.top.island && $0.secondIsland == island
                || $0.secondIsland == old.top.island && $0.firstIsland == island
        }
        links.append(Link(
            first: (old.top.line + first.from)...(old.top.line + last.from), firstIsland: old.top.island,
            second: (top + first.to)...(top + last.to), secondIsland: island,
            ratio: span > 7 ? Double(max(1, last.to - first.to)) / Double(span) : 1))
        reflow?.isLinked = true
    }

    /// The visible characters of a line, from its start.
    private func pattern(of line: Kept) -> ArraySlice<UInt32> {
        line.usualText.cells.filter { $0 != ScreenRow.blank }.dropFirst(line.start)
    }

    /// Finds a line kept at another width: its characters one after the other,
    /// with those around it on both sides.
    private func locateRewrapped(_ line: Kept, _ stream: inout InkStream?) -> Int? {
        rewrappedStart(of: line, &stream).map { stream!.rows[$0] }
    }

    private func rewrappedStart(of line: Kept, _ stream: inout InkStream?) -> Int? {
        guard let around = line.surroundings else { return nil }
        let pattern = pattern(of: line)
        guard !pattern.isEmpty else { return nil }
        // A line of the text is looked for in the text, not among what stands.
        let motion = motion
        if stream == nil { stream = InkStream(rows, where: { !motion[$0].isApart }) }
        let frame = stream!
        let starts = frame.starts(of: pattern)
        guard !starts.isEmpty else { return nil }
        let known = InkStream(around.rows, where: {
            $0 == around.at || around.given || (around.motion[$0].isApart) == line.stood
        })
        guard let own = known.rows.firstIndex(of: around.at).map({ $0 + line.start }) else { return nil }
        // The rows around the line, each by where its characters begin.
        var heads: [(row: Int, at: Int)] = []
        for at in known.rows.indices where at == 0 || known.rows[at - 1] != known.rows[at] { heads.append((known.rows[at], at)) }
        guard let middle = heads.firstIndex(where: { $0.row == around.at }) else { return nil }
        let telling = heads.lazy.filter { $0.row != around.at && !repeats(around.rows[$0.row].key) }.count
        // A word or two, and a line that repeats, stand in many places: the lines
        // right beside have to agree, and more of them.
        let isCommon = pattern.count < 16 || repeats(line.usualText.key)
        var best: (start: Int, agree: Int, differ: Int)?
        var second = 0
        for start in starts {
            var agree = 0, differ = 0, isBeside = true
            for step in [-1, 1] {
                // How far off the last row was: something drawn over a row adds
                // characters or takes some.
                var drift = 0
                var index = middle + step
                while heads.indices.contains(index) {
                    let head = heads[index]
                    let end = index + 1 < heads.count ? heads[index + 1].at : known.cells.count
                    let text = known.cells[head.at..<end]
                    index += step
                    let expected = start + head.at - own + drift
                    guard expected >= 0, expected + text.count <= frame.cells.count else { continue }
                    if let found = frame.start(of: text, near: expected) {
                        drift += found - expected
                        if !repeats(around.rows[head.row].key) { agree += 1 }
                    } else {
                        differ += 1
                        if index == middle + 2 * step { isBeside = false }
                    }
                }
            }
            if isCommon && !isBeside { continue }
            if best == nil || agree - 2 * differ > best!.agree - 2 * best!.differ {
                second = best?.agree ?? 0
                best = (start, agree, differ)
            } else {
                second = max(second, agree)
            }
        }
        guard let best, best.agree >= 2 * second else { return nil }
        // Text that is like no other, and stands here once, needs little beside it.
        if pattern.count >= 2 * Self.tellingInk, !isCommon, starts.count == 1, best.agree > 0 || best.differ == 0 {
            return best.start
        }
        if around.given { return best.agree >= max(1, min(2, heads.count - 1)) ? best.start : nil }
        // Fewer will do where they are the better part of what is known.
        return best.agree >= (isCommon ? Self.firm * 3 / 2 : Self.firm) + 2 * best.differ
            || !isCommon && best.agree > 2 && best.differ == 0 && best.agree * 2 >= telling ? best.start : nil
    }

    /// Takes the text a line has at the new width.
    private mutating func rebase(_ line: inout Kept, at row: Int, _ stream: inout InkStream?) {
        if line.columns == nil, line.texts.contains(where: { $0.row == rows[row] }) { return }
        if let place = line.place, let columns = line.columns, let text = line.texts.last?.row {
            line.others.removeAll { $0.columns == columns }
            line.others.append(Seen(place: place, columns: columns, text: text, start: line.start))
            if line.others.count > 4 { line.others.removeFirst() }
        }
        if let seen = line.others.first(where: { $0.columns == columns && $0.text == rows[row] }) {
            line.start = seen.start
            line.texts = [(rows[row], 0)]
            return
        }
        guard let start = rewrappedStart(of: line, &stream) else { return }
        line.start = start - stream!.rows.firstIndex(of: row)!
        line.texts = [(rows[row], 0)]
    }
}

#endif // !SWIFTTERM_EMBEDDED
