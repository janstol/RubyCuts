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

}

extension EmbeddedRubyTests {
    @MainActor
    @Suite(.serialized)
    struct SecretsCapabilityTests {
        private let store = SecretStore(service: "RubyCutsTests.\(UUID())", synchronizable: false)

        private func prepareStore() async throws {
            let runtime = RubyRuntime.shared
            // Trigger lazy registration before substituting the isolated store.
            NativeBridge.shared.register("test.prepareSecrets") { _ in nil }
            _ = try await runtime.evaluate(#"RubyCuts::Native.invoke("test.prepareSecrets")"#)
            SecretsCapability.register(in: .shared, store: store)
        }

        @Test func rubyReadAndWrite() async throws {
            let runtime = RubyRuntime.shared
            try await prepareStore()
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
            try await prepareStore()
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

            // Keep this test last in the serialized suite. The shared VM intentionally has no way to restore access.
            let inline = await runtime.runCancellable("raise 'inline failed'", inline: true)
            #expect(inline.errorMessage?.contains("inline failed") == true)
            let read = #"Device::Secrets["TOKEN"]"#
            let subsequent = await runtime.runCancellable(read)
            #expect(subsequent.errorMessage?.contains("quit and reopen") == true)
            let console = await runtime.run(#"Device::Secrets["TOKEN"] = "changed""#)
            #expect(console.errorMessage?.contains("quit and reopen") == true)
            await #expect(throws: RubyError.self) { try await runtime.evaluate(read) }
            for expression in [
                #"Device::Secrets["TOKEN"]"#, #"Device::Secrets["TOKEN"] = "changed""#,
                #"RubyCuts::Native.invoke("secrets.read", "TOKEN")"#,
                #"RubyCuts::Native.invoke("secrets.write", "TOKEN", "changed")"#,
            ] {
                let denied = await runtime.runCancellable(expression, inline: true)
                #expect(denied.errorMessage?.contains("Run Inline Ruby") == true)
            }
        }
    }
}
