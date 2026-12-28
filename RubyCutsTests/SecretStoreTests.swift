import Foundation
@testable import RubyCuts
import Security
import Testing

struct SecretStoreTests {
    private let store = SecretStore(service: "RubyCutsTests.\(UUID())", synchronizable: false)

    @Test func productionQuery() throws {
        let query = try SecretStore.shared.query()
        #expect(query[kSecAttrSynchronizable as String] as? Bool == true)
        let group = try #require(query[kSecAttrAccessGroup as String] as? String)
        let identifier = try #require(Bundle.main.bundleIdentifier)
        #expect(group.hasSuffix(".\(identifier).secrets"))
    }

    @Test func lifecycle() throws {
        defer { try? store.delete("TOKEN") }
        #expect(try store.names().isEmpty)
        try store.save("first", as: "TOKEN", replacing: false)
        #expect(throws: SecretStore.Failure.self) {
            try store.save("second", as: "TOKEN", replacing: false)
        }
        #expect(try store.read("TOKEN") == "first")
        try store.save("  ž\n ", as: "TOKEN")
        #expect(try store.names() == ["TOKEN"])
        #expect(try store.read("TOKEN") == "  ž\n ")
        try store.delete("TOKEN")
        #expect(try store.read("TOKEN") == nil)
    }

    @MainActor
    @Test(arguments: [("", false), ("12345", true), ("123456", false)])
    func shortValueHint(value: String, isShown: Bool) {
        #expect(SecretsView.showsShortValueHint(for: value) == isShown)
    }
}

/// Pure-value tests for keeping the output from before masking: no VM, no Keychain.
@MainActor
struct UnmaskedOutputTests {
    private let secret = "test-token"

    private func redacted(
        _ original: RunResult, preserveShortcutOutput: Bool = false, keepsUnmasked: Bool = true
    ) -> RunResult {
        var result = original
        let redactor = SecretRedactor()
        redactor.record(secret)
        redactor.redact(
            &result, preserveShortcutOutput: preserveShortcutOutput, keepsUnmasked: keepsUnmasked)
        return result
    }

    private var failed: RunResult {
        RunResult(
            stdout: "out \(secret)\n", stderr: "err \(secret)\n", result: "value \(secret)",
            errorMessage: "bad \(secret)", backtrace: ["script:1:in '\(secret)'"])
    }

    @Test func keepsEveryMaskedField() throws {
        let result = redacted(failed)
        #expect(result.stdout == "out [REDACTED]\n")
        #expect(result.stderr == "err [REDACTED]\n")
        #expect(result.result == "value [REDACTED]")
        #expect(result.errorMessage == "bad [REDACTED]")
        #expect(result.backtrace == ["script:1:in '[REDACTED]'"])

        #expect(result.unmasked != nil)
        let revealed = result.revealingSecrets
        #expect(revealed.stdout == failed.stdout)
        #expect(revealed.stderr == failed.stderr)
        #expect(revealed.result == failed.result)
        #expect(revealed.errorMessage == failed.errorMessage)
        #expect(revealed.backtrace == failed.backtrace)
    }

    @Test func keepsNothingUnlessAskedAndMasked() {
        let notAsked = redacted(failed, keepsUnmasked: false)
        #expect(notAsked.stdout == "out [REDACTED]\n")
        #expect(notAsked.unmasked == nil)
        #expect(notAsked.revealingSecrets.stdout == notAsked.stdout)

        let clean = RunResult(stdout: "hello\n", stderr: "", result: "", errorMessage: nil)
        #expect(redacted(clean).unmasked == nil)
    }

    @Test func transcriptStaysMasked() {
        var succeeded = failed
        succeeded.errorMessage = nil
        for result in [redacted(failed), redacted(succeeded)] {
            let transcript = ConsoleOutputView.transcript(for: result)
            #expect(transcript.contains("[REDACTED]"))
            #expect(!transcript.contains(secret))
        }
    }

    @Test func printingDoesNotRevealTheSecret() {
        let result = redacted(failed)
        var dumped = ""
        dump(result, to: &dumped)
        for text in [String(describing: result), String(reflecting: result), dumped] {
            #expect(text.contains("[REDACTED]"))
            #expect(!text.contains(secret))
        }
    }
}

extension EmbeddedRubyTests {
    @MainActor
    @Suite(.serialized)
    struct SecretsCapabilityTests {
        private let store = SecretStore(service: "RubyCutsTests.\(UUID())", synchronizable: false)

