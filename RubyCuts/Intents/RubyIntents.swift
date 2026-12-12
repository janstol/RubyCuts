import AppIntents
import Foundation

/// Text-input options used at each text `@Parameter` below: multiline, with
/// autocorrect / smart quotes / smart dashes / auto-capitalization all off.
/// Shortcuts' defaults (smart quotes, sentence capitalization, autocorrect)
/// would silently mangle Ruby source or piped data, e.g. turning `'hi'` into
/// `'hi'` with curly quotes, which is a syntax error in Ruby. Inlined at each
/// `@Parameter` (rather than shared via a `let`) because the App Intents
/// metadata extractor parses each `@Parameter`'s arguments at compile time and
/// requires a direct `String.IntentInputOptions` initializer call.

/// The error surfaced in Shortcuts when a "Run ..." Ruby intent fails. Conforms
/// to `CustomLocalizedStringResourceConvertible`, which is the protocol the App
/// Intents failure UI actually reads, so a failed run
/// reports *what Ruby said*, not "an error occurred" / the error's type name.
///
/// `CustomStringConvertible` alone turned out not to be enough: Shortcuts
/// rendered "The operation couldn't be completed. (RubyCuts.RubyRunError
/// error 1.)", the generic `NSError` fallback, because the failure sheet
/// looks up `localizedStringResource`, not `description`. Keeping
/// `description` too, for non-Shortcuts contexts (logs, the test assertions,
/// `po` in the debugger) where `CustomStringConvertible` is what's printed.
///
/// `localizedStringResource` interpolates the runtime message rather than
/// passing it as a key: `LocalizedStringResource(message)` would be a
/// `LocalizationValue` literal (a *key to look up*), but a `String` variable
/// can't be one, so the string-interpolation form `"\(message)"` carries it
/// through as a `%@` substitution whose resolved value is the message text
/// itself, no localization table involved.
struct RubyRunError: Error, CustomLocalizedStringResourceConvertible, CustomStringConvertible {
    /// The Ruby-side message: the exception `to_s` (when the script raised)
    /// and/or the captured `$stderr` text, joined so the failure shows
    /// everything that went wrong in one string.
    let message: String

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource("\(message)")
    }

    var description: String { message }
}

/// The intents' output/error contract as a pure decision over a ``RunResult``:
/// a clean run (no exception, empty `$stderr`) returns its captured `$stdout`;
/// anything else (a raise *or* a populated `$stderr`) fails with a
/// ``RubyRunError`` combining the message and stderr.
///
/// Pure on purpose, no VM, no I/O, so the contract is unit-testable without
/// booting CRuby. ``runToOutput(_:)`` is the only side-effectful caller; this
/// function is the seam.
///
/// The rule "populated STDERR fails the run" matches the console's read of a
/// run (a crash or anything on STDERR fails, with the Ruby trace): a script that
/// only `warn`s or writes `$stderr` but doesn't raise still fails the intent,
/// because downstream Shortcut actions shouldn't consume a stream the script
/// itself flagged as an error.
///
/// Output cut off at ``RubyRuntime/capturedOutputByteLimit`` fails too:
/// handing the next action a silently partial result would be worse than
/// stopping the Shortcut with a reason.
nonisolated func output(from result: RunResult) -> Result<String, RubyRunError> {
    if !result.stderr.isEmpty || result.hasError {
        return .failure(RubyRunError(message: combinedMessage(result)))
    }
    if result.stdoutTruncated {
        let limit = ByteCountFormatter.string(
            fromByteCount: Int64(RubyRuntime.capturedOutputByteLimit), countStyle: .memory)
        let message = "The script's output is larger than \(limit), so it was cut off."
        return .failure(RubyRunError(message: message))
    }
    return .success(result.stdout)
}

/// Joins a ``RunResult``'s error message, backtrace, and stderr into a single
/// failure string, skipping whichever parts are empty so the output isn't
/// padded with blank lines. Order is error message first (the headline), then
/// the backtrace (the frames that raise came from), then stderr (the context
/// around it).
nonisolated private func combinedMessage(_ result: RunResult) -> String {
    var parts: [String] = []
    if let message = result.errorMessage, !message.isEmpty {
        parts.append(message)
    }
    if !result.backtrace.isEmpty {
        parts.append(result.backtrace.joined(separator: "\n"))
    }
    if !result.stderr.isEmpty {
        parts.append(result.stderr)
    }
    return parts.joined(separator: "\n")
}

/// Runs `source` through the embedded VM and applies the output/error
/// contract (see ``output(from:)``). Returns the captured `$stdout` for the
/// next Shortcut action to consume, or throws a ``RubyRunError`` describing the
/// failure.
///
/// `input` carries the ARGV/STDIN/ENV a Shortcut forwarded in; it defaults to
/// ``RunInput/empty`` so callers that don't pass input (the existing test paths)
/// stay on the no-input run. The pure ``output(from:)`` contract is unchanged,
/// so `IntentOutputTests` is unaffected; this is the only side-effectful
/// caller.
///
/// `async` because ``RubyRuntime/shared`` runs on its own dedicated thread
/// (see its doc comment), not whichever actor calls in. Both `perform()`
/// call sites already `await` here, so nothing about the Shortcuts contract
/// changes.
///
/// Runs through ``RubyRuntime/runCancellable(_:input:)`` rather than `run`
/// directly, so a Shortcut cancelled mid-run (from the Shortcuts UI, or the
/// system reclaiming a background extension) cancels this `Task` and trips
/// the VM's cancellation hook. A cancelled run comes back from
/// `runCancellable` as an ordinary ``RunResult`` with `wasCancelled` set and
/// `errorMessage` populated, so it surfaces as a normal ``RubyRunError``
/// through the existing ``output(from:)`` contract: no change to that
/// function, and `IntentOutputTests` is unaffected.
func runToOutput(
    _ source: String, input: RunInput = .empty, inline: Bool = false
) async throws -> String {
    let result = await RubyRuntime.shared.runCancellable(source, input: input, inline: inline)
    return try output(from: result).get()
}

