import Foundation

/// The outcome of running a script through ``RubyRuntime/run(_:)``: the captured
/// `STDOUT` and `STDERR`, the last expression's `to_s`, and the Ruby exception
/// message if the script raised.
///
/// A plain `Sendable` value type: all members are `String`/`String?`, so it's
/// safe to pass across actors even though ``RubyRuntime`` itself is
/// `@MainActor`-isolated. The console view holds one of these in `@State`.
///
/// `backtrace` is empty on a clean run, and also on a non-exception
/// control-flow failure (a top-level `return`/`break`/`throw`), since
/// neither has an exception object to read frames from.
nonisolated struct RunResult: Sendable {
    /// Everything the script wrote to `$stdout` (`puts`, `print`, `$>.write`).
    var stdout: String

    /// Everything the script wrote to `$stderr` (`warn`, `$stderr.puts`, ...).
    var stderr: String

    /// The `to_s` of the last evaluated expression, mirroring what
    /// ``RubyRuntime/evaluate(_:)`` returns. Empty for scripts that end in a
    /// raise or that only call `puts` (whose last expression is `nil`).
    var result: String

    /// The Ruby exception's `to_s` when the script raised; `nil` on a clean run.
    /// Still populated when ``wasCancelled`` is `true`: a cancelled run is a
    /// failed run that happens to have a known cause, and whatever the script
    /// printed to `$stdout` before the cancellation is still in ``stdout``.
    var errorMessage: String?

    /// The raised exception's `backtrace`, one frame per element. Empty on a
    /// clean run and on non-exception control-flow failures; see the type's
    /// doc comment.
    var backtrace: [String] = []

    /// `true` when the run was stopped by its
    /// ``RubyRuntime/runCancellable(_:input:)`` task being cancelled, rather
    /// than raising or completing on its own. Also `true` for a run cancelled
    /// while still queued, which never evaluated anything.
    var wasCancelled: Bool = false

    /// `true` when the script printed more than
    /// ``RubyRuntime/capturedOutputByteLimit`` bytes to `$stdout`, so
    /// ``stdout`` holds only the first part.
    var stdoutTruncated: Bool = false

    /// The `$stderr` counterpart of ``stdoutTruncated``.
    var stderrTruncated: Bool = false

    /// `true` when the script raised. Convenience for the view layer.
    var hasError: Bool { errorMessage != nil }

    /// How long the user-code eval took: not VM boot, not the `StringIO`
    /// capture setup, not input setup/teardown. That's the number the user
    /// can actually affect by editing their script, and it stays consistent
    /// run to run within a session, unlike a total-wall-clock figure.
    ///
    /// The tradeoff: the first run of an app session pays several seconds of
    /// VM boot (`require 'openssl'`, gem paths, the native bridge) that this
    /// number doesn't include, so it can look surprisingly small to someone
    /// who doesn't know that's deliberate.
    var duration: TimeInterval = 0

    /// The moment ``RubyRuntime/run(_:input:)`` finished the user-code eval.
    var finishedAt: Date = .now

    /// The widget layout the script presented with `WidgetUI.new { ... }.present`, as the JSON ``WidgetLayout/decode(json:)`` reads, or `nil` if it presented nothing. Captured in the same VM job as the run, so concurrent runs can't see each other's layouts.
    var presentedLayoutJSON: String?

    /// Whether the script read `WidgetUI.family`, meaning its layout was drawn for one size and should be built again, not just redrawn, for another.
    var readWidgetFamily: Bool = false

    /// The output before secrets were masked, or `nil` if nothing was masked or the caller didn't ask to keep it. Only the console asks. In memory only: never write it to disk or a log.
    var unmasked: UnmaskedOutput?

    /// This result with its secrets readable, or unchanged when ``unmasked`` is `nil`.
    var revealingSecrets: RunResult {
        guard let unmasked else { return self }
        var revealed = self
        revealed.stdout = unmasked.stdout
        revealed.stderr = unmasked.stderr
        revealed.result = unmasked.result
        revealed.errorMessage = unmasked.errorMessage
        revealed.backtrace = unmasked.backtrace
        return revealed
    }
}

/// The original text of a run whose ``RunResult`` had secrets masked. Its description and mirror are empty of content, so printing or dumping a result doesn't reveal the secrets.
nonisolated struct UnmaskedOutput: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// Tells one run's output from another's, so revealing one run never carries over to the next.
    let id = UUID()
    let stdout: String
    let stderr: String
    let result: String
    let errorMessage: String?
    let backtrace: [String]

    /// Copies the text of `original`, taken before masking.
    init(_ original: RunResult) {
        stdout = original.stdout
        stderr = original.stderr
        result = original.result
        errorMessage = original.errorMessage
        backtrace = original.backtrace
    }

    var description: String { "UnmaskedOutput(hidden)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}
