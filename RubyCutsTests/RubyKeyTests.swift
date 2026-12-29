@testable import RubyCuts
import Testing

// Main-actor isolated because the app target's types are by default.
@MainActor
struct RubyKeyTests {
    /// Applies a key to `source`, where `‹` and `›` mark the selection or a single `‸` the cursor, and returns the result marked the same way.
    private func press(_ name: String, in source: String) throws -> String {
        let key = try #require(RubyKey.all.first { $0.accessibilityLabel == name })
        let start = try #require(source.firstIndex { "‹‸".contains($0) })
        let before = String(source[..<start])
        let rest = source[source.index(after: start)...]
        let parts = rest.split(separator: "›", omittingEmptySubsequences: false).map(String.init)
        let selected = parts.count == 2 ? parts[0] : ""
        let after = parts[parts.count - 1]

        let edit = key.edit(selected: selected, before: before)
        let units = Array(edit.replacement.utf16)
        let pieces = [
            units[..<edit.selection.lowerBound], units[edit.selection],
            units[edit.selection.upperBound...],
        ].map { String(decoding: $0, as: UTF16.self) }
        let marked =
            edit.selection.isEmpty
            ? "\(pieces[0])‸\(pieces[2])" : "\(pieces[0])‹\(pieces[1])›\(pieces[2])"
        return before + marked + after
    }

    @Test(arguments: [
        ("‸", "|‸"),
        ("‸ab", "|‸ab"),
        ("a‸b", "a|‸b"),
        ("ab‸", "ab|‸"),
        ("a‹b›c", "a|‸c"),
        ("# 👩‍👩‍👧 kůň é‸ x", "# 👩‍👩‍👧 kůň é|‸ x"),
    ])
    func textIsTypedAtTheCursor(marked: String, expected: String) throws {
        #expect(try press("Pipe", in: marked) == expected)
    }

    @Test func tabTypesTwoSpaces() throws {
        #expect(try press("Tab", in: "x\n‸y") == "x\n  ‸y")
    }

    @Test(arguments: [
        ("Braces", "a ‸", "a {‸}"),
        ("Brackets", "x = ‸\ny", "x = [‸]\ny"),
        ("Parentheses", "puts‹ 1›", "puts(‹ 1›)"),
        ("String Interpolation", "\"👋 ‹name›!\"", "\"👋 #{‹name›}!\""),
        ("String Interpolation", "\"č‸\"", "\"č#{‸}\""),
    ])
    func pairsSurroundTheCursorOrTheSelection(
        name: String, marked: String, expected: String
    ) throws {
        #expect(try press(name, in: marked) == expected)
    }

    @Test(arguments: [
        ("5.times ‸", "5.times do\n  ‸\nend"),
        ("5.times‸", "5.times do\n  ‸\nend"),
        ("‸", "do\n  ‸\nend"),
        ("def x\n  é.each ‸\nend", "def x\n  é.each do\n    ‸\n  end\nend"),
        ("\tloop ‸", "\tloop do\n\t  ‸\n\tend"),
        ("[1].each ‹👋é›", "[1].each do\n  ‹👋é›\nend"),
        ("  ‹a\n  b›", "  do\n    ‹a\n    b›\n  end"),
    ])
    func blockKeepsTheIndentation(marked: String, expected: String) throws {
        #expect(try press("Do End Block", in: marked) == expected)
    }

    @Test func keysHaveUniqueNames() {
        #expect(Set(RubyKey.all.map(\.id)).count == RubyKey.all.count)
    }
}