/// "Run Inline Ruby": runs a multiline Ruby code string and returns its
/// `$stdout` to the next Shortcut action. Fails (throws ``RubyRunError``) when
/// the code raises or writes to `$stderr`, surfacing the Ruby message in the
/// Shortcuts failure UI.
///
/// The three input parameters are all optional with empty defaults, so a simple
/// `puts "hi"` isn't cluttered with required fields: ARGV/STDIN/Environment
/// are filled only when the script reads input. ARGV is a Shortcuts List of
/// strings (each becomes one `ARGV` element); STDIN is a string piped from a
/// previous action (fed to `$stdin`); Environment is a `KEY=value`-per-line
/// text field parsed by ``parseEnv(_:)`` into `ENV` entries.
struct RunInlineRubyIntent: AppIntent {
    @Parameter(
        title: "ARGV",
        description: "One ARGV element per list entry. e.g. two entries make ARGV[0] and ARGV[1].",
        default: []
    )
    var argv: [String]

    @Parameter(
        title: "STDIN",
        description: "Text piped from the previous action. Read it in Ruby with $stdin.read.",
        default: "",
        inputOptions: String.IntentInputOptions(
            capitalizationType: .none,
            multiline: true,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        )
    )
    var stdin: String

    @Parameter(
        title: "Environment",
        description: "One KEY=value per line. Example: TOKEN=secret sets ENV[\"TOKEN\"].",
        default: "",
        inputOptions: String.IntentInputOptions(
            capitalizationType: .none,
            multiline: true,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        )
    )
    var env: String

    // Code is declared last so Shortcuts renders the input fields above it and
    // the (multiline) code editor below. The script is the main payload, so it
    // gets the large field under the smaller inputs.
    @Parameter(
        title: "Code",
        description: "Ruby to run, e.g. puts ARGV[0] or puts $stdin.read.",
        inputOptions: String.IntentInputOptions(
            capitalizationType: .none,
            multiline: true,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        )
    )
    var code: String

    static let title: LocalizedStringResource = "Run Inline Ruby"

    static var description: IntentDescription? {
        IntentDescription(
            "Asks before each run. Running inline code disables script access to secrets in the app until you quit and reopen RubyCuts."
        )
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // The system can speak this prompt. Keep source and input values out of it.
        try await requestConfirmation(
            dialog:
                "Run inline Ruby? This code can change saved scripts and send data over the network. Only continue if you trust this Shortcut. Script access to secrets in the app will stop until you quit and reopen RubyCuts."
        )
        let input = RunInput(argv: argv, stdin: stdin, env: parseEnv(env))
        return .result(value: try await runToOutput(code, input: input, inline: true))
    }
}

/// "Run Ruby Script": runs a script chosen from the stored scripts in
/// ``ScriptStorage/current()`` and returns its `$stdout`. Fails (throws
/// ``RubyRunError``) when the script can't be read, raises, or writes to
/// `$stderr`.
///
/// The script is picked through ``ScriptEntity``'s picker, so the user selects
/// a saved script by name rather than typing a path. A stored Shortcut holds the
/// script's file name as its id, resolved against the current store at run
/// time, so the same Shortcut works on every device. If that script has since
/// been renamed or deleted the read throws and the intent fails, acceptable
/// for V1.
struct RunRubyScriptIntent: AppIntent {
    @Parameter(
        title: "Script",
        description: "A saved Ruby script from your library."
    )
    var script: ScriptEntity

    @Parameter(
        title: "ARGV",
        description: "One ARGV element per list entry. e.g. two entries make ARGV[0] and ARGV[1].",
        default: []
    )
    var argv: [String]

    @Parameter(
        title: "STDIN",
        description: "Text piped from the previous action. Read it in Ruby with $stdin.read.",
        default: "",
        inputOptions: String.IntentInputOptions(
            capitalizationType: .none,
            multiline: true,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        )
    )
    var stdin: String

    @Parameter(
        title: "Environment",
        description: "One KEY=value per line. Example: TOKEN=secret sets ENV[\"TOKEN\"].",
        default: "",
        inputOptions: String.IntentInputOptions(
            capitalizationType: .none,
            multiline: true,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        )
    )
    var env: String

    static let title: LocalizedStringResource = "Run Ruby Script"

    static var description: IntentDescription? {
        IntentDescription("Runs a saved Ruby script and returns its output to the next action.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = await ScriptStorage.current()
        guard let resolved = script.script(in: store) else {
            throw RubyRunError(message: "script not found")
        }
        let source = try await store.loadSource(of: resolved)
        let input = RunInput(argv: argv, stdin: stdin, env: parseEnv(env))
        return .result(value: try await runToOutput(source, input: input))
    }
}