        private func prepareBridge() async throws {
            let runtime = RubyRuntime.shared
            // Trigger lazy registration before substituting the isolated store.
            NativeBridge.shared.register("test.prepareSecrets") { _ in nil }
            _ = try await runtime.evaluate(#"RubyCuts::Native.invoke("test.prepareSecrets")"#)
        }

        @Test func rubyReadAndWrite() async throws {
            let runtime = RubyRuntime.shared
            try await prepareBridge()
            SecretsCapability.register(in: .shared, store: store)
            defer {
                SecretsCapability.register(in: .shared)
                try? store.delete("TOKEN")
            }
            let missing = try await runtime.evaluate(#"Device::Secrets["TOKEN"].nil?.to_s"#)
            #expect(missing == "true")
            let value = try await runtime.evaluate(
                #"""
                Device::Secrets["TOKEN"] = "first"
                Device::Secrets["TOKEN"] = "second"
                Device::Secrets["TOKEN"]
                """#)
            #expect(value == "second")
            #expect(try store.read("TOKEN") == "second")
            let saved = try await runToOutput(#"puts Device::Secrets["TOKEN"]"#)
            #expect(saved.trimmingCharacters(in: .newlines) == "second")
            SecretsCapability.register(in: .shared, store: store, host: .widget)
            _ = await runtime.run(#"Device::Secrets["TOKEN"] = "changed""#)
            #expect(try await runtime.evaluate(#"Device::Secrets["TOKEN"]"#) == "second")
        }

        @Test func accessRules() async throws {
            let runtime = RubyRuntime.shared
            try await prepareBridge()
            SecretsCapability.register(in: .shared, store: store)
            defer { SecretsCapability.register(in: .shared) }
            for expression in [
                #"Device::Secrets["TOKEN"] = nil"#, #"Device::Secrets["TOKEN"] = 123"#,
                "Device::Secrets[42]",
            ] {
                let message = try await runtime.evaluate(
                    "begin; \(expression); rescue TypeError => e; e.message; end")
                #expect(message.contains("must be a String"))
            }

            SecretsCapability.register(in: .shared, store: store, host: .widget)
            let widget = await runtime.run(#"Device::Secrets["TOKEN"] = "changed""#)
            #expect(widget.errorMessage?.contains("cannot write") == true)
            SecretsCapability.register(in: .shared, store: store)
            let invalid = try await runtime.evaluate(
                #"""
                begin
                  Device::Secrets[" "] = "private"
                rescue RubyCuts::NativeError => e
                  e.message.include?("private").to_s
                end
                """#)
            #expect(invalid == "false")
        }

        @Test func consoleMasksSecretsWithoutChangingShortcutOutput() async throws {
            let runtime = RubyRuntime.shared
            try await prepareBridge()
            // Unsigned CI can exercise the entire Ruby bridge without a Keychain entitlement.
            var secrets: [String: String] = [:]
            SecretsCapability.register(
                in: .shared, host: .app, read: { secrets[$0] },
                write: { name, value in secrets[name] = value })
            defer { SecretsCapability.register(in: .shared) }
            let write = await runtime.runCancellable(#"Device::Secrets["TOKEN"] = "test-token""#)
            #expect(write.result == "[REDACTED]")
            let read = #"Device::Secrets["TOKEN"]"#
            let console = await runtime.run("puts \(read); warn \(read); \(read)")
            #expect(console.stdout == "[REDACTED]\n")
            #expect(console.stderr == "[REDACTED]\n")
            #expect(console.result == "[REDACTED]")
            #expect(console.unmasked == nil)
            let kept = await runtime.runCancellable("puts \(read)", keepsUnmasked: true)
            #expect(kept.stdout == "[REDACTED]\n")
            #expect(kept.unmasked?.stdout == "test-token\n")
            let shortcut = await runtime.runCancellable(
                "puts \(read); warn \(read)", preserveShortcutOutput: true)
            #expect(shortcut.unmasked == nil)
            let failure = await runtime.run("raise \(read)")
            #expect(failure.errorMessage?.contains("[REDACTED]") == true)
            #expect(try await runToOutput("puts \(read)") == "test-token\n")
            let unrelated = await runtime.run(#""test-token""#)
            #expect(unrelated.result == "test-token")
        }
    }
}
