import Foundation

/// One key of the row above the on-screen keyboard: what it shows, what VoiceOver calls it and what it types.
///
/// ``edit(selected:before:)`` works on plain strings, so it's tested without rendering an editor.
struct RubyKey: Identifiable {
    /// What a key does to the text and the cursor.
    enum Action: Equatable {
        /// Types the text in place of the selection.
        case text(String)
        /// Puts the cursor between two delimiters, or wraps the selected text in them.
        case pair(String, String)
        /// Types a `do ... end` block, with the selected text or an empty line as its body.
        case block
    }

    /// The key's face, unless ``systemImage`` replaces it.
    let label: String
    let accessibilityLabel: String
    let action: Action
    var systemImage: String?

    var id: String { accessibilityLabel }

    /// One indentation step.
    private static let indentation = "  "

    /// The row's keys, in the order they're shown.
    static let all: [RubyKey] = [
        RubyKey(
            label: "Tab", accessibilityLabel: "Tab", action: .text(indentation),
            systemImage: "arrow.right.to.line"),
        RubyKey(label: "|", accessibilityLabel: "Pipe", action: .text("|")),
        RubyKey(label: ":", accessibilityLabel: "Colon", action: .text(":")),
        RubyKey(label: "\"", accessibilityLabel: "Double Quote", action: .text("\"")),
        RubyKey(label: "'", accessibilityLabel: "Single Quote", action: .text("'")),
        RubyKey(label: "{}", accessibilityLabel: "Braces", action: .pair("{", "}")),
        RubyKey(label: "[]", accessibilityLabel: "Brackets", action: .pair("[", "]")),
        RubyKey(label: "()", accessibilityLabel: "Parentheses", action: .pair("(", ")")),
        RubyKey(
            label: "#{}", accessibilityLabel: "String Interpolation", action: .pair("#{", "}")),
        RubyKey(label: "do … end", accessibilityLabel: "Do End Block", action: .block),
        RubyKey(label: "_", accessibilityLabel: "Underscore", action: .text("_")),
        RubyKey(label: "&", accessibilityLabel: "Ampersand", action: .text("&")),
        RubyKey(label: "=", accessibilityLabel: "Equals", action: .text("=")),
    ]

    /// What pressing the key does to the text: the replacement for the selected text, and what's selected inside it afterwards, in UTF-16 units as UIKit counts them. An empty selection is the cursor.
    struct Edit: Equatable {
        let replacement: String
        let selection: Range<Int>
    }

    /// The edit for pressing the key while `selected` is selected, or empty for a cursor. `before` is the text in front of it. Text that gets wrapped stays selected.
    func edit(selected: String, before: String) -> Edit {
        switch action {
        case .text(let text):
            return Self.edit(opening: text, body: "", closing: "")
        case .pair(let open, let close):
            return Self.edit(opening: open, body: selected, closing: close)
        case .block:
            let line = before.suffix(while: { !$0.isNewline })
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            // `5.times` directly followed by `do` would be one word.
            let space = line.last.map { !$0.isWhitespace } == true ? " " : ""
            return Self.edit(
                opening: "\(space)do\n\(indent)\(Self.indentation)",
                body: selected.replacing("\n", with: "\n" + Self.indentation),
                closing: "\n\(indent)end")
        }
    }

    /// Puts `body` between two pieces and selects it.
    private static func edit(opening: String, body: String, closing: String) -> Edit {
        let start = opening.utf16.count
        return Edit(
            replacement: opening + body + closing, selection: start..<(start + body.utf16.count))
    }
}

extension StringProtocol {
    /// The longest part at the end whose characters all satisfy `predicate`.
    fileprivate func suffix(while predicate: (Character) -> Bool) -> SubSequence {
        guard let last = lastIndex(where: { !predicate($0) }) else { return self[...] }
        return self[index(after: last)...]
    }
}
