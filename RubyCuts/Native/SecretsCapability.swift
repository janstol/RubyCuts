import Foundation

/// Exposes named Keychain reads and writes to Ruby. The native trampoline checks the current run's permission.
enum SecretsCapability {
    /// Deny calls without an authorized VM task, including calls on unrelated Ruby threads.
    @TaskLocal nonisolated static var denial: String? =
        "Device::Secrets is unavailable here. Use the main Ruby thread of a trusted script."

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
        bridge.register("secrets.read") { args in
            guard args.count == 1 else {
                throw NativeBridgeError(message: "Expected a secret name.")
            }
            do {
                return try store.read(args[0])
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
            do {
                try store.save(args[1], as: args[0])
                return nil
            } catch {
                throw NativeBridgeError(message: error.localizedDescription)
            }
        }
    }
}
