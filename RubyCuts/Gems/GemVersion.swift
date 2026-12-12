import Foundation

/// RubyGems versions used in dependency requirements can include prerelease bounds even though the resolver only installs stable versions.
struct GemVersion: Comparable, Sendable, CustomStringConvertible {
    nonisolated enum Segment: Comparable, Sendable {
        case number(Int)
        case text(String)

        nonisolated static func < (lhs: Segment, rhs: Segment) -> Bool {
            switch (lhs, rhs) {
            case (.number(let l), .number(let r)): return l < r
            case (.text(let l), .text(let r)): return l < r
            case (.number, .text): return false
            case (.text, .number): return true
            }
        }
    }

    /// The original string, unmodified: what gets sent back to the
    /// RubyGems API and written into ``InstalledGem`` directory names.
    nonisolated let raw: String

    /// Keep the numeric precision for pessimistic requirements. For example, 2.0.rc1 and 2.0.0.rc1 compare equal but have different upper bounds.
    nonisolated fileprivate let release: [Int]
    nonisolated private let canonical: [Segment]

    nonisolated init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = /[0-9]+(?:\.[0-9A-Za-z]+)*(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/
        guard trimmed.wholeMatch(of: pattern) != nil else {
            return nil
        }

        let normalized = trimmed.replacingOccurrences(of: "-", with: ".pre.")
        var numbers: [Int] = []
        var suffix: [Segment] = []
        for match in normalized.matches(of: /[0-9]+|[A-Za-z]+/) {
            let part = match.output
            if part.first?.isNumber == true {
                guard let number = Int(part) else { return nil }
                if suffix.isEmpty {
                    numbers.append(number)
                } else {
                    suffix.append(.number(number))
                }
            } else {
                suffix.append(.text(String(part)))
            }
        }

        raw = trimmed
        release = numbers
        while numbers.last == 0 { numbers.removeLast() }
        while suffix.last == .number(0) { suffix.removeLast() }
        canonical = numbers.map(Segment.number) + suffix
    }

    nonisolated var description: String { raw }

    nonisolated static func < (lhs: GemVersion, rhs: GemVersion) -> Bool {
        for index in 0..<max(lhs.canonical.count, rhs.canonical.count) {
            let left = index < lhs.canonical.count ? lhs.canonical[index] : .number(0)
            let right = index < rhs.canonical.count ? rhs.canonical[index] : .number(0)
            if left != right { return left < right }
        }
        return false
    }

    nonisolated static func == (lhs: GemVersion, rhs: GemVersion) -> Bool {
        lhs.canonical == rhs.canonical
    }
}

/// A RubyGems version constraint: either a single clause (`">= 1.0.0"`,
/// `"~> 0.5"`) or a comma-separated list of them (`">= 1.0, < 2.0"`),
/// matching `Gem::Requirement`'s syntax.
///
/// Opted out of MainActor-by-default isolation, matching ``GemVersion``.
struct GemRequirement: Sendable, CustomStringConvertible {
    nonisolated enum Operator: String, Sendable {
        case greaterThanOrEqual = ">="
        case lessThanOrEqual = "<="
        case notEqual = "!="
        case pessimistic = "~>"
        case greaterThan = ">"
        case lessThan = "<"
        case equal = "="

        /// Every recognized prefix, checked in this order so `">="` matches
        /// before the shorter `">"` does.
        nonisolated static let byLongestPrefixFirst: [Operator] = [
            .greaterThanOrEqual, .lessThanOrEqual, .notEqual, .pessimistic,
            .greaterThan, .lessThan, .equal,
        ]
    }

    nonisolated struct Clause: Sendable {
        nonisolated let op: Operator
        nonisolated let version: GemVersion

        /// RubyGems compares the candidate's numeric release against the bumped release of the constraint.
        private let upperBound: [Int]?

        nonisolated init?(op: Operator, version: GemVersion) {
            self.op = op
            self.version = version
            guard op == .pessimistic else {
                upperBound = nil
                return
            }
            var bound = version.release
            if bound.count > 1 { bound.removeLast() }
            guard let last = bound.popLast(), last < Int.max else { return nil }
            bound.append(last + 1)
            upperBound = bound
        }

        nonisolated func satisfied(by candidate: GemVersion) -> Bool {
            switch op {
            case .greaterThanOrEqual: return candidate >= version
            case .lessThanOrEqual: return candidate <= version
            case .greaterThan: return candidate > version
            case .lessThan: return candidate < version
            case .equal: return candidate == version
            case .notEqual: return candidate != version
            case .pessimistic:
                guard let upperBound else { return false }
                return candidate >= version
                    && candidate.release.lexicographicallyPrecedes(upperBound)
            }
        }
    }

    /// The original string, trimmed: what ``description`` returns, so an
    /// error message can name the exact constraint a caller passed.
    nonisolated let raw: String

    nonisolated let clauses: [Clause]

    nonisolated init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty else { return nil }
        var parsed: [Clause] = []
        for part in parts {
            guard let clause = Self.parseClause(part) else { return nil }
            parsed.append(clause)
        }
        self.raw = trimmed
        self.clauses = parsed
    }

    nonisolated var description: String { raw }

    /// Whether `version` satisfies every clause in this requirement.
    nonisolated func satisfied(by version: GemVersion) -> Bool {
        clauses.allSatisfy { $0.satisfied(by: version) }
    }

    nonisolated private static func parseClause(_ string: String) -> Clause? {
        for op in Operator.byLongestPrefixFirst where string.hasPrefix(op.rawValue) {
            let versionString = string.dropFirst(op.rawValue.count)
                .trimmingCharacters(in: .whitespaces)
            guard let version = GemVersion(versionString) else { return nil }
            return Clause(op: op, version: version)
        }
        // No operator prefix means an implicit "=", matching Gem::Requirement.
        guard let version = GemVersion(string) else { return nil }
        return Clause(op: .equal, version: version)
    }
}
