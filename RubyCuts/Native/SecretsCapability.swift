import Foundation
import Synchronization

/// Exposes named Keychain reads and writes to Ruby on the VM thread.
enum SecretsCapability {
    @TaskLocal nonisolated static var currentRun: SecretRedactor?

    /// Validate arguments before JSON serialization so errors never include a supplied value.
    nonisolated static let preludeSource = """
        module Device
          module Secrets
            def self.[](name)
              raise TypeError, "Secret name must be a String" unless name.is_a?(String)
              RubyCuts::Native.invoke("secrets.read", name)
            end

            def self.[]=(name, value)
              raise TypeError, "Secret name must be a String" unless name.is_a?(String)
              raise TypeError, "Secret value must be a String. Delete secrets in Settings." unless value.is_a?(String)
              RubyCuts::Native.invoke("secrets.write", name, value)
            end
          end
        end
        """

    /// Widgets may read secrets during refresh but cannot change them.
    static func register(
        in bridge: NativeBridge, store: SecretStore = .shared, host: ScriptHost = .current
    ) {
        register(in: bridge, host: host, read: store.read) { name, value in
            try store.save(value, as: name)
        }
    }

    static func register(
        in bridge: NativeBridge, host: ScriptHost,
        read: @escaping (String) throws -> String?,
        write: @escaping (String, String) throws -> Void
    ) {
        bridge.register("secrets.read") { args in
            guard args.count == 1 else {
                throw NativeBridgeError(message: "Expected a secret name.")
            }
            do {
                let value = try read(args[0])
                if let value { currentRun?.record(value) }
                return value
            } catch {
                throw NativeBridgeError(message: error.localizedDescription)
            }
        }
        bridge.register("secrets.write") { args in
            guard host == .app else {
                throw NativeBridgeError(message: "Widget scripts cannot write secrets.")
            }
            guard args.count == 2 else {
                throw NativeBridgeError(message: "Expected a secret name and value.")
            }
            currentRun?.record(args[1])
            do {
                try write(args[0], args[1])
                return nil
            } catch {
                throw NativeBridgeError(message: error.localizedDescription)
            }
        }
    }
}

/// Tracks only values used during one run. The bridge records them on the main queue and the VM thread filters the completed output.
nonisolated final class SecretRedactor: Sendable {
    private let values = Mutex<Set<String>>([])

    func record(_ value: String) {
        guard !value.isEmpty else { return }
        values.withLock { _ = $0.insert(value) }
    }

    /// Masks the recorded values in `result`. With `keepsUnmasked`, the original text stays available in ``RunResult/unmasked`` if masking changed anything.
    func redact(
        _ result: inout RunResult, preserveShortcutOutput: Bool, keepsUnmasked: Bool = false
    ) {
        let secrets = values.withLock { $0.sorted { $0.utf8.count > $1.utf8.count } }
        guard !secrets.isEmpty else { return }
        func masked(_ text: String) -> String {
            secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "[REDACTED]") }
        }
        let original = result
        // Successful STDOUT is the data passed to the next Shortcut action.
        if !preserveShortcutOutput { result.stdout = masked(result.stdout) }
        result.stderr = masked(result.stderr)
        result.result = masked(result.result)
        result.errorMessage = result.errorMessage.map(masked)
        result.backtrace = result.backtrace.map(masked)

        let changed =
            result.stdout != original.stdout || result.stderr != original.stderr
            || result.result != original.result || result.errorMessage != original.errorMessage
            || result.backtrace != original.backtrace
        if keepsUnmasked, changed { result.unmasked = UnmaskedOutput(original) }
    }
}
