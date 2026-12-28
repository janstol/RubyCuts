import SwiftUI

/// Manages named Keychain items without displaying their stored values.
struct SecretsView: View {
    private let store: SecretStore?
    @Environment(\.scenePhase) private var phase
    @State private var names: [String]
    @State private var name = ""
    @State private var value = ""
    @State private var editing: String?
    @State private var deleting: String?
    @State private var failure: String?
    @State private var busy = false

    init(previewNames: [String]? = nil) {
        store = previewNames == nil ? .shared : nil
        _names = State(initialValue: previewNames ?? [])
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    .disabled(editing != nil)
                SecureField("New value", text: $value)
                if Self.showsShortValueHint(for: value) {
                    Text("Short values also mask matching text elsewhere in the console.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(editing == nil ? "Add Secret" : "Replace Value") {
                        let key = name
                        let secret = value
                        let replacing = editing != nil
                        perform { try $0.save(secret, as: key, replacing: replacing) }
                    }
                    .disabled(name.isEmpty || value.isEmpty)
                    if editing != nil {
                        Button("Cancel") { reset() }
                    }
                }
                .buttonStyle(.bordered)
            } header: {
                Text(editing == nil ? "New Secret" : "Replace Secret")
            } footer: {
                Text(
                    "Only run scripts, gems and Shortcuts you trust. They can read and replace any secret, including from inline Ruby. Widgets can only read secrets. Secrets sync through iCloud Keychain when enabled."
                )
            }
            Section("Saved Secrets") {
                if names.isEmpty && !busy {
                    Text("No saved secrets").foregroundStyle(.secondary)
                }
                ForEach(names, id: \.self) { key in
                    HStack {
                        Text(verbatim: key).font(.body.monospaced())
                        Spacer()
                        Button("Replace") {
                            reset()
                            editing = key
                            name = key
                        }
                        .accessibilityLabel("Replace \(key)")
                        Button(role: .destructive) {
                            deleting = key
                        } label: {
                            Label("Delete", systemImage: "trash").labelStyle(.iconOnly)
                        }
                        .accessibilityLabel("Delete \(key)")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(busy)
        #if os(iOS)
            .navigationTitle("Secrets")
        #endif
        .onAppear { perform() }
        .onChange(of: phase) { _, phase in
            if phase == .active { perform() }
        }
        .confirmationDialog(
            "Delete \(deleting ?? "") from Keychain on all synced devices?",
            isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { key in
            Button("Delete", role: .destructive) {
                perform(resetAfterChange: editing == key) { try $0.delete(key) }
            }
        }
        .alert(
            "Secrets",
            isPresented: .init(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Whether `value` is short enough that masking it is likely to hide unrelated console text too.
    static func showsShortValueHint(for value: String) -> Bool {
        !value.isEmpty && value.count < 6
    }

    private func reset() {
        name = ""
        value = ""
        editing = nil
    }

    private func perform(
        resetAfterChange: Bool = true, _ change: (@Sendable (SecretStore) throws -> Void)? = nil
    ) {
        guard let store, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let change {
                    try await Task.detached { try change(store) }.value
                    if resetAfterChange { reset() }
                }
                names = try await Task.detached { try store.names() }.value
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

#Preview {
    SecretsView(previewNames: ["GITHUB_TOKEN", "WEATHER_KEY"])
}
