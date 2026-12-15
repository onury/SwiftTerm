//
//  ScreenLineRecognitionTests.swift
//  SwiftTermTests
//

import Testing

@testable import SwiftTerm

/// Lines that a program left and came back to with its text changed around
/// them: output folded or opened, lines written below, a prompt pinned on top.
@Suite struct ScreenLineRecognitionTests {
    private static let story: [String] = {
        let nouns = ["parser", "window", "river", "folder", "button", "engine", "letter", "garden", "signal", "mirror", "ladder"]
        let verbs = ["keeps", "moves", "draws", "finds", "reads", "holds", "opens", "counts", "joins", "drops", "turns", "marks", "sends"]
        return (0..<400).map { "\($0 % 2 == 0 ? "The" : "One") \(nouns[$0 % 11]) \(verbs[$0 % 13]) the \(nouns[($0 * 7 + 3) % 11]) on page \($0)" }
    }()
    private static let foot = ["", "--------", "> ", "--------", "ready"]

    private struct Screen {
        var follower = ScreenLineFollower()
        var columns = 80
        var rows: [String] = []

        /// Shows `text` from a line on, under a pinned row if there is one.
        mutating func show(_ text: [String], from top: Int, pinned: String? = nil, height: Int = 24) {
            rows = (pinned.map { [$0] } ?? []) + text[top..<min(text.count, top + height - (pinned == nil ? 0 : 1))] + ScreenLineRecognitionTests.foot
            follower.observe(rows.map { ScreenRow($0) }, columns: columns)
        }

        func text(of id: ScreenLineFollower.ID) -> String? { follower.row(of: id).map { rows[$0] } }
    }

    /// Scrolled away line by line, the text above it folded and more written
    /// below, then met again after a jump.
    @Test func aLineIsMetAgainWhereTheTextAroundItChanged() throws {
        var text = Self.story
        var screen = Screen()
        screen.show(text, from: 100)
        let kept = screen.follower.keep(row: 12)
        let id = try #require(kept)
        let line = text[112]
        for top in stride(from: 99, through: 60, by: -1) { screen.show(text, from: top) }
        #expect(screen.text(of: id) == nil)
        text.replaceSubrange(105..<109, with: ["... 4 lines folded"])
        text.insert(contentsOf: ["> do the next one", "", "On it."], at: 112)
        screen.show(text, from: 300)
        screen.show(text, from: 96)
        #expect(screen.text(of: id) == line)
    }

    /// A prompt that the program pins on the first row while its answer
    /// scrolls is one line of the text, not one that repeats.
    @Test func aPromptIsMetAgainAfterItWasPinned() throws {
        var text = Self.story
        text[100] = "> please look at the garden behind the window again"
        var screen = Screen()
        screen.show(text, from: 90)
        let kept = screen.follower.keep(row: 10)
        let id = try #require(kept)
        for top in 91...100 { screen.show(text, from: top) }
        for top in 101...160 { screen.show(text, from: top, pinned: text[100]) }
        screen.show(text, from: 300, pinned: "> another prompt much later in the text")
        screen.show(text, from: 92)
        #expect(screen.text(of: id) == text[100])
        #expect(screen.follower.row(of: id) == 8)
    }

    /// The pinned copy itself kept: its line is found in the text.
    @Test func aPinnedCopyLeadsToItsLine() throws {
        var text = Self.story
        text[100] = "> please look at the garden behind the window again"
        var screen = Screen()
        for top in 150...160 { screen.show(text, from: top, pinned: text[100]) }
        let kept = screen.follower.keep(row: 0)
        let id = try #require(kept)
        screen.show(text, from: 300, pinned: "> another prompt much later in the text")
        #expect(screen.text(of: id) == nil)
        #expect(screen.follower.whereabouts(of: id) == .toward(.up))
        screen.show(text, from: 92)
        #expect(screen.follower.row(of: id) == 8)
    }

    /// Kept at one width and met at another, where the lines beside it wrap
    /// otherwise.
    @Test func aLineLikeNoOtherIsMetAgainAtAnotherWidth() throws {
        var screen = Screen()
        screen.show(Self.story, from: 100)
        let kept = screen.follower.keep(row: 12)
        let id = try #require(kept)
        for top in stride(from: 99, through: 40, by: -1) { screen.show(Self.story, from: top) }
        func wrapped(_ width: Int) -> [String] {
            Self.story.flatMap { line -> [String] in
                line.count <= width ? [line] : [String(line.prefix(width)), String(line.dropFirst(width))]
            }
        }
        let narrow = wrapped(36)
        screen.columns = 36
        screen.show(narrow, from: 300)
        let at = try #require(narrow.firstIndex { Self.story[112].hasPrefix($0) && $0.count > 20 })
        screen.show(narrow, from: at - 9)
        #expect(screen.follower.row(of: id) == 9)
    }

    /// Kept while something was drawn over its end.
    @Test func aLineKeptUnderAnOverlayIsMetAgainWithoutIt() throws {
        var text = Self.story
        let line = text[112]
        var screen = Screen()
        text[112] = String(line.prefix(26)) + " [ more below ]"
        screen.show(text, from: 100)
        let kept = screen.follower.keep(row: 12)
        let id = try #require(kept)
        text[112] = line
        for top in stride(from: 70, through: 60, by: -1) { screen.show(text, from: top) }
        screen.show(text, from: 98)
        #expect(screen.text(of: id) == line)
    }

    /// A passage quoted later is not the line, though it reads the same.
    @Test func aQuotedLineIsNotTakenForIt() throws {
        var text = Self.story
        text[250] = text[112]
        var screen = Screen()
        screen.show(text, from: 100)
        let kept = screen.follower.keep(row: 12)
        let id = try #require(kept)
        screen.show(text, from: 240)
        #expect(screen.follower.row(of: id) == nil)
    }
}
